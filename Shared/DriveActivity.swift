import ActivityKit
import Foundation

/// Live Activity shown on the Lock Screen and in the Dynamic Island while a
/// trip records. Started and updated by the app (`LiveActivityBridge`),
/// drawn by the widget extension.
nonisolated struct DriveAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var speedKmh: Int
        var rpm: Int
        var ectC: Int?
        var fuelL: Double?
        var tankL: Double
        var distanceKm: Double
        var dtcCount: Int
        /// Most urgent dashboard notice, if any (overheating, battery…).
        var alert: String?
        var alertCritical: Bool
    }

    var tripStart: Date
}
