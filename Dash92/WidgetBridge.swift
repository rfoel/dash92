import Foundation
import WidgetKit

/// Writes `CarSnapshot` for the home/lock screen widget and asks WidgetKit to
/// reload. Reloads requested from the background count against a daily budget
/// (~40-70), so while driving they're throttled; state changes (engine on/off,
/// new codes) and app foreground/background transitions go through at once.
@MainActor
final class WidgetBridge {
    private var last: CarSnapshot? = CarSnapshot.load()
    private var lastReload = Date.distantPast
    private let drivingInterval: TimeInterval = 5 * 60

    func publish(engineOn: Bool, data: ECUData, dtcs: [Int],
                 fuel: FuelTracker, trips: TripLogger, force: Bool) {
        let now = Date()
        let dtcsNow = engineOn ? dtcs : (last?.dtcs ?? [])
        let milNow = engineOn ? data.mil : (last?.mil ?? false)
        let changed = engineOn != last?.engineOn || dtcsNow != last?.dtcs || milNow != last?.mil
        guard force || changed || now.timeIntervalSince(lastReload) >= drivingInterval else { return }

        let trip = trips.trips.last { $0.demo != true && $0.end != nil }.map { t in
            CarSnapshot.Trip(
                start: t.start, durationSec: t.duration, distanceKm: t.distanceKm,
                kmPerL: t.stats.flatMap { st in
                    t.distanceKm >= 3 && st.fuelEstL > 0.2 ? t.distanceKm / st.fuelEstL : nil
                })
        }
        let snap = CarSnapshot(
            updated: now, engineOn: engineOn,
            lastSeen: engineOn ? now : last?.lastSeen,
            fuelL: fuel.remainingL, tankL: fuel.current?.tankSizeL ?? fuel.tankSizeL,
            kmPerL: fuel.estimatedKmPerL, odometerKm: fuel.odometerKm,
            dtcs: dtcsNow, mil: milNow,
            ectC: engineOn ? data.ectC : nil, batteryV: engineOn ? data.batteryV : nil,
            lastTrip: trip)
        last = snap
        snap.save()
        lastReload = now
        WidgetCenter.shared.reloadTimelines(ofKind: CarSnapshot.widgetKind)
    }
}
