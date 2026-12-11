import SwiftUI

struct DebugLogView: View {
    @State private var sessions: [URL] = []

    private static let nameFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return f
    }()

    var body: some View {
        List {
            if sessions.isEmpty {
                ContentUnavailableView("No logs", systemImage: "doc.text",
                                       description: Text("Each app session writes a file here."))
                    .cardRow(top: 60)
            }
            ForEach(sessions, id: \.self) { url in
                NavigationLink {
                    DebugLogDetailView(url: url)
                } label: {
                    row(url)
                }
            }
            .onDelete { offsets in
                for offset in offsets {
                    DebugLog.shared.deleteSession(sessions[offset])
                }
                sessions = DebugLog.shared.sessionFiles()
            }
        }
        .navigationTitle("Debug Log")
        .dashboardBackground()
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { sessions = DebugLog.shared.sessionFiles() }
    }

    private func row(_ url: URL) -> some View {
        let stem = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "log ", with: "")
        let date = Self.nameFormatter.date(from: stem)
        let current = url.lastPathComponent == DebugLog.shared.fileURL.lastPathComponent
        return HStack(spacing: 12) {
            Image(systemName: current ? "record.circle" : "doc.text")
                .font(.title3)
                .foregroundStyle(current ? AnyShapeStyle(.green) : AnyShapeStyle(Color.brand))
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(date.map { Fmt.day($0) } ?? stem)
                    .font(.subheadline.weight(.semibold))
                Text(date.map { $0.formatted(.dateTime.hour().minute().second().locale(Fmt.locale)) } ?? "")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(fileSize(url))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if current {
                    Text("current session")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.green)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func fileSize(_ url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

/// Loads the log tail-first in 64 KB chunks; LazyVStack keeps rendering cheap.
struct DebugLogDetailView: View {
    let url: URL
    @State private var lines: [String] = []
    @State private var nextOffset: Int? = 0

    private let chunkSize = 64 * 1024

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                if nextOffset != nil {
                    Button("Load older") { loadMore() }
                        .buttonStyle(.glass)
                        .font(.caption)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    LogLine(line: line)
                }
            }
            .padding(.horizontal)
        }
        .defaultScrollAnchor(.bottom)
        .background { DashboardBackground() }
        .navigationTitle(url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "log ", with: ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShareLink(item: url)
                if url.lastPathComponent == DebugLog.shared.fileURL.lastPathComponent {
                    Button("Clear", systemImage: "trash", role: .destructive) {
                        DebugLog.shared.clearCurrent()
                        lines = []
                        nextOffset = nil
                    }
                }
            }
        }
        .onAppear { if lines.isEmpty { loadMore() } }
    }

    private func loadMore() {
        guard let offset = nextOffset else { return }
        let chunk = DebugLog.shared.readChunk(of: url, offsetFromEnd: offset, length: chunkSize)
        lines.insert(contentsOf: chunk.lines, at: 0)
        nextOffset = chunk.nextOffset
    }
}

/// "HH:mm:ss.SSS message": dim timestamp; TX/RX/errors tinted.
private struct LogLine: View {
    let line: String

    var body: some View {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let hasTime = parts.count == 2 && parts[0].count == 12 && parts[0].contains(":")
        let message = hasTime ? parts[1] : line
        let time = Text(hasTime ? parts[0] + " " : "").foregroundStyle(.tertiary)
        let msg = Text(message).foregroundStyle(color(message))
        Text("\(time)\(msg)")
            .font(.system(.caption2, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }

    private func color(_ m: String) -> Color {
        let lower = m.lowercased()
        if lower.contains("fail") || lower.contains("error") || lower.contains("crash") || lower.contains("signal") {
            return .red
        }
        if m.hasPrefix("→") { return Color.series2 }
        if m.hasPrefix("←") { return .secondary }
        if m.hasPrefix("===") || m.hasPrefix("Trip") || m.hasPrefix("Notice") { return Color.series1 }
        return .primary
    }
}
