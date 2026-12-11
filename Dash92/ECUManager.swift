import CoreBluetooth
import Combine

// BLE UART service/characteristic UUIDs — covers Nordic UART and HM-10/CC254x adapters.
// Most BLE OBD1 adapters use one of these two profiles.
private let nordicService = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
private let nordicTX      = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E") // write
private let nordicRX      = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E") // notify
private let ffe0Service   = CBUUID(string: "FFE0")
private let ffe1Char      = CBUUID(string: "FFE1") // notify (+ write on some modules)

// Honda OBD1 HOBD: [0x20, 0x05, addr, count, checksum] reads `count` bytes of ECU RAM
// at `addr`. Checksum = -(sum of preceding bytes) & 0xFF. A block read must not cross
// a 16-byte RAM page. K-line echoes the command, then the ECU replies
// [0x00, count+3, data..., checksum].
private func hobdRead(addr: UInt8, count: UInt8) -> [UInt8] {
    var cmd: [UInt8] = [0x20, 0x05, addr, count]
    let sum = cmd.reduce(0) { $0 &+ Int($1) }
    cmd.append(UInt8((-sum) & 0xFF))
    return cmd
}

// Poll blocks. RPM+VSS every tick; the sensor blocks rotate one per tick.
private let mainBlock = hobdRead(addr: 0x00, count: 0x03)          // RPM (word BE) + VSS
private let rotatingBlocks: [[UInt8]] = [
    hobdRead(addr: 0x10, count: 0x10),  // ECT, IAT, MAP, BARO, TPS, O2, BAT, ALT, ELD, EGR…
    hobdRead(addr: 0x20, count: 0x10),  // fuel trims, injector PW, ignition advance, IACV
    hobdRead(addr: 0x08, count: 0x08),  // status flag bytes (VTEC, MIL, ...)
    hobdRead(addr: 0x30, count: 0x10),  // knock (0x3C) + rest of the page, logged raw
    hobdRead(addr: 0xB6, count: 0x01),  // misfire flags (bit i = cylinder i+1)
    hobdRead(addr: 0x70, count: 0x10),  // idle target rpm (0x76-77), ECU id (0x78-7C)
    hobdRead(addr: 0x90, count: 0x10),  // fuel system status (0x9A), calc load (0x9C)
]
// DTC pages barely change, so they're read every `dtcEveryRotations` instead
// of hogging two of the rotating slots (sensor blocks refresh ~40% faster).
private let dtcBlocks = [hobdRead(addr: 0x40, count: 0x10), hobdRead(addr: 0x50, count: 0x10)]
private let dtcEveryRotations = 20

// ECU identity, 5 bytes — read once per connection.
private let ecuIDBlock = hobdRead(addr: 0x78, count: 0x05)

// Clear stored DTCs: [0x21, 0x04, 0x01, cksum]. ECU replies [0x01, 0x03, 0xFC].
private let clearDTCCommand: [UInt8] = [0x21, 0x04, 0x01, 0xDA]

// Freeze frame: sensor snapshot the ECU stores when a DTC is set.
// Read once per session when codes exist. FF1 @0x61-0x6F, FF2 @0xE0-0xE6.
private let freezeFrame1Block = hobdRead(addr: 0x61, count: 0x0F)
private let freezeFrame2Block = hobdRead(addr: 0xE0, count: 0x07)

/// Decoded freeze frame — same conversion formulas as the live channels.
struct FreezeFrame {
    var vssKmh: Double?
    var ectC: Double?
    var iatC: Double?
    var mapMbar: Double?
    var tpsPct: Double?
    var batteryV: Double?
    var injMs: Double?
    var o2V: Double?
    var stftPct: Double?
    var ltftPct: Double?
    var iacvPct: Double?
    var clv: Double?
}

