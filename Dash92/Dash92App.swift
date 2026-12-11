import SwiftUI

@main
struct Dash92App: App {
    @Environment(\.scenePhase) private var scenePhase

    init() {
        DebugLog.installCrashHandlers()
        DebugLog.shared.log("=== App launched ===")
        // Build the ECU/BLE stack now, not when a view appears: on a background
        // relaunch for BLE state restoration no scene (and no view) is created.
        _ = ECUManager.shared
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .tint(Color.brand)
        }
        .onChange(of: scenePhase) { _, phase in
            let ecu = ECUManager.shared
            // Fill-ups and odometer edits happen in the UI:
            // refresh the widget on the way in and out (foreground reloads
            // don't count against WidgetKit's budget).
            if phase != .inactive { ecu.updateWidget(force: true) }
            // A trip that started in the background gets its Live Activity
            // now: activities can only be requested from the foreground.
            if phase == .active { ecu.updateLiveActivity() }
        }
    }
}
