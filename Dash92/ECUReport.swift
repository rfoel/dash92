import SwiftUI

/// "Report my ECU": opens a prefilled GitHub issue with what's needed to add
/// support for another OBD1 ECU (ID, profile, raw RAM, codes), plus the latest
/// debug log to attach by hand (too big for a URL).
struct ECUReportSection: View {
    @ObservedObject var ecu: ECUManager
    let profile: VehicleProfile
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            Button {
                openURL(ECUReport.issueURL(ecu: ecu, profile: profile))
            } label: {
                Label("Open a GitHub issue", systemImage: "exclamationmark.bubble")
            }
            if let log = DebugLog.shared.sessionFiles().first {
                ShareLink(item: log) {
                    Label("Share the latest log", systemImage: "doc.text")
                }
            }
        } header: {
            Text("Report my ECU")
        } footer: {
            Text("Running a different engine or ECU? The issue comes filled with the ECU ID and a raw RAM dump. Attach the log, ideally from a drive with the engine warm.")
        }
    }
}

enum ECUReport {
    static let repo = "rfoel/dash92"

    static func body(ecu: ECUManager, profile: VehicleProfile) -> String {
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        let connected = ecu.state == .connected && !ecu.isDemo
        let codes = ecu.dtcs.isEmpty ? "none" : ecu.dtcs.map(String.init).joined(separator: ", ")
        return """
        **Car:** \(profile.name), \(profile.engine), \(profile.cylinders) cyl, VTEC: \(profile.hasVTEC ? "yes" : "no")
        **ECU profile:** \(profile.ecu.rawValue)
        **ECU ID:** \(ecu.ecuID ?? "not read")
        **Trouble codes:** \(connected ? codes : "not connected")
        **App:** \(version), iOS \(UIDevice.current.systemVersion)

        **Raw RAM** (0x00-5F | 0x70-7F | 0x90-9F | B6\(connected ? "" : ", not connected")):
        ```
        \(connected ? ecu.rawRAMHex : "-")
        ```

        **What looks wrong?**
        <!-- e.g. temperature reads -40, a code that isn't there, a tile that stays empty -->

        <!-- Attach the debug log: Vehicle › Share the latest log -->
        """
    }

    static func issueURL(ecu: ECUManager, profile: VehicleProfile) -> URL {
        var c = URLComponents(string: "https://github.com/\(repo)/issues/new")!
        c.queryItems = [
            URLQueryItem(name: "title", value: "ECU report: \(profile.engine) \(ecu.ecuID ?? "")"
                .trimmingCharacters(in: .whitespaces)),
            URLQueryItem(name: "body", value: body(ecu: ecu, profile: profile)),
        ]
        return c.url!
    }
}