// Honda OBD1 DTC number → component name.
let dtcNames: [Int: String] = [
    0: "ECM (Engine Control Module)",
    1: "Primary HO2S (Oxygen Sensor 1)",
    3: "MAP (Manifold Absolute Pressure Sensor)",
    4: "CKP (Crankshaft Position Sensor)",
    5: "MAP (Manifold Absolute Pressure Sensor)",
    6: "ECT (Engine Coolant Temperature Sensor)",
    7: "TPS (Throttle Position Sensor)",
    8: "TDC (Top Dead Center Position Sensor)",
    9: "CYP (Cylinder Position Sensor)",
    10: "IAT (Intake Air Temperature Sensor)",
    11: "ECM (Engine Control Module)",
    12: "EGR (Exhaust Gas Recirculation)",
    13: "BARO (Barometric Pressure Sensor)",
    14: "IAC (Idle Air Control Valve)",
    15: "Ignition Output Signal",
    16: "Fuel Injector System",
    17: "VSS (Vehicle Speed Sensor)",
    19: "A/T Lock-Up Control Solenoid",
    20: "ELD (Electrical Load Detector)",
    21: "VTEC Control Solenoid Valve",
    22: "VTEC Solenoid Valve",
    23: "KS (Knock Sensor)",
    30: "A/T FI Signal A",
    31: "A/T FI Signal B",
    34: "PCM (Powertrain Control Module)",
    35: "FPTDR Signal Line",
    36: "Traction Control",
    38: "Secondary VTEC Solenoid",
    41: "HO2S Heater (Oxygen Sensor Heater)",
    43: "Fuel Supply System",
    45: "Fuel System Too Lean / Too Rich",
    48: "HO2S (Heated Oxygen Sensor)",
    53: "Secondary Knock Sensor",
    54: "CKF (Crankshaft Speed Fluctuation Sensor)",
    60: "Air Pump System",
    61: "Primary HO2S (Oxygen Sensor 1)",
    63: "Secondary HO2S (Oxygen Sensor 2)",
]

/// Channel values converted to physical units. nil until first successful read.
struct ECUData {
    var rpm: Double = 0
    var speedKmh: Double = 0
    var ectC: Double?
    var iatC: Double?
    var mapMbar: Double?
    var tpsPct: Double?
    var batteryV: Double?
    var o2V: Double?
    var injMs: Double?
    var ignAdvDeg: Double?
    var stftPct: Double?
    var ltftPct: Double?
    var knockV: Double?
    var misfireCylinders: [Int] = []
    var closedLoop = false
    var vtec = false
    var mil = false
    // Extra channels. Logged per trip sample.
    var baroMbar: Double?        // 0x13, same scale as MAP
    var altFrPct: Double?        // 0x18 alternator field duty
    var eldA: Double?            // 0x19 electrical load detector
    var iacvPct: Double?         // 0x28 idle air control duty
    var ignLimitDeg: Double?     // 0x27
    var idleTargetRpm: Double?   // 0x76-77
    var loadPct: Double?         // 0x9C calculated load
    var fuelSystem: Int?         // 0x9A raw status
    var brake = false            // 0x08 & 0x08
    var acSwitch = false         // 0x08 & 0x02
    var acClutch = false         // 0x0B & 0x02
    var fan = false              // 0x0C & 0x02
    var vtecPressure = false     // 0x08 & 0x80 — oil pressure switch, confirms engagement
    // Note: the D16Y8 VTEC crossover is ~5,500 rpm (not VTEC-E), so `vtec`
    // stays false in normal driving.
}

// OBD1 thermistor polynomial (ECT/IAT), raw byte → °C.
private func thermistorC(_ x: Double) -> Double {
    155.04149 - 3.0414878*x + 0.03952185*x*x - 2.9383913e-4*x*x*x
        + 1.0792568e-6*x*x*x*x - 1.5618437e-9*x*x*x*x*x
}

enum ConnectionState { case idle, scanning, connecting, connected }

@MainActor
class ECUManager: NSObject, ObservableObject {
    /// Created at app launch (Dash92App.init), not by a view: when iOS relaunches
    /// the app in the background for a BLE event there is no UI scene.
    static let shared = ECUManager()

    @Published var data = ECUData()
    @Published var dtcs: [Int] = []
    @Published var freezeFrame: FreezeFrame?
    /// True once ECT reaches operating temperature this connection (or user skips).
    @Published var warmedUp = false
    @Published var ecuID: String?

    struct Notice: Identifiable, Equatable {
        let id = UUID()
        let kind: String
        let text: String
        let icon: String
        let critical: Bool
    }
    @Published var notices: [Notice] = []
    private var activeNoticeKinds: Set<String> = []

    func dismissNotice(_ notice: Notice) {
        // Kind stays "active": the same episode won't re-raise until the
        // condition clears and comes back.
        notices.removeAll { $0.id == notice.id }
    }

