import ActivityKit
import Foundation

/// Keeps one `DriveAttributes` Live Activity in step with the recording trip.
/// Activities can only be started with the app in the foreground, so a trip
/// that began in the background gets its activity on the next foreground.
@MainActor
final class LiveActivityBridge {
    private var activity: Activity<DriveAttributes>?
    private var lastState: DriveAttributes.ContentState?
    private var lastUpdate = Date.distantPast
    /// Plenty for a glanceable readout; keeps the update rate modest.
    private let minInterval: TimeInterval = 2

    init() {
        // Left over from a previous run (crash, kill): adopt the newest one.
        let existing = Activity<DriveAttributes>.activities
        activity = existing.last
        for stale in existing.dropLast() {
            Task { await stale.end(nil, dismissalPolicy: .immediate) }
        }
    }

    func sync(recording: Bool, tripStart: Date?, state: DriveAttributes.ContentState) {
        guard recording, let tripStart else { end(); return }
        // Still showing the previous trip: close it before opening this one.
        if let current = activity, current.attributes.tripStart != tripStart { end() }
        if activity == nil { start(tripStart: tripStart, state: state) }
        update(state)
    }

    func end() {
        guard let activity else { return }
        self.activity = nil
        lastState = nil
        let final = activity.content.state
        Task { await activity.end(.init(state: final, staleDate: nil), dismissalPolicy: .after(.now + 15 * 60)) }
    }

    private func start(tripStart: Date, state: DriveAttributes.ContentState) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            activity = try Activity.request(
                attributes: DriveAttributes(tripStart: tripStart),
                content: .init(state: state, staleDate: .now + 60))
            lastState = state
            lastUpdate = .now
        } catch {
            // Typically: requested from the background. Retried on foreground.
        }
    }

    private func update(_ state: DriveAttributes.ContentState) {
        guard let activity, state != lastState else { return }
        let urgent = state.alert != lastState?.alert || state.dtcCount != lastState?.dtcCount
        guard urgent || Date().timeIntervalSince(lastUpdate) >= minInterval else { return }
        lastState = state
        lastUpdate = .now
        Task { await activity.update(.init(state: state, staleDate: .now + 60)) }
    }
}
