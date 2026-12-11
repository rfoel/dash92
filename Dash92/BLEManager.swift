import CoreBluetooth
import Combine

// Nordic UART Service (NUS) — same profile the Pico firmware advertises.
private let uartService = CBUUID(string: "6E400001-B5A3-F393-E0A9-E50E24DCCA9E")
private let uartRX      = CBUUID(string: "6E400002-B5A3-F393-E0A9-E50E24DCCA9E") // central writes here
private let uartTX      = CBUUID(string: "6E400003-B5A3-F393-E0A9-E50E24DCCA9E") // peripheral notifies here

struct LogEntry: Identifiable {
    let id = UUID()
    let text: String
    let outgoing: Bool
    let time = Date()
}

@MainActor
class BLEManager: NSObject, ObservableObject {
    enum State: Equatable { case idle, scanning, connecting, connected }

    @Published var state: State = .idle
    @Published var devices: [(peripheral: CBPeripheral, name: String, rssi: Int)] = []
    @Published var log: [LogEntry] = []
    @Published var errorMessage: String?
    @Published var connectedName: String?

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var userInitiatedDisconnect = false

    private static let savedPeripheralKey = "savedPeripheralUUID"
    private static let savedPeripheralNameKey = "savedPeripheralName"

    var savedDeviceName: String? {
        UserDefaults.standard.string(forKey: Self.savedPeripheralNameKey)
    }

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // Issues a pending connect to the remembered device. iOS keeps the request
    // alive indefinitely, so it completes whenever the board powers back on.
    private func reconnectToSavedDevice() {
        guard let uuidString = UserDefaults.standard.string(forKey: Self.savedPeripheralKey),
              let uuid = UUID(uuidString: uuidString),
              let saved = central.retrievePeripherals(withIdentifiers: [uuid]).first
        else { return }
        peripheral = saved
        connectedName = saved.name ?? savedDeviceName
        state = .connecting
        central.connect(saved)
    }

    func forgetSavedDevice() {
        UserDefaults.standard.removeObject(forKey: Self.savedPeripheralKey)
        UserDefaults.standard.removeObject(forKey: Self.savedPeripheralNameKey)
        if state == .connecting { disconnect() }
    }

    private func rememberDevice(_ p: CBPeripheral) {
        UserDefaults.standard.set(p.identifier.uuidString, forKey: Self.savedPeripheralKey)
        UserDefaults.standard.set(p.name ?? "device", forKey: Self.savedPeripheralNameKey)
    }

    func startScanning() {
        guard central.state == .poweredOn else {
            errorMessage = "Bluetooth is not available."
            return
        }
        devices = []
        state = .scanning
        // Scan without service filter so the Pico shows up even if the
        // advertisement doesn't include the UART UUID.
        central.scanForPeripherals(withServices: nil)
    }

    func stopScanning() {
        central.stopScan()
        if state == .scanning { state = .idle }
    }

    func connect(_ p: CBPeripheral) {
        stopScanning()
        peripheral = p
        state = .connecting
        central.connect(p)
    }

    func disconnect() {
        userInitiatedDisconnect = true
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        reset()
    }

    func send(_ text: String) {
        guard let p = peripheral, let c = writeChar,
              let data = text.data(using: .utf8), !data.isEmpty else { return }
        let type: CBCharacteristicWriteType =
            c.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        p.writeValue(data, for: c, type: type)
        log.append(LogEntry(text: text, outgoing: true))
    }

    private func reset() {
        state = .idle
        peripheral = nil
        writeChar = nil
        connectedName = nil
    }
}

extension BLEManager: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn {
            reconnectToSavedDevice()
        } else {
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
        if let i = devices.firstIndex(where: { $0.peripheral.identifier == peripheral.identifier }) {
            devices[i] = (peripheral, name, RSSI.intValue)
        } else {
            devices.append((peripheral, name, RSSI.intValue))
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connectedName = peripheral.name
        rememberDevice(peripheral)
        peripheral.delegate = self
        peripheral.discoverServices([uartService])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        reset()
        errorMessage = error?.localizedDescription ?? "Connection failed."
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        writeChar = nil
        if userInitiatedDisconnect {
            userInitiatedDisconnect = false
            reset()
            return
        }
        // Unexpected drop (board powered off, out of range): keep a pending
        // connect so we rejoin as soon as it comes back.
        state = .connecting
        central.connect(peripheral)
    }
}

extension BLEManager: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == uartService }) else {
            errorMessage = "UART service not found on this device."
            disconnect()
            return
        }
        peripheral.discoverCharacteristics([uartRX, uartTX], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        for char in service.characteristics ?? [] {
            if char.uuid == uartRX { writeChar = char }
            if char.uuid == uartTX { peripheral.setNotifyValue(true, for: char) }
        }
        if writeChar != nil {
            state = .connected
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard let data = characteristic.value,
              let text = String(data: data, encoding: .utf8) else { return }
        log.append(LogEntry(text: text, outgoing: false))
    }
}
