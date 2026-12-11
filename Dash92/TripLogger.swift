import Foundation
import CoreLocation
import Combine

/// What the ECU side hands the logger for each sample.
struct TripSnapshot {
    let data: ECUData
    let raw: String          // ECU RAM hex, see ECUManager.rawRAMHex
    let age: TimeInterval    // seconds since the last valid K-line frame
    let dtcs: [Int]
    let ecuID: String?
    let injectorFlowCcMin: Double
}

/// One telemetry sample, written as a JSONL line. Short keys keep files small;
/// this is also the S3 / web schema. nil fields are omitted from the JSON.
/// Schema v1 (≤ Nov 2026): 1 Hz, up to `crs`. v2: 5 Hz + everything below it.
struct TripSample: Codable {
    let t: Double        // unix timestamp
    let rpm: Double
    let spd: Double      // ECU vehicle speed, km/h
    let ect: Double?
    let iat: Double?
    let map: Double?
    let tps: Double?
    let bat: Double?
    let o2: Double?
    let inj: Double?
    let ign: Double?
    let vtec: Bool
    let lat: Double?     // GPS
    let lon: Double?
    let alt: Double?
    let gspd: Double?    // GPS speed, km/h
    let crs: Double?     // course, degrees
    // v2
    var stft: Double? = nil   // short-term fuel trim, %
    var ltft: Double? = nil   // long-term fuel trim, %
    var knk: Double? = nil    // knock sensor, V
    var cl: Bool? = nil       // closed loop
    var mil: Bool? = nil      // check-engine lamp
    var mis: [Int]? = nil     // misfiring cylinders (only when non-empty)
    var dtc: [Int]? = nil     // stored DTCs (only when non-empty)
    var age: Double? = nil    // s since last valid ECU frame (>1 = stale data)
    var raw: String? = nil    // ECU RAM dump, see TripSnapshot.raw
    var hacc: Double? = nil   // GPS horizontal accuracy, m
    var vacc: Double? = nil   // GPS vertical accuracy, m
    var gage: Double? = nil   // s since the GPS fix was taken
    var baro: Double? = nil   // barometric pressure, MAP scale
    var altf: Double? = nil   // alternator field duty, %
    var eld: Double? = nil    // electrical load, A
    var iacv: Double? = nil   // idle air control duty, %
    var igl: Double? = nil    // ignition limit, °
    var idlt: Double? = nil   // idle target, rpm
    var load: Double? = nil   // calculated load, %
    var fsys: Int? = nil      // fuel system status (raw)
    var brk: Bool? = nil      // brake pedal
    var acsw: Bool? = nil     // A/C switch
    var acc: Bool? = nil      // A/C compressor clutch
    var fan: Bool? = nil      // radiator fan
    var vtps: Bool? = nil     // VTEC oil pressure switch
}

/// Per-trip aggregates computed on the phone, uploaded with the summary.
struct TripStats: Codable {
    var movingSec: Double = 0
    var idleSec: Double = 0
    var fuelEstL: Double = 0        // injector-integrated
    var idleFuelEstL: Double = 0
    var maxECT: Double?
    var startECT: Double?
    var maxIAT: Double?
    var minBat: Double?
    var maxBat: Double?
    var maxKnock: Double?
    var vtecSec: Double = 0
    var closedLoopSec: Double = 0
    var misfireSec: Double = 0
    var staleSec: Double = 0        // time with frozen ECU data
    var dtcs: [Int] = []
    var ecuID: String?
    // Engine-health trend inputs (web "Saúde do motor").
    var preCrankBat: Double?        // key-on voltage before the engine started
    var warmupSec: Double?          // trip start → ECT 80 °C (cold starts)
    var ltftWarmAvg: Double?        // fuel trims, warm closed loop
    var stftWarmAvg: Double?
    var o2RichFrac: Double?         // share of warm closed-loop time O2 > 0.45 V
    var idleMapWarmAvg: Double?     // warm idle MAP (vacuum health)
}

struct TripSummary: Codable, Identifiable {
    let id: UUID
    let start: Date
    var end: Date?
    var distanceKm: Double
    var maxSpeedKmh: Double
    var maxRPM: Double
    var samples: Int
    var fileName: String
    var demo: Bool?
    var schema: Int?
    var sampleHz: Double?
    var stats: TripStats?

