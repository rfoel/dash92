import Foundation

/// Last known state of the car, written by the app and read by the widget.
/// Lives in the App Group's UserDefaults (the widget can't see the app's
/// Documents/). Compiled into both targets via the synced `Shared/` folder.
nonisolated struct CarSnapshot: Codable, Equatable {
    static let appGroup = "group.com.1e3.dash92"
    static let widgetKind = "CarWidget"
    private static let key = "carSnapshot.v1"

    struct Trip: Codable, Equatable {
        var start: Date
        var durationSec: Double
        var distanceKm: Double
        var kmPerL: Double?
    }

    /// When the app wrote this snapshot.
    var updated: Date
    /// Ignition on and ECU frames flowing at `updated`.
    var engineOn: Bool
    /// Last time the engine was seen on.
    var lastSeen: Date?

    var fuelL: Double?
    var tankL: Double
    /// Best km/L estimate (current tank, else average of full-to-full groups).
    var kmPerL: Double?
    var odometerKm: Double?

    /// Codes from the last session with the engine on (kept after shutdown).
    var dtcs: [Int]
    var mil: Bool
    // Live values, only meaningful while `engineOn`.
    var ectC: Double?
    var batteryV: Double?

    var lastTrip: Trip?

    var fuelFraction: Double? {
        guard let fuelL, tankL > 0 else { return nil }
        return min(max(fuelL / tankL, 0), 1)
    }

    var rangeKm: Double? {
        guard let fuelL, let kmPerL else { return nil }
        return fuelL * kmPerL
    }

    var checkEngine: Bool { mil || !dtcs.isEmpty }

    // MARK: - Storage

    static func load() -> CarSnapshot? {
        guard let data = UserDefaults(suiteName: appGroup)?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(CarSnapshot.self, from: data)
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults(suiteName: Self.appGroup)?.set(data, forKey: Self.key)
    }

    static let placeholder = CarSnapshot(
        updated: .now, engineOn: false, lastSeen: .now.addingTimeInterval(-3 * 3600),
        fuelL: 27.5, tankL: 45, kmPerL: 11.8, odometerKm: 245_120,
        dtcs: [], mil: false, ectC: nil, batteryV: nil,
        lastTrip: Trip(start: .now.addingTimeInterval(-4 * 3600), durationSec: 1680,
                       distanceKm: 14.2, kmPerL: 12.1))
}