    private func evaluateNotices(_ d: ECUData) {
        func check(_ kind: String, _ active: Bool, _ text: String,
                   icon: String, critical: Bool = false) {
            if active && !activeNoticeKinds.contains(kind) {
                activeNoticeKinds.insert(kind)
                notices.append(Notice(kind: kind, text: text, icon: icon, critical: critical))
                if !isDemo {
                    DebugLog.shared.log("Notice: \(text)")
                    notifier.post(kind: kind, text: text, critical: critical)
                }
            } else if !active && activeNoticeKinds.contains(kind) {
                activeNoticeKinds.remove(kind)
                notices.removeAll { $0.kind == kind }
                notifier.clear(kind: kind)
            }
        }

        func one(_ v: Double?) -> String { (v ?? 0).formatted(.number.precision(.fractionLength(1))) }
        check("ect", (d.ectC ?? 0) > 105,
              String(localized: "Overheating — ECT \(Int(d.ectC ?? 0)) °C"),
              icon: "thermometer.high", critical: true)
        check("bat", d.batteryV.map { $0 < 11.5 || $0 > 15.5 } ?? false,
              String(localized: "Battery out of range — \(one(d.batteryV)) V"),
              icon: "minus.plus.batteryblock", critical: (d.batteryV ?? 13) > 15.5)
        check("mis", !d.misfireCylinders.isEmpty,
              String(localized: "Misfire on cylinder(s) \(d.misfireCylinders.map(String.init).joined(separator: ", "))"),
              icon: "engine.combustion.badge.exclamationmark", critical: true)
        check("dtc", d.mil || !dtcs.isEmpty,
              String(localized: "Check engine — \(dtcs.count) code(s) stored"),
              icon: "engine.combustion")
        check("fuel", (fuel.remainingL ?? 99) < 5,
              String(localized: "Low fuel — \(one(fuel.remainingL)) L left"),
              icon: "fuelpump")
        check("iat", (d.iatC ?? 30) > 65,
              String(localized: "Intake air too hot — \(Int(d.iatC ?? 0)) °C"),
              icon: "wind")
        check("ign", (d.ignAdvDeg ?? 15) < 0,
              String(localized: "Ignition retarded — \(one(d.ignAdvDeg))°"),
              icon: "bolt")
    }
    private var freezeFrameRequested = false
    let fuel = FuelTracker()
    let trips = TripLogger()
    private let alerts = AlertCenter()
    private let widget = WidgetBridge()
    private let live = LiveActivityBridge()
    private let notifier = NoticeNotifier()
    private var demoStart = Date()
    private var demoKm = 0.0
    @Published var state: ConnectionState = .idle
    @Published var devices: [(CBPeripheral, String)] = []
    @Published var errorMessage: String?
    @Published var connectedName: String?
    @Published var savedName: String?
    @Published var rawLog: [RawLogEntry] = []

    struct RawLogEntry: Identifiable {
        let id = UUID()
        let hex: String
        var outgoing = false
    }

    private var fuelCancellable: AnyCancellable?
    private var central: CBCentralManager!
    private var connectedPeripheral: CBPeripheral?
    private var txChar: CBCharacteristic?
    private var pollTimer: Timer?
    private var connectTimeout: Timer?
    private var parser = KLineParser()
    private var discoveredInfo: [String] = []

    // K-line is half-duplex: exactly one command in flight, next one only
    // after its response (or a timeout). Extras (DTC clear, freeze frame,
    // ECU id) jump the queue ahead of the regular main/rotating alternation.
    private var extraQueue: [[UInt8]] = []
    private var awaitingResponse = false
    private var responseTimer: Timer?
    private var nextIsMain = true
    private var rotIndex = 0
    /// Peripheral handed back by iOS state restoration (background relaunch).
    private var restoredPeripheral: CBPeripheral?

    // Publishing every response re-renders the UI ~15×/s and starves menus;
    // coalesce to ~7 Hz.
    private var pendingData: ECUData?
    private var flushTimer: Timer?

    // Ignition-off detection: the K-line floods 0x00 when the key turns off, so
    // no checksum-valid frame lands (data just freezes on its last value) yet BLE
    // stays connected for ~30 min. Track the last good frame and end the trip if
    // it goes stale, without dropping BLE — a new trip opens when frames resume.
    private var lastValidFrame = Date()
    private let ignitionOffTimeout: TimeInterval = 5

    // Snapshot of ECU RAM filled in by block reads.
    private var ram = [UInt8?](repeating: nil, count: 256)
    private var demoTimer: Timer?
    private var demoT = 0.0
    /// Demo drives the UI from fake data only — it must persist nothing:
    /// no trip files, no fuel mutation, no debug-log lines.
    private var isDemo = false
    private var userDisconnected = false
    private let savedIDKey = "ble.savedPeripheralID"
    private let savedNameKey = "ble.savedPeripheralName"

    private func logStatus(_ text: String) {
        rawLog.append(RawLogEntry(hex: text))
        if rawLog.count > 30 { rawLog.removeFirst(rawLog.count - 30) }
        DebugLog.shared.log(text)
    }

