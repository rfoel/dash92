import Foundation
import Observation

/// ECU channels some OBD1 ECUs never populate (they read a constant).
enum ECUChannel: String, Codable, CaseIterable {
    case ltft, baro, eld
}

/// ECU-family quirks. Every Honda OBD1 ECU speaks the same protocol, but some
/// bits in the DTC window are set on healthy ECUs and some channels are empty.
enum ECUProfile: String, Codable, CaseIterable, Identifiable {
    case generic
    case d16y8

    var id: String { rawValue }

    var name: LocalizedStringResource {
        switch self {
        case .generic: "Generic OBD1"
        case .d16y8: "D16Y8 (tested)"
        }
    }

    var detail: LocalizedStringResource {
        switch self {
        case .generic: "Shows every channel. Hides trouble codes that don't exist in Honda's OBD1 list (bits that are set on healthy ECUs)."
        case .d16y8: "The reference car (Civic EG, D16Y8). Masks the DTC bits known to be set on a healthy ECU and hides LTFT, BARO and ELD, which this ECU doesn't fill."
        }
    }

    /// Bits in the DTC window (0x40-0x5F) to clear before decoding codes.
    var dtcIgnoreMasks: [Int: UInt8] {
        switch self {
        case .generic:
            [:]
        case .d16y8:
            [0x41: 0x01, 0x49: 0x01, 0x55: 0x01, 0x5C: 0x20, 0x5D: 0x07,
             0x4C: 0xFD, 0x4D: 0xE5, 0x4E: 0xB0,
             0x5F: 0x03]   // set along with code 23 → bogus "62"
        }
    }

    /// Drop decoded codes that aren't in Honda's OBD1 list.
    var dropsUnknownCodes: Bool { self == .generic }

    var unsupported: Set<ECUChannel> {
        switch self {
        case .generic: []
        case .d16y8: [.ltft, .baro, .eld]
        }
    }
}

/// The car: what the cluster, alerts and fuel maths need to know about it.
/// Tank size and injector flow live in `FuelTracker` (they're per-tank and
/// auto-calibrated).
struct VehicleProfile: Codable, Equatable {
    var name = "Civic EG"
    var engine = "D16Y8"
    var cylinders = 4
    var redlineRpm = 7000.0
    var shiftLightRpm = 6900.0
    var hasVTEC = true
    var ecu = ECUProfile.d16y8

    /// Tach scale: redline + 1500 rpm, rounded up to the next 1000
    /// (7000 → 9000, 8200 → 10000).
    var tachMaxRpm: Double { max(6000, ((redlineRpm + 1500) / 1000).rounded(.up) * 1000) }

    func supports(_ channel: ECUChannel) -> Bool { !ecu.unsupported.contains(channel) }
}

@Observable
final class VehicleStore {
    static let shared = VehicleStore()
    private static let key = "vehicle.profile"

    var profile: VehicleProfile {
        didSet {
            guard profile != oldValue,
                  let data = try? JSONEncoder().encode(profile) else { return }
            UserDefaults.standard.set(data, forKey: Self.key)
        }
    }

    private init() {
        profile = Self.stored()
    }

    /// Re-reads the profile after a backup restore.
    func reload() { profile = Self.stored() }

    private static func stored() -> VehicleProfile {
        UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(VehicleProfile.self, from: $0) } ?? VehicleProfile()
    }
}
