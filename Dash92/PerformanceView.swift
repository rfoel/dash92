import SwiftUI

struct PerformanceView: View {
    @ObservedObject var ecu: ECUManager
    @StateObject private var meter = PerformanceMeter()

    private static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        List {
            Section {
                HStack {
                    GMeter(g: meter.liveG)
                        .frame(width: 140, height: 140)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 8) {
                        Text("\(Int(ecu.data.speedKmh))")
                            .font(.system(size: 44, weight: .heavy))
                            .monospacedDigit()
                        Text("km/h")
                            .foregroundStyle(.secondary)
                        if meter.phase != .idle {
                            Text(String(format: "%.2f s", locale: .current, meter.elapsed))
                                .font(.title3.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.orange)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            Section("0 – 100 km/h") {
                statusRow(armed: meter.phase == .armedAccel,
                          running: isRunningAccel,
                          armedText: String(localized: "Ready — stop the car and accelerate"),
                          kind: .accel0to100)
                if let best = meter.best0to100 {
                    row(String(localized: "Best"), String(format: "%.2f s · %.0f m", locale: .current, best.seconds, best.meters))
                }
                Button(meter.phase == .armedAccel || isRunningAccel ? String(localized: "Cancel") : String(localized: "Arm 0–100")) {
                    if meter.phase == .armedAccel || isRunningAccel {
                        meter.cancel()
                    } else {
                        meter.armAccel()
                    }
                }
            }

            Section("100 – 0 km/h (braking)") {
                statusRow(armed: meter.phase == .armedBrake,
                          running: isRunningBrake,
                          armedText: String(localized: "Ready — go past 100 km/h and brake to a stop"),
                          kind: .brake100to0)
                if let best = meter.bestBrake {
                    row(String(localized: "Best"), String(format: String(localized: "%.1f m · %.2f s · %.2f G max"), locale: .current,
                                         best.meters, best.seconds, best.maxG))
                }
                Button(meter.phase == .armedBrake || isRunningBrake ? String(localized: "Cancel") : String(localized: "Arm 100–0")) {
                    if meter.phase == .armedBrake || isRunningBrake {
                        meter.cancel()
                    } else {
                        meter.armBrake()
                    }
                }
            }

            Section("History") {
                if meter.runs.isEmpty {
                    Text("No runs yet.")
                        .foregroundStyle(.secondary)
                }
                ForEach(meter.runs.reversed()) { run in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(run.kind == .accel0to100 ? "0–100 km/h" : "100–0 km/h")
                            .font(.subheadline.weight(.semibold))
                        HStack {
                            Text(String(format: "%.2f s", locale: .current, run.seconds))
                            Text("·")
                            Text(String(format: "%.0f m", locale: .current, run.meters))
                            Text("·")
                            Text(String(format: String(localized: "%.2f G max"), locale: .current, run.maxG))
                            Spacer()
                            Text(Self.dateFmt.string(from: run.date))
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .navigationTitle("Performance")
        .dashboardBackground()
        .onAppear { meter.start(ecu: ecu) }
        .onDisappear { meter.stop() }
    }

    private var isRunningAccel: Bool {
        if case .runningAccel = meter.phase { return true }
        return false
    }

    private var isRunningBrake: Bool {
        if case .runningBrake = meter.phase { return true }
        return false
    }

    @ViewBuilder
    private func statusRow(armed: Bool, running: Bool, armedText: String, kind: PerfRun.Kind) -> some View {
        if running {
            Label("Measuring…", systemImage: "timer")
                .foregroundStyle(.orange)
        } else if armed {
            Label(armedText, systemImage: "flag")
                .foregroundStyle(.green)
        } else if let last = meter.runs.last(where: { $0.kind == kind }) {
            row(String(localized: "Last"), kind == .accel0to100
                ? String(format: "%.2f s · %.0f m", locale: .current, last.seconds, last.meters)
                : String(format: String(localized: "%.1f m · %.2f s · %.2f G max"), locale: .current, last.meters, last.seconds, last.maxG))
        }
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
    }
}

/// Friction-circle G meter: dot shows current lateral/longitudinal acceleration.
struct GMeter: View {
    let g: (x: Double, y: Double)
    private let maxG = 1.2

    var body: some View {
        GeometryReader { geo in
            let r = min(geo.size.width, geo.size.height) / 2
            ZStack {
                ForEach([1.0, 0.5], id: \.self) { ring in
                    Circle()
                        .stroke(Color(.systemGray4), lineWidth: 1)
                        .frame(width: r * 2 * ring / maxG * 1.0,
                               height: r * 2 * ring / maxG * 1.0)
                }
                Path { p in
                    p.move(to: CGPoint(x: 0, y: r)); p.addLine(to: CGPoint(x: r * 2, y: r))
                    p.move(to: CGPoint(x: r, y: 0)); p.addLine(to: CGPoint(x: r, y: r * 2))
                }
                .stroke(Color(.systemGray5), lineWidth: 1)

                Circle()
                    .fill(.red)
                    .frame(width: 12, height: 12)
                    .offset(x: min(max(g.x / maxG, -1), 1) * r,
                            y: min(max(g.y / maxG, -1), 1) * r)
                    .animation(.linear(duration: 0.05), value: g.x)

                Text(String(format: "%.2f G", locale: .current, sqrt(g.x * g.x + g.y * g.y)))
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .position(x: r, y: r * 2 - 10)
            }
            .frame(width: r * 2, height: r * 2)
        }
        .aspectRatio(1, contentMode: .fit)
    }
}