    override init() {
        super.init()
        savedName = UserDefaults.standard.string(forKey: savedNameKey)
        // Restore identifier: iOS keeps our pending connect alive after the app
        // is suspended/terminated and relaunches us in the background when the
        // adapter powers up with the ignition — trips record without opening the app.
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionRestoreIdentifierKey: "dash92.central"])
        // Surface FuelTracker changes through this object so views observing
        // ECUManager re-render the fuel tile.
        fuelCancellable = fuel.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    func startScanning() {
        guard central.state == .poweredOn else { return }
        devices = []
        state = .scanning
        central.scanForPeripherals(withServices: nil)
    }

    func stopScanning() {
        central.stopScan()
        if state == .scanning { state = .idle }
    }

    func connect(_ peripheral: CBPeripheral) {
        stopScanning()
        userDisconnected = false
        connectedPeripheral = peripheral
        connectedName = devices.first(where: { $0.0.identifier == peripheral.identifier })?.1
            ?? peripheral.name
        DebugLog.shared.log("Connecting to \(connectedName ?? "?") (\(peripheral.identifier))")
        state = .connecting
        central.connect(peripheral)
    }

    /// Issues a pending connection to the remembered adapter. iOS completes it
    /// whenever the device powers up in range — this is what makes the app
    /// connect by itself when the ignition turns on.
    func attemptAutoConnect() {
        guard central.state == .poweredOn, state == .idle, !userDisconnected,
              demoTimer == nil,
              let idString = UserDefaults.standard.string(forKey: savedIDKey),
              let uuid = UUID(uuidString: idString),
              let peripheral = central.retrievePeripherals(withIdentifiers: [uuid]).first
        else { return }
        connectedPeripheral = peripheral
        connectedName = savedName ?? peripheral.name
        state = .connecting
        central.connect(peripheral)
        DebugLog.shared.log("Auto-connect pending for \(connectedName ?? "?")")
    }

    /// User asked to reconnect after a manual disconnect.
    func reconnect() {
        userDisconnected = false
        attemptAutoConnect()
    }

    func forgetSavedDevice() {
        UserDefaults.standard.removeObject(forKey: savedIDKey)
        UserDefaults.standard.removeObject(forKey: savedNameKey)
        savedName = nil
        disconnect()
    }

    func disconnect() {
        userDisconnected = true
        if !isDemo { fuel.save() }
        pollTimer?.invalidate()
        pollTimer = nil
        flushTimer?.invalidate()
        flushTimer = nil
        responseTimer?.invalidate()
        responseTimer = nil
        demoTimer?.invalidate()
        demoTimer = nil
        if let p = connectedPeripheral { central.cancelPeripheralConnection(p) }
        resetState()
    }

    /// Fake data source for the simulator / UI work — no Bluetooth involved.
    func startDemo() {
        stopScanning()
        isDemo = true
        connectedName = "Demo"
        state = .connected
        demoT = 0
        demoStart = Date()
        demoKm = 0
        dtcs = [14, 21]   // sample codes so the check-engine UI can be previewed
        freezeFrame = FreezeFrame(vssKmh: 62, ectC: 88, iatC: 41, mapMbar: 640,
                                  tpsPct: 34, batteryV: 14.1, injMs: 5.2, o2V: 0.74,
                                  stftPct: 2.3, ltftPct: -1.6, iacvPct: 22, clv: 47)
        // No trip recording and no fuel.tick here: demo persists nothing.
        demoTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.demoT += 0.1
                let t = self.demoT

                // Throttle oscillates in a ~9s cycle: cruise → full pull → lift.
                let throttle = max(0, sin(t / 1.5)) // 0..1
                var d = ECUData()
                d.tpsPct = throttle * 100
                d.rpm = 950 + throttle * 6800 + 40 * sin(t * 7)
                d.speedKmh = min(160, (d.rpm - 900) / 7000 * 150 * (0.6 + throttle * 0.4))
                d.vtec = d.rpm > 5500
                d.mil = false
                d.ectC = min(92, 25 + t * 1.5)                  // warms up to 92 °C
                d.iatC = 31 + 3 * sin(t / 5)
                d.mapMbar = 250 + throttle * 700
                // Alternator "failure" between 20-50s of every minute so the
                // notice banner can be previewed (appears, can be dismissed,
                // re-arms after the condition clears).
                let cycle = t.truncatingRemainder(dividingBy: 60)
                d.batteryV = (cycle > 20 && cycle < 50) ? 11.1 : 14.1 + 0.1 * sin(t / 2)
                d.o2V = 0.45 + 0.4 * sin(t * 4)                 // closed-loop oscillation
                d.injMs = 2.0 + throttle * 9.5
                d.ignAdvDeg = 14 + throttle * 18
                d.stftPct = 3 * sin(t * 2)
                d.ltftPct = -2.3
                d.closedLoop = throttle < 0.8
                d.knockV = 0.08 + 0.05 * abs(sin(t * 3)) + throttle * 0.15
                d.misfireCylinders = []
                self.data = d
                self.demoKm += d.speedKmh * 0.1 / 3600
                if self.ecuID == nil { self.ecuID = "01 4A 30 30 33" }
                self.alerts.evaluate(d, fuelRemainingL: self.fuel.remainingL)
                self.evaluateNotices(d)
                if let ect = d.ectC, ect >= 80 { self.warmedUp = true }
                self.updateLiveActivity()
            }
        }
    }

    private func resetState() {
        trips.endTrip()
        data = ECUData()
        dtcs = []
        state = .idle
        connectedPeripheral = nil
        connectedName = nil
        txChar = nil
        parser = KLineParser()
        rawLog = []
        discoveredInfo = []
        ram = [UInt8?](repeating: nil, count: 256)
        freezeFrame = nil
        freezeFrameRequested = false
        warmedUp = false
        ecuID = nil
        extraQueue = []
        awaitingResponse = false
        nextIsMain = true
        rotIndex = 0
        pendingData = nil
        notices = []
        activeNoticeKinds = []
        flushTimer?.invalidate()
        flushTimer = nil
        responseTimer?.invalidate()
        responseTimer = nil
        connectTimeout?.invalidate()
        connectTimeout = nil
        isDemo = false
        updateWidget(force: true)
        updateLiveActivity()
    }

    /// Refreshes the home/lock screen widget's snapshot. Without `force` it's
    /// throttled while driving (see WidgetBridge). Demo never touches it.
    func updateWidget(force: Bool = false) {
        guard !isDemo else { return }
        widget.publish(engineOn: state == .connected && trips.isRecording,
                       data: data, dtcs: dtcs, fuel: fuel, trips: trips, force: force)
    }

    /// Mirrors the recording trip into the Lock Screen / Dynamic Island
    /// Live Activity (throttled in the bridge). Ends it when the trip ends.
    func updateLiveActivity() {
        let trip = trips.trips.last { $0.end == nil }
        // Demo drives it too, so it can be tried without the car.
        let recording = state == .connected && (isDemo || trips.isRecording)
        let notice = notices.first(where: \.critical) ?? notices.first
        live.sync(recording: recording, tripStart: isDemo ? demoStart : trip?.start, state: .init(
            speedKmh: Int(data.speedKmh), rpm: Int(data.rpm),
            ectC: data.ectC.map { Int($0) },
            fuelL: fuel.remainingL, tankL: fuel.current?.tankSizeL ?? fuel.tankSizeL,
            distanceKm: isDemo ? demoKm : trip?.distanceKm ?? 0,
            dtcCount: dtcs.count,
            alert: notice?.text, alertCritical: notice?.critical ?? false))
    }

    private func startPolling() {
        lastValidFrame = Date()
        // Watchdog: recover if a response or its timeout ever gets lost.
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkIgnitionOff()
                self?.pump()
            }
        }
        flushTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushData() }
        }
        pump()
    }

    /// No checksum-valid frame for `ignitionOffTimeout`s means the key is off
    /// (line flooded with 0x00). End the trip but keep BLE up so we reconnect
    /// data — and reopen a trip — when the ignition returns.
    private func checkIgnitionOff() {
        guard !isDemo, state == .connected, trips.isRecording,
              Date().timeIntervalSince(lastValidFrame) > ignitionOffTimeout else { return }
        DebugLog.shared.log("Ignition off (no valid frame \(Int(ignitionOffTimeout))s) — ending trip")
        trips.endTrip()
        data = ECUData()
        updateWidget(force: true)
        updateLiveActivity()
    }

    /// Sends the next command if the line is free.
    private func pump() {
        guard state == .connected, !awaitingResponse,
              let p = connectedPeripheral, let tx = txChar else { return }

        let cmd: [UInt8]
        if !extraQueue.isEmpty {
            cmd = extraQueue.removeFirst()
        } else if nextIsMain {
            cmd = mainBlock
            nextIsMain = false
        } else {
            if rotIndex % (rotatingBlocks.count * dtcEveryRotations) == 0 {
                extraQueue.append(contentsOf: dtcBlocks)
            }
            cmd = rotatingBlocks[rotIndex % rotatingBlocks.count]
            rotIndex += 1
            nextIsMain = true
        }

        awaitingResponse = true
        p.writeValue(Data(cmd), for: tx, type: .withoutResponse)

        responseTimer?.invalidate()
        responseTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.awaitingResponse else { return }
                self.awaitingResponse = false
                self.parser.resetPending()
                self.pump()
            }
        }
    }

    /// A complete non-echo frame arrived: the line is free again.
    private func commandCompleted() {
        guard awaitingResponse else { return }
        awaitingResponse = false
        responseTimer?.invalidate()
        pump()
    }

    private func flushData() {
        guard let d = pendingData else { return }
        pendingData = nil
        data = d
        fuel.tick(rpm: d.rpm, injMs: d.injMs, speedKmh: d.speedKmh)
        alerts.evaluate(d, fuelRemainingL: fuel.remainingL)
        evaluateNotices(d)
        if let ect = d.ectC, ect >= 80 { warmedUp = true }
        updateWidget()
        updateLiveActivity()
    }

    /// Queues a single main-block read (manual debug trigger).
    func sendRPMCommandOnce() {
        extraQueue.append(mainBlock)
        pump()
        DebugLog.shared.log("→ main block (manual)")
    }

    private func receive(_ data: Data) {
        let hex = data.map { String(format: "%02X", $0) }.joined(separator: " ")
        rawLog.append(RawLogEntry(hex: hex))
        if rawLog.count > 30 { rawLog.removeFirst(rawLog.count - 30) }
        DebugLog.shared.log("← \(hex)")

        for event in parser.feed(data) {
            switch event {
            case .response(let addr, let bytes):
                for (i, b) in bytes.enumerated() { ram[addr + i] = b }
                updateChannels()
            case .unpaired, .clearAck:
                break
            }
            // Any complete reply frees the half-duplex line.
            commandCompleted()
        }
    }

    /// Raw ECU RAM as hex ("--" = not read yet), logged with every trip sample
    /// so channels can be re-decoded later (e.g. if a formula or flag bit turns
    /// out wrong). Sections: 0x00-0x5F | 0x70-0x7F | 0x90-0x9F | 0xB6.
    var rawRAMHex: String {
        func hex(_ r: Range<Int>) -> String {
            r.map { ram[$0].map { String(format: "%02X", $0) } ?? "--" }.joined()
        }
        return [hex(0x00..<0x60), hex(0x70..<0x80), hex(0x90..<0xA0), hex(0xB6..<0xB7)]
            .joined(separator: "|")
    }

    /// Seconds since the last checksum-valid frame — >1 s means `data` is stale.
    var dataAge: TimeInterval { Date().timeIntervalSince(lastValidFrame) }

    /// Everything the trip logger records per sample.
    func tripSnapshot() -> TripSnapshot {
        TripSnapshot(data: data, raw: rawRAMHex, age: dataAge, dtcs: dtcs,
                     ecuID: ecuID, injectorFlowCcMin: fuel.injectorFlowCcMin)
    }

    private func updateChannels() {
        var d = data

        if let hi = ram[0x00], let lo = ram[0x01] {
            d.rpm = Double((UInt16(hi) << 8) | UInt16(lo)) / 4.0
        }
        if let v = ram[0x02] { d.speedKmh = Double(v) }
        if let v = ram[0x10] { d.ectC = thermistorC(Double(v)) }
        if let v = ram[0x11] { d.iatC = thermistorC(Double(v)) }
        if let v = ram[0x12] { d.mapMbar = Double(v) * 7.5 - 75 }
        if let v = ram[0x14] { d.tpsPct = min(max((Double(v) - 25) / 2.09, 0), 100) }
        if let v = ram[0x15] { d.o2V = Double(v) / 51.0 }
        if let v = ram[0x17] { d.batteryV = Double(v) * 26 / 270.0 }
        if let hi = ram[0x24], let lo = ram[0x25] {
            d.injMs = Double((UInt16(hi) << 8) | UInt16(lo)) / 312.5
        }
        if let v = ram[0x26] { d.ignAdvDeg = Double(v) / 4.0 - 6.0 }
        if let v = ram[0x20] { d.stftPct = Double(v) / 1.28 - 100 }
        if let v = ram[0x22] { d.ltftPct = Double(v) / 1.28 - 100 }
        if let v = ram[0x0F] { d.closedLoop = v & 0x01 != 0 }
        if let v = ram[0x0C] { d.vtec = v & 0x08 != 0 }
        if let v = ram[0x0B] { d.mil = v & 0x20 != 0 }
        if let v = ram[0x3C] { d.knockV = Double(v) / 51.0 }
        if let v = ram[0x13] { d.baroMbar = Double(v) * 7.5 - 75 }
        if let v = ram[0x18] { d.altFrPct = Double(v) / 2.55 }
        if let v = ram[0x19] { d.eldA = 77.06 - Double(v) / 2.5371 }
        if let v = ram[0x27] { d.ignLimitDeg = (Double(v) - 128) / 2 }
        if let v = ram[0x28] { d.iacvPct = Double(v) / 2.55 }
        if let hi = ram[0x76], let lo = ram[0x77] {
            d.idleTargetRpm = Double((UInt16(hi) << 8) | UInt16(lo)) / 4.0
        }
        if let v = ram[0x9A] { d.fuelSystem = Int(v) }
        if let v = ram[0x9C] { d.loadPct = Double(v) / 2.55 }
        if let v = ram[0x08] {
            d.brake = v & 0x08 != 0
            d.acSwitch = v & 0x02 != 0
            d.vtecPressure = v & 0x80 != 0
        }
        if let v = ram[0x0B] { d.acClutch = v & 0x02 != 0 }
        if let v = ram[0x0C] { d.fan = v & 0x02 != 0 }
        if let v = ram[0xB6] {
            let cylinders = min(max(VehicleStore.shared.profile.cylinders, 1), 8)
            d.misfireCylinders = (0..<cylinders).filter { v & (1 << $0) != 0 }.map { $0 + 1 }
        }
        if ecuID == nil {
            let bytes = (0x78..<0x7D).compactMap { ram[$0] }
            if bytes.count == 5 {
                ecuID = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
            }
        }

        pendingData = d
        lastValidFrame = Date()
        // Frames resumed after an ignition-off gap: reopen a trip.
        if !isDemo, state == .connected, !trips.isRecording {
            trips.startTrip { [weak self] in self?.tripSnapshot() }
        }

        // DTC window: one code per nibble, low nibble = even code, high = odd.
        // Code number = (addr - 0x40)*2 + nibble. Any surviving non-zero nibble = set code.
        // Bits set on healthy ECUs are masked per ECU profile.
        let ecuProfile = VehicleStore.shared.profile.ecu
        var codes: [Int] = []
        for addr in 0x40..<0x60 {
            guard var b = ram[addr] else { continue }
            b &= ~(ecuProfile.dtcIgnoreMasks[addr] ?? 0)
            if b & 0x0F != 0 { codes.append((addr - 0x40) * 2) }
            if b & 0xF0 != 0 { codes.append((addr - 0x40) * 2 + 1) }
        }
        if ecuProfile.dropsUnknownCodes { codes.removeAll { dtcNames[$0] == nil } }
        if codes != dtcs { dtcs = codes }

        // Codes present: fetch the stored snapshot once per session.
        if !codes.isEmpty && !freezeFrameRequested {
            freezeFrameRequested = true
            extraQueue.append(freezeFrame1Block)
            extraQueue.append(freezeFrame2Block)
            DebugLog.shared.log("→ freeze frame queued")
        }
        decodeFreezeFrame()
    }

    private func decodeFreezeFrame() {
        // BAT byte of 0 means the ECU has no snapshot stored (0V is impossible).
        guard let batRaw = ram[0x69], batRaw != 0 else { return }
        var f = FreezeFrame()
        if let v = ram[0x61] { f.vssKmh = Double(v) }
        if let v = ram[0x64] { f.ectC = thermistorC(Double(v)) }
        if let v = ram[0x65] { f.iatC = thermistorC(Double(v)) }
        if let v = ram[0x66] { f.mapMbar = Double(v) * 7.5 - 75 }
        if let v = ram[0x68] { f.tpsPct = min(max((Double(v) - 25) / 2.09, 0), 100) }
        f.batteryV = Double(batRaw) * 26 / 270.0
        if let hi = ram[0x6A], let lo = ram[0x6B] {
            f.injMs = Double((UInt16(hi) << 8) | UInt16(lo)) / 312.5
        }
        if let v = ram[0x6C] { f.o2V = Double(v) / 51.0 }
        if let v = ram[0x6D] { f.stftPct = Double(v) / 1.28 - 100 }
        if let v = ram[0x6E] { f.iacvPct = Double(v) / 2.55 }
        if let v = ram[0xE2] { f.ltftPct = Double(v) / 1.28 - 100 }
        if let v = ram[0xE6] { f.clv = Double(v) }
        freezeFrame = f
    }

    /// Erases stored trouble codes in the ECU.
    func clearDTCs() {
        if demoTimer != nil {
            dtcs = []
            return
        }
        guard connectedPeripheral != nil else { return }
        extraQueue.insert(clearDTCCommand, at: 0)
        pump()
        DebugLog.shared.log("→ clear DTCs queued")
        for addr in 0x40..<0x60 { ram[addr] = nil }
        for addr in 0x61..<0x70 { ram[addr] = nil }
        for addr in 0xE0..<0xE7 { ram[addr] = nil }
        dtcs = []
        freezeFrame = nil
        freezeFrameRequested = false
    }
}