    var duration: TimeInterval {
        (end ?? Date()).timeIntervalSince(start)
    }

    var avgSpeedKmh: Double {
        duration > 60 ? distanceKm / (duration / 3600) : 0
    }
}

/// Records a 5 Hz telemetry + GPS log per trip (connect → disconnect).
/// Each trip is a JSONL file in Documents/trips/; trips.json is the index.
@MainActor
final class TripLogger: NSObject, ObservableObject {
    @Published private(set) var trips: [TripSummary] = []
    @Published private(set) var isRecording = false

    private let locationManager = CLLocationManager()
    private var lastLocation: CLLocation?
    private var sampleTimer: Timer?
    private var handle: FileHandle?
    private var currentIndex: Int?
    private var dataProvider: (() -> TripSnapshot?)?
    private var lastSampleT: Double?
    private var tripStartT: Double = 0
    private var engineStarted = false
    // Running sums behind the *Avg stats (not persisted; stats keep the result).
    private var acc = [String: (sum: Double, n: Double)]()
    static let sampleHz = 5.0

    private let tripsDir: URL
    private let indexURL: URL

    override init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        tripsDir = docs.appendingPathComponent("trips", isDirectory: true)
        indexURL = docs.appendingPathComponent("trips.json")
        super.init()
        try? FileManager.default.createDirectory(at: tripsDir, withIntermediateDirectories: true)
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.activityType = .automotiveNavigation
        locationManager.pausesLocationUpdatesAutomatically = false
        // Needs UIBackgroundModes "location" (eg-Info.plist). Keeps GPS — and,
        // as a side effect, the whole app — running while the phone is locked
        // in a pocket, so the K-line poller and this logger keep going.
        locationManager.allowsBackgroundLocationUpdates = true
        locationManager.showsBackgroundLocationIndicator = true
        loadIndex()
        Task { await backfillStats() }
    }

    func fileURL(for trip: TripSummary) -> URL {
        tripsDir.appendingPathComponent(trip.fileName)
    }

    func startTrip(demo: Bool = false, dataProvider: @escaping () -> TripSnapshot?) {
        guard !isRecording else { return }
        self.dataProvider = dataProvider
        lastSampleT = nil
        tripStartT = Date().timeIntervalSince1970
        engineStarted = false
        acc = [:]

        // "Always" lets GPS start when iOS relaunches us in the background
        // (BLE restoration) — "When In Use" can only start in the foreground.
        if locationManager.authorizationStatus != .authorizedAlways {
            locationManager.requestAlwaysAuthorization()
        }
        locationManager.startUpdatingLocation()

        let start = Date()
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withFullDate, .withTime]
        let fileName = "trip-\(fmt.string(from: start).replacingOccurrences(of: ":", with: "-")).jsonl"
        let url = tripsDir.appendingPathComponent(fileName)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try? FileHandle(forWritingTo: url)

        trips.append(TripSummary(id: UUID(), start: start, end: nil,
                                 distanceKm: 0, maxSpeedKmh: 0, maxRPM: 0,
                                 samples: 0, fileName: fileName,
                                 demo: demo ? true : nil,
                                 schema: 2, sampleHz: Self.sampleHz, stats: TripStats()))
        currentIndex = trips.count - 1
        isRecording = true

        sampleTimer = Timer.scheduledTimer(withTimeInterval: 1 / Self.sampleHz, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        DebugLog.shared.log("Trip started: \(fileName)")
    }

    func endTrip() {
        guard isRecording else { return }
        sampleTimer?.invalidate()
        sampleTimer = nil
        locationManager.stopUpdatingLocation()
        try? handle?.close()
        handle = nil
        if let idx = currentIndex {
            trips[idx].end = Date()
            // Discard accidental empty trips (connected for <30s with no movement).
            let seconds = Double(trips[idx].samples) / (trips[idx].sampleHz ?? 1)
            if seconds < 30 && trips[idx].distanceKm < 0.05 {
                try? FileManager.default.removeItem(at: fileURL(for: trips[idx]))
                trips.remove(at: idx)
            }
        }
        currentIndex = nil
        isRecording = false
        dataProvider = nil
        saveIndex()
        DebugLog.shared.log("Trip ended")
    }

    /// Adds an already-finished trip (sample data). Stats come from the JSONL.
    func importTrip(_ summary: TripSummary, jsonl: Data) {
        var trip = summary
        try? jsonl.write(to: fileURL(for: trip), options: .atomic)
        trip.stats = Self.computeStats(jsonl: jsonl, injectorFlowCcMin:
            UserDefaults.standard.object(forKey: "fuel.injectorFlowCcMin") as? Double ?? 240)
        trips.append(trip)
        trips.sort { $0.start < $1.start }
        saveIndex()
    }

    func deleteTrip(_ trip: TripSummary) {
        try? FileManager.default.removeItem(at: fileURL(for: trip))
        trips.removeAll { $0.id == trip.id }
        saveIndex()
    }

    /// Decoded GPS track of a finished trip, for the map view.
    func coordinates(for trip: TripSummary) -> [CLLocationCoordinate2D] {
        guard let data = try? Data(contentsOf: fileURL(for: trip)),
              let text = String(data: data, encoding: .utf8) else { return [] }
        let decoder = JSONDecoder()
        return text.split(separator: "\n").compactMap { line in
            guard let sample = try? decoder.decode(TripSample.self, from: Data(line.utf8)),
                  let lat = sample.lat, let lon = sample.lon else { return nil }
            return CLLocationCoordinate2D(latitude: lat, longitude: lon)
        }
    }

    private func sample() {
        guard let idx = currentIndex, let snap = dataProvider?() else { return }
        let d = snap.data
        let now = Date().timeIntervalSince1970
        // Integrate over real elapsed time (timers drift, esp. in background).
        let dt = lastSampleT.map { min(max(now - $0, 0), 1) } ?? 1 / Self.sampleHz
        lastSampleT = now

        let loc = lastLocation
        let s = TripSample(
            t: now,
            rpm: d.rpm, spd: d.speedKmh,
            ect: d.ectC, iat: d.iatC, map: d.mapMbar, tps: d.tpsPct,
            bat: d.batteryV, o2: d.o2V, inj: d.injMs, ign: d.ignAdvDeg,
            vtec: d.vtec,
            lat: loc?.coordinate.latitude, lon: loc?.coordinate.longitude,
            alt: loc?.altitude,
            gspd: loc.map { max($0.speed, 0) * 3.6 },
            crs: loc.map { max($0.course, 0) },
            stft: d.stftPct, ltft: d.ltftPct, knk: d.knockV,
            cl: d.closedLoop, mil: d.mil,
            mis: d.misfireCylinders.isEmpty ? nil : d.misfireCylinders,
            dtc: snap.dtcs.isEmpty ? nil : snap.dtcs,
            age: (snap.age * 100).rounded() / 100,
            raw: snap.raw,
            hacc: loc?.horizontalAccuracy, vacc: loc?.verticalAccuracy,
            gage: loc.map { (Date().timeIntervalSince($0.timestamp) * 10).rounded() / 10 },
            baro: d.baroMbar, altf: d.altFrPct, eld: d.eldA, iacv: d.iacvPct,
            igl: d.ignLimitDeg, idlt: d.idleTargetRpm, load: d.loadPct, fsys: d.fuelSystem,
            brk: d.brake, acsw: d.acSwitch, acc: d.acClutch, fan: d.fan,
            vtps: d.vtecPressure
        )
        if let line = try? JSONEncoder().encode(s) {
            handle?.write(line)
            handle?.write(Data("\n".utf8))
        }

        trips[idx].samples += 1
        let stale = snap.age > 1.5
        if !stale {
            trips[idx].distanceKm += d.speedKmh * dt / 3600
            trips[idx].maxSpeedKmh = max(trips[idx].maxSpeedKmh, d.speedKmh)
            trips[idx].maxRPM = max(trips[idx].maxRPM, d.rpm)
        }
        updateStats(&trips[idx], snap: snap, dt: dt, stale: stale)
        if trips[idx].samples % 50 == 0 { saveIndex() }
    }

    private func updateStats(_ trip: inout TripSummary, snap: TripSnapshot, dt: Double, stale: Bool) {
        var st = trip.stats ?? TripStats()
        defer { trip.stats = st }
        st.ecuID = st.ecuID ?? snap.ecuID
        for code in snap.dtcs where !st.dtcs.contains(code) { st.dtcs.append(code) }
        if stale { st.staleSec += dt; return }

        let d = snap.data
        if !engineStarted, d.rpm < 50, let bat = d.batteryV, bat > 5 {
            st.preCrankBat = (bat * 100).rounded() / 100
        }
        guard d.rpm > 300 else { return }
        engineStarted = true

        func avg(_ key: String, _ v: Double?, weight: Double) -> Double? {
            guard let v else { return acc[key].map { $0.sum / $0.n } }
            let a = acc[key] ?? (0, 0)
            acc[key] = (a.sum + v * weight, a.n + weight)
            return acc[key].map { $0.sum / $0.n }
        }
        let warm = (d.ectC ?? 0) >= 80
        if st.warmupSec == nil, warm, (st.startECT ?? 99) < 40 {
            st.warmupSec = (Date().timeIntervalSince1970 - tripStartT).rounded()
        }
        if warm && d.closedLoop {
            st.ltftWarmAvg = avg("ltft", d.ltftPct, weight: dt)
            st.stftWarmAvg = avg("stft", d.stftPct, weight: dt)
            st.o2RichFrac = avg("o2", d.o2V.map { $0 > 0.45 ? 1 : 0 }, weight: dt)
        }
        if warm, d.speedKmh == 0, (d.tpsPct ?? 0) < 2 {
            st.idleMapWarmAvg = avg("map", d.mapMbar, weight: dt)
        }
        var fuelL = 0.0
        if let inj = d.injMs, inj > 0 {
            // Same model as FuelTracker: 4 injectors, one pulse per 2 revs.
            fuelL = snap.injectorFlowCcMin * 4 * (d.rpm / 2 * inj / 60_000) / 60 * dt / 1000
        }
        st.fuelEstL += fuelL
        if d.speedKmh > 2 {
            st.movingSec += dt
        } else {
            st.idleSec += dt
            st.idleFuelEstL += fuelL
        }
        if d.vtec { st.vtecSec += dt }
        if d.closedLoop { st.closedLoopSec += dt }
        if !d.misfireCylinders.isEmpty { st.misfireSec += dt }
        func hi(_ a: Double?, _ b: Double?) -> Double? { b.map { max(a ?? $0, $0) } ?? a }
        func lo(_ a: Double?, _ b: Double?) -> Double? { b.map { min(a ?? $0, $0) } ?? a }
        if st.startECT == nil { st.startECT = d.ectC }
        st.maxECT = hi(st.maxECT, d.ectC)
        st.maxIAT = hi(st.maxIAT, d.iatC)
        st.maxBat = hi(st.maxBat, d.batteryV)
        st.minBat = lo(st.minBat, d.batteryV)
        st.maxKnock = hi(st.maxKnock, d.knockV)
    }

    /// Trips recorded before `stats` existed (or before a field was added) get
    /// them computed from their JSONL, so the health screen has history.
    /// Mirrors `updateStats`; v1 samples have no closed-loop flag or trims,
    /// so the O2 share uses every warm sample there (same as the web migration).
    private func backfillStats() async {
        let flow = UserDefaults.standard.object(forKey: "fuel.injectorFlowCcMin") as? Double ?? 240
        let todo = trips.filter { $0.end != nil && $0.demo != true && $0.stats == nil }
            .map { ($0.id, fileURL(for: $0)) }
        guard !todo.isEmpty else { return }
        let computed = await Task.detached(priority: .utility) {
            todo.compactMap { id, url -> (UUID, TripStats)? in
                guard let data = try? Data(contentsOf: url),
                      let st = Self.computeStats(jsonl: data, injectorFlowCcMin: flow) else { return nil }
                return (id, st)
            }
        }.value
        for (id, st) in computed {
            if let i = trips.firstIndex(where: { $0.id == id }), trips[i].stats == nil {
                trips[i].stats = st
            }
        }
        if !computed.isEmpty { saveIndex() }
    }

    nonisolated static func computeStats(jsonl: Data, injectorFlowCcMin flow: Double) -> TripStats? {
        let decoder = JSONDecoder()
        let samples = jsonl.split(separator: UInt8(ascii: "\n")).compactMap {
            try? decoder.decode(TripSample.self, from: Data($0))
        }
        guard let t0 = samples.first?.t else { return nil }
        var st = TripStats()
        var acc = [String: (sum: Double, n: Double)]()
        func avg(_ key: String, _ v: Double?, weight: Double) -> Double? {
            guard let v else { return acc[key].map { $0.sum / $0.n } }
            let a = acc[key] ?? (0, 0)
            acc[key] = (a.sum + v * weight, a.n + weight)
            return acc[key].map { $0.sum / $0.n }
        }
        func hi(_ a: Double?, _ b: Double?) -> Double? { b.map { max(a ?? $0, $0) } ?? a }
        func lo(_ a: Double?, _ b: Double?) -> Double? { b.map { min(a ?? $0, $0) } ?? a }
        var started = false
        var prevT: Double?
        for x in samples {
            let dt = prevT.map { min(max(x.t - $0, 0), 1) } ?? 1
            prevT = x.t
            for code in x.dtc ?? [] where !st.dtcs.contains(code) { st.dtcs.append(code) }
            if (x.age ?? 0) > 1.5 { st.staleSec += dt; continue }
            if !started, x.rpm < 50, let bat = x.bat, bat > 5 { st.preCrankBat = (bat * 100).rounded() / 100 }
            guard x.rpm > 300 else { continue }
            started = true

            let warm = (x.ect ?? 0) >= 80
            if st.warmupSec == nil, warm, (st.startECT ?? 99) < 40 { st.warmupSec = (x.t - t0).rounded() }
            if warm && (x.cl ?? true) {
                st.ltftWarmAvg = avg("ltft", x.ltft, weight: dt)
                st.stftWarmAvg = avg("stft", x.stft, weight: dt)
                st.o2RichFrac = avg("o2", x.o2.map { $0 > 0.45 ? 1 : 0 }, weight: dt)
            }
            if warm, x.spd == 0, (x.tps ?? 0) < 2 { st.idleMapWarmAvg = avg("map", x.map, weight: dt) }
            var fuelL = 0.0
            if let inj = x.inj, inj > 0 { fuelL = flow * 4 * (x.rpm / 2 * inj / 60_000) / 60 * dt / 1000 }
            st.fuelEstL += fuelL
            if x.spd > 2 { st.movingSec += dt } else { st.idleSec += dt; st.idleFuelEstL += fuelL }
            if x.vtec { st.vtecSec += dt }
            if x.cl == true { st.closedLoopSec += dt }
            if !(x.mis ?? []).isEmpty { st.misfireSec += dt }
            if st.startECT == nil { st.startECT = x.ect }
            st.maxECT = hi(st.maxECT, x.ect)
            st.maxIAT = hi(st.maxIAT, x.iat)
            st.maxBat = hi(st.maxBat, x.bat)
            st.minBat = lo(st.minBat, x.bat)
            st.maxKnock = hi(st.maxKnock, x.knk)
        }
        return started ? st : nil
    }

    private func saveIndex() {
        if let data = try? JSONEncoder().encode(trips) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    /// Re-reads the index after a backup restore.
    func reload() {
        guard !isRecording else { return }
        loadIndex()
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexURL),
              var loaded = try? JSONDecoder().decode([TripSummary].self, from: data) else { return }
        // A trip left open by a crash/kill gets closed at its last known state.
        // Trips from before 0x5F was masked logged a bogus code 62.
        for i in loaded.indices { loaded[i].stats?.dtcs.removeAll { $0 == 62 } }
        for i in loaded.indices where loaded[i].end == nil {
            loaded[i].end = loaded[i].start.addingTimeInterval(
                Double(loaded[i].samples) / (loaded[i].sampleHz ?? 1))
        }
        trips = loaded
    }
}

extension TripLogger: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in
            self.lastLocation = loc
        }
    }
}
