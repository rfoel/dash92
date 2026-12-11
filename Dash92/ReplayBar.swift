import SwiftUI

/// Playback controls shown over the dashboard while a trip replays.
struct ReplayBar: View {
    @ObservedObject var ecu: ECUManager
    @State private var scrubbing: Double?

    private static let speeds: [Double] = [1, 4, 16, 64]

    var body: some View {
        if let r = ecu.replay {
            VStack(spacing: 6) {
                HStack(spacing: 14) {
                    Button {
                        if r.position >= r.duration { ecu.seekReplay(to: 0) }
                        ecu.replay?.playing.toggle()
                    } label: {
                        Image(systemName: r.playing ? "pause.fill" : "play.fill")
                            .frame(width: 24)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text(r.title)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Text("\(Self.clock(scrubbing ?? r.position)) / \(Self.clock(r.duration))")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    Menu {
                        ForEach(Self.speeds, id: \.self) { s in
                            Button("\(Int(s))×") { ecu.replay?.speed = s }
                        }
                    } label: {
                        Text("\(Int(r.speed))×")
                            .font(.callout.weight(.semibold))
                            .monospacedDigit()
                            .frame(minWidth: 36)
                    }
                    Button {
                        ecu.stopReplay()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close replay")
                }
                .font(.title3)
                .foregroundStyle(.primary)
                Slider(value: Binding(
                    get: { scrubbing ?? r.position },
                    set: { scrubbing = $0 }
                ), in: 0...max(r.duration, 1)) { editing in
                    if !editing, let s = scrubbing {
                        ecu.seekReplay(to: s)
                        scrubbing = nil
                    }
                }
                .tint(Color.brand)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassEffect(in: .rect(cornerRadius: 24))
        }
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(seconds)
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }
}