extension ECUManager: CBCentralManagerDelegate {
    /// Called before centralManagerDidUpdateState when iOS relaunches the app
    /// for a BLE event: adopt the peripheral it was managing for us.
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let p = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral])?.first
        else { return }
        DebugLog.shared.log("BLE state restored: \(p.identifier) state=\(p.state.rawValue)")
        restoredPeripheral = p
        p.delegate = self
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            if let p = restoredPeripheral {
                restoredPeripheral = nil
                connectedPeripheral = p
                connectedName = savedName ?? p.name
                switch p.state {
                case .connected:
                    // Link already up: redo discovery to find the UART chars.
                    state = .connecting
                    self.centralManager(central, didConnect: p)
                    return
                case .connecting:
                    state = .connecting
                    return
                default:
                    connectedPeripheral = nil
                    connectedName = nil
                }
            }
            attemptAutoConnect()
            return
        }
        // .unsupported = simulator; demo mode doesn't need Bluetooth at all.
        if central.state != .unsupported, demoTimer == nil {
            errorMessage = central.state == .unauthorized
                ? "Bluetooth permission denied — enable it in Settings."
                : "Bluetooth is not available."
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let name = peripheral.name
            ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? "Unknown (\(peripheral.identifier.uuidString.prefix(8)))"
        guard !devices.contains(where: { $0.0.identifier == peripheral.identifier }) else { return }
        devices.append((peripheral, name))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        logStatus("BLE link up — discovering services…")

        // Remember this adapter for auto-connect on future launches.
        UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: savedIDKey)
        UserDefaults.standard.set(connectedName, forKey: savedNameKey)
        savedName = connectedName

        peripheral.delegate = self
        peripheral.discoverServices(nil)

        // Give service discovery 10s; a pending auto-connect has no deadline,
        // so the timer only starts once the BLE link is actually up.
        connectTimeout?.invalidate()
        connectTimeout = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.state == .connecting else { return }
                let found = self.discoveredInfo.isEmpty
                    ? "nothing discovered — BLE link may not be established"
                    : self.discoveredInfo.joined(separator: "\n")
                self.errorMessage = "Timed out: no writable UART characteristic found.\n\n\(found)"
                self.disconnect()
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        connectTimeout?.invalidate()
        connectTimeout = nil
        state = .idle
        errorMessage = error?.localizedDescription ?? "Connection failed."
        DebugLog.shared.log("Failed to connect: \(error?.localizedDescription ?? "?")")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        DebugLog.shared.log("Disconnected\(error.map { ": \($0.localizedDescription)" } ?? "")")
        pollTimer?.invalidate()
        pollTimer = nil
        resetState()
        // Adapter vanished (ignition off / out of range): stay ready for its return.
        attemptAutoConnect()
    }
}

