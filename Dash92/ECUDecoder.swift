import Foundation

// Pure ECU RAM → physical units. No I/O and no actors, so it compiles with
// plain swiftc next to the parser (Tests/run.sh). Formulas and addresses are
// documented in CLAUDE.md.

/// Decoded freeze frame — same conversion formulas as the live channels.
nonisolated struct FreezeFrame: Equatable {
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
nonisolated let dtcNames: [Int: String] = [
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
nonisolated struct ECUData: Equatable {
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

nonisolated enum ECUDecoder {
    /// OBD1 thermistor polynomial (ECT/IAT), raw byte → °C.
    static func thermistorC(_ x: Double) -> Double {
        155.04149 - 3.0414878*x + 0.03952185*x*x - 2.9383913e-4*x*x*x
            + 1.0792568e-6*x*x*x*x - 1.5618437e-9*x*x*x*x*x
    }

    static func mapMbar(_ raw: UInt8) -> Double { Double(raw) * 7.5 - 75 }
    static func tpsPct(_ raw: UInt8) -> Double { min(max((Double(raw) - 25) / 2.09, 0), 100) }
    static func batteryV(_ raw: UInt8) -> Double { Double(raw) * 26 / 270.0 }
    static func fuelTrimPct(_ raw: UInt8) -> Double { Double(raw) / 1.28 - 100 }
    static func word(_ hi: UInt8, _ lo: UInt8) -> Double { Double((UInt16(hi) << 8) | UInt16(lo)) }

    /// Live channels from the RAM snapshot (`nil` = not read yet). Channels
    /// whose bytes haven't arrived keep their value from `previous`.
    static func channels(ram: [UInt8?], previous: ECUData, cylinders: Int) -> ECUData {
        var d = previous
        if let hi = ram[0x00], let lo = ram[0x01] { d.rpm = word(hi, lo) / 4.0 }
        if let v = ram[0x02] { d.speedKmh = Double(v) }
        if let v = ram[0x10] { d.ectC = thermistorC(Double(v)) }
        if let v = ram[0x11] { d.iatC = thermistorC(Double(v)) }
        if let v = ram[0x12] { d.mapMbar = mapMbar(v) }
        if let v = ram[0x14] { d.tpsPct = tpsPct(v) }
        if let v = ram[0x15] { d.o2V = Double(v) / 51.0 }
        if let v = ram[0x17] { d.batteryV = batteryV(v) }
        if let hi = ram[0x24], let lo = ram[0x25] { d.injMs = word(hi, lo) / 312.5 }
        if let v = ram[0x26] { d.ignAdvDeg = Double(v) / 4.0 - 6.0 }
        if let v = ram[0x20] { d.stftPct = fuelTrimPct(v) }
        if let v = ram[0x22] { d.ltftPct = fuelTrimPct(v) }
        if let v = ram[0x0F] { d.closedLoop = v & 0x01 != 0 }
        if let v = ram[0x0C] { d.vtec = v & 0x08 != 0 }
        if let v = ram[0x0B] { d.mil = v & 0x20 != 0 }
        if let v = ram[0x3C] { d.knockV = Double(v) / 51.0 }
        if let v = ram[0x13] { d.baroMbar = mapMbar(v) }
        if let v = ram[0x18] { d.altFrPct = Double(v) / 2.55 }
        if let v = ram[0x19] { d.eldA = 77.06 - Double(v) / 2.5371 }
        if let v = ram[0x27] { d.ignLimitDeg = (Double(v) - 128) / 2 }
        if let v = ram[0x28] { d.iacvPct = Double(v) / 2.55 }
        if let hi = ram[0x76], let lo = ram[0x77] { d.idleTargetRpm = word(hi, lo) / 4.0 }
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
            let n = min(max(cylinders, 1), 8)
            d.misfireCylinders = (0..<n).filter { v & (1 << $0) != 0 }.map { $0 + 1 }
        }
        return d
    }

    /// ECU identity bytes 0x78-0x7C as hex, once all five are read.
    static func ecuID(ram: [UInt8?]) -> String? {
        let bytes = (0x78..<0x7D).compactMap { ram[$0] }
        return bytes.count == 5 ? bytes.map { String(format: "%02X", $0) }.joined(separator: " ") : nil
    }

    /// DTC window 0x40-0x5F: one code per nibble, low nibble = even code,
    /// high = odd; code = (addr - 0x40)*2 + nibble. Bits set on healthy ECUs
    /// are stripped with the profile's per-address masks.
    static func dtcs(ram: [UInt8?], ignoreMasks: [Int: UInt8], dropUnknown: Bool) -> [Int] {
        var codes: [Int] = []
        for addr in 0x40..<0x60 {
            guard var b = ram[addr] else { continue }
            b &= ~(ignoreMasks[addr] ?? 0)
            if b & 0x0F != 0 { codes.append((addr - 0x40) * 2) }
            if b & 0xF0 != 0 { codes.append((addr - 0x40) * 2 + 1) }
        }
        if dropUnknown { codes.removeAll { dtcNames[$0] == nil } }
        return codes
    }

    /// Freeze frame (FF1 0x61-0x6F, FF2 0xE0-0xE6). nil when the ECU has none
    /// stored: a battery byte of 0 is impossible, so it means "empty".
    static func freezeFrame(ram: [UInt8?]) -> FreezeFrame? {
        guard let batRaw = ram[0x69], batRaw != 0 else { return nil }
        var f = FreezeFrame()
        if let v = ram[0x61] { f.vssKmh = Double(v) }
        if let v = ram[0x64] { f.ectC = thermistorC(Double(v)) }
        if let v = ram[0x65] { f.iatC = thermistorC(Double(v)) }
        if let v = ram[0x66] { f.mapMbar = mapMbar(v) }
        if let v = ram[0x68] { f.tpsPct = tpsPct(v) }
        f.batteryV = batteryV(batRaw)
        if let hi = ram[0x6A], let lo = ram[0x6B] { f.injMs = word(hi, lo) / 312.5 }
        if let v = ram[0x6C] { f.o2V = Double(v) / 51.0 }
        if let v = ram[0x6D] { f.stftPct = fuelTrimPct(v) }
        if let v = ram[0x6E] { f.iacvPct = Double(v) / 2.55 }
        if let v = ram[0xE2] { f.ltftPct = fuelTrimPct(v) }
        if let v = ram[0xE6] { f.clv = Double(v) }
        return f
    }
}
