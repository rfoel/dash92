import AppleArchive
import Foundation
import SwiftUI
import System
import UniformTypeIdentifiers

/// Manual backup: trips, fuel history and settings in one Apple Archive
/// (.aar, LZFSE). Saved anywhere through Files, so iCloud Drive works with no
/// CloudKit entitlement (personal teams can't get one).
nonisolated enum Backup {
    /// Files and folders under Documents/ that make up the user's data.
    static let items = ["trips", "trips.json", "fuel_history.json"]
    /// UserDefaults keys worth carrying over (no Bluetooth pairing, no debug keys).
    static let defaultsKeys = ["fuel.tankSizeL", "fuel.injectorFlowCcMin", "fuel.odometerKm",
                               "fuel.autoCalibrate", "fuel.lastCalibration", "vehicle.profile"]
    static let settingsName = "settings.plist"

    enum Failure: LocalizedError {
        case archive, notABackup
        var errorDescription: String? {
            switch self {
            case .archive: String(localized: "Couldn't read or write the archive.")
            case .notABackup: String(localized: "This file isn't a Dash92 backup.")
            }
        }
    }

    private static var docs: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    /// Builds the archive in a temp folder and returns its URL.
    static func make() throws -> URL {
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("backup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        for item in items {
            let src = docs.appendingPathComponent(item)
            if fm.fileExists(atPath: src.path) {
                try fm.copyItem(at: src, to: stage.appendingPathComponent(item))
            }
        }
        var settings: [String: Any] = [:]
        for key in defaultsKeys {
            if let v = UserDefaults.standard.object(forKey: key) { settings[key] = v }
        }
        try PropertyListSerialization.data(fromPropertyList: settings, format: .binary, options: 0)
            .write(to: stage.appendingPathComponent(settingsName))

        let stamp = Date().formatted(.iso8601.year().month().day())
        let out = fm.temporaryDirectory.appendingPathComponent("Dash92 backup \(stamp).aar")
        try? fm.removeItem(at: out)
        guard let file = ArchiveByteStream.fileStream(
                path: FilePath(out.path), mode: .writeOnly, options: [.create, .truncate],
                permissions: FilePermissions(rawValue: 0o644)),
              let compress = ArchiveByteStream.compressionStream(using: .lzfse, writingTo: file),
              let encode = ArchiveStream.encodeStream(writingTo: compress),
              let keys = ArchiveHeader.FieldKeySet("TYP,PAT,DAT,MOD,MTM")
        else { throw Failure.archive }
        do {
            try encode.writeDirectoryContents(archiveFrom: FilePath(stage.path), keySet: keys)
        } catch {
            try? encode.close(); try? compress.close(); try? file.close()
            throw Failure.archive
        }
        try encode.close(); try compress.close(); try file.close()
        return out
    }

    /// Unpacks `url` and replaces the current data with it. The caller reloads
    /// the stores afterwards.
    static func restore(from url: URL) throws {
        let fm = FileManager.default
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let stage = fm.temporaryDirectory.appendingPathComponent("restore-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        guard let file = ArchiveByteStream.fileStream(
                path: FilePath(url.path), mode: .readOnly, options: [],
                permissions: FilePermissions(rawValue: 0o644)),
              let decompress = ArchiveByteStream.decompressionStream(readingFrom: file),
              let decode = ArchiveStream.decodeStream(readingFrom: decompress),
              let extract = ArchiveStream.extractStream(extractingTo: FilePath(stage.path),
                                                        flags: [.ignoreOperationNotPermitted])
        else { throw Failure.notABackup }
        let ok = (try? ArchiveStream.process(readingFrom: decode, writingTo: extract)) != nil
        try? extract.close(); try? decode.close(); try? decompress.close(); try? file.close()
        let settingsURL = stage.appendingPathComponent(settingsName)
        guard ok, fm.fileExists(atPath: settingsURL.path) else { throw Failure.notABackup }

        for item in items {
            let src = stage.appendingPathComponent(item), dst = docs.appendingPathComponent(item)
            try? fm.removeItem(at: dst)
            if fm.fileExists(atPath: src.path) { try fm.moveItem(at: src, to: dst) }
        }
        try fm.createDirectory(at: docs.appendingPathComponent("trips"), withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: settingsURL),
           let settings = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            for key in defaultsKeys {
                UserDefaults.standard.set(settings[key], forKey: key)
            }
        }
    }
}

/// Hands an existing file to `fileExporter`.
struct BackupFile: FileDocument {
    static let readableContentTypes: [UTType] = [.appleArchive]
    let url: URL
    init(url: URL) { self.url = url }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: url)
    }
}

/// Backup / restore rows for a Form.
struct BackupSection: View {
    @ObservedObject var ecu: ECUManager
    @State private var exportFile: BackupFile?
    @State private var working = false
    @State private var importing = false
    @State private var pendingRestore: URL?
    @State private var message: String?

    var body: some View {
        Section {
            Button {
                working = true
                Task {
                    let result = await Task.detached { Result { try Backup.make() } }.value
                    working = false
                    switch result {
                    case .success(let url): exportFile = BackupFile(url: url)
                    case .failure(let error): message = error.localizedDescription
                    }
                }
            } label: {
                Label("Save a backup", systemImage: "externaldrive.badge.plus")
            }
            Button {
                importing = true
            } label: {
                Label("Restore from a backup", systemImage: "arrow.counterclockwise")
            }
            .disabled(ecu.trips.isRecording)
            if working {
                ProgressView()
            }
        } header: {
            Text("Backup")
        } footer: {
            Text("Trips, fuel history and these settings in one file. Save it to iCloud Drive to keep it safe or move to a new phone.")
        }
        .disabled(working)
        .fileExporter(isPresented: .init(get: { exportFile != nil }, set: { if !$0 { exportFile = nil } }),
                      document: exportFile, contentType: .appleArchive,
                      defaultFilename: exportFile?.url.lastPathComponent) { result in
            if case .failure(let error) = result { message = error.localizedDescription }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.appleArchive, .data]) { result in
            switch result {
            case .success(let url): pendingRestore = url
            case .failure(let error): message = error.localizedDescription
            }
        }
        .confirmationDialog("Replace all trips, fuel history and settings with the backup?",
                            isPresented: .init(get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } }),
                            titleVisibility: .visible) {
            Button("Restore", role: .destructive) {
                guard let url = pendingRestore else { return }
                working = true
                Task {
                    let result = await Task.detached { Result { try Backup.restore(from: url) } }.value
                    working = false
                    switch result {
                    case .success:
                        ecu.reloadStores()
                        message = String(localized: "Backup restored.")
                    case .failure(let error):
                        message = error.localizedDescription
                    }
                }
            }
        }
        .alert(message ?? "", isPresented: .init(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK", role: .cancel) {}
        }
    }
}