extension ECUManager: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        for service in peripheral.services ?? [] {
            discoveredInfo.append("SVC \(service.uuid)")
            logStatus("SVC \(service.uuid)")
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        for char in service.characteristics ?? [] {
            let canWrite  = char.properties.contains(.write) || char.properties.contains(.writeWithoutResponse)
            let canNotify = char.properties.contains(.notify)

            var props: [String] = []
            if canWrite { props.append("write") }
            if canNotify { props.append("notify") }
            if char.properties.contains(.read) { props.append("read") }
            discoveredInfo.append("  CHR \(char.uuid) [\(props.joined(separator: ","))]")
            logStatus("CHR \(char.uuid) [\(props.joined(separator: ","))]")

            let isKnownTX = char.uuid == nordicTX || char.uuid == ffe1Char

            // Prefer known UART chars; otherwise fall back to anything usable.
            if canWrite && (isKnownTX || txChar == nil) { txChar = char }
            if canNotify { peripheral.setNotifyValue(true, for: char) }
        }
        if txChar != nil && state == .connecting {
            connectTimeout?.invalidate()
            connectTimeout = nil
            state = .connected
            logStatus("Using TX \(txChar!.uuid) — polling started")
            extraQueue.append(ecuIDBlock)
            startPolling()
            trips.startTrip { [weak self] in self?.tripSnapshot() }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard let data = characteristic.value else { return }
        receive(data)
    }
}
