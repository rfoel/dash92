import SwiftUI

/// One line of the check-up report.
struct CheckupResult: Identifiable {
    let id: String
    let title: String
    let value: String
    let status: HealthStatus
    let detail: String
}

/// Pure evaluation of a warm-idle capture.
enum Checkup {
    /// Idle samples to collect (~30 s at 5 Hz).
    static let target = 150

    struct Conditions {
        var connected: Bool
        var warm: Bool
        var idling: Bool
        var stopped: Bool
        var all: Bool { connected && warm && idling && stopped }
    }

    static func conditions(_ d: ECUData, connected: Bool) -> Conditions {
        Conditions(connected: connected,
                   warm: (d.ectC ?? 0) >= 80,
                   idling: d.rpm > 400 && d.rpm < 1300 && (d.tpsPct ?? 0) < 3,
                   stopped: d.speedKmh < 3)
    }

    static func evaluate(_ samples: [ECUData], profile: VehicleProfile, dtcCount: Int) -> [CheckupResult] {
        guard !samples.isEmpty else { return [] }
        var out: [CheckupResult] = []
        func avg(_ xs: [Double]) -> Double? { xs.isEmpty ? nil : xs.reduce(0, +) / Double(xs.count) }

        // Idle speed and stability
        let rpms = samples.map(\.rpm)
        let rpm = avg(rpms) ?? 0
        let sd = (rpms.map { ($0 - rpm) * ($0 - rpm) }.reduce(0, +) / Double(rpms.count)).squareRoot()
        let targets = samples.compactMap(\.idleTargetRpm).filter { $0 > 300 }
        if let target = avg(targets) {
            let off = abs(rpm - target)
            out.append(CheckupResult(
                id: "idle", title: String(localized: "Idle speed"), value: "\(Fmt.num(rpm)) rpm",
                status: off <= 100 ? .ok : off <= 200 ? .warn : .bad,
                detail: String(localized: "ECU target \(Fmt.num(target)) rpm. Far off means the idle control (IACV) can't hold it: dirty throttle body, vacuum leak or a sticky IACV.")))
        } else {
            out.append(CheckupResult(
                id: "idle", title: String(localized: "Idle speed"), value: "\(Fmt.num(rpm)) rpm",
                status: (650...1000).contains(rpm) ? .ok : (550...1150).contains(rpm) ? .warn : .bad,
                detail: String(localized: "A warm OBD1 Honda idles around 700-900 rpm with no load.")))
        }
        out.append(CheckupResult(
            id: "stability", title: String(localized: "Idle stability"), value: "± \(Fmt.num(sd)) rpm",
            status: sd <= 30 ? .ok : sd <= 60 ? .warn : .bad,
            detail: String(localized: "How much the rpm wanders. A hunting or rough idle points to a vacuum leak, ignition or IACV trouble.")))

        // Vacuum
        if let map = avg(samples.compactMap(\.mapMbar)) {
            out.append(CheckupResult(
                id: "map", title: String(localized: "Idle vacuum"), value: "\(Fmt.num(map)) mbar",
                status: map <= 450 ? .ok : map <= 550 ? .warn : .bad,
                detail: String(localized: "Manifold pressure, lower = more vacuum. A healthy engine sits around 250-400 mbar at idle (a bit higher at altitude).")))
        }

        // Fuel trims
        if let stft = avg(samples.filter(\.closedLoop).compactMap(\.stftPct)) {
            out.append(CheckupResult(
                id: "stft", title: String(localized: "Short-term fuel trim (STFT)"), value: "\(Fmt.num(stft, 1, signed: true)) %",
                status: HealthMetric.stft.status(stft),
                detail: String(localized: "Average in closed loop. Positive = the ECU is adding fuel (lean), negative = removing (rich).")))
        }
        if profile.supports(.ltft), let ltft = avg(samples.compactMap(\.ltftPct)) {
            out.append(CheckupResult(
                id: "ltft", title: String(localized: "Long-term fuel trim (LTFT)"), value: "\(Fmt.num(ltft, 1, signed: true)) %",
                status: HealthMetric.ltft.status(ltft),
                detail: String(localized: "The correction the ECU has learned. Close to zero is ideal.")))
        }

        // O2 sensor activity: crossings of 0.45 V per 10 s, closed loop only
        let closed = samples.filter(\.closedLoop)
        let share = Double(closed.count) / Double(samples.count)
        if share < 0.5 {
            out.append(CheckupResult(
                id: "o2", title: String(localized: "O2 sensor"), value: String(localized: "open loop"),
                status: .warn,
                detail: String(localized: "The ECU stayed in open loop most of the time, so it isn't using the O2 sensor. Normal right after a start; warm and idling it should be closed.")))
        } else {
            let volts = closed.compactMap(\.o2V)
            var crossings = 0
            for (a, b) in zip(volts, volts.dropFirst()) where (a - 0.45) * (b - 0.45) < 0 { crossings += 1 }
            let per10s = Double(crossings) / (Double(volts.count) / 5) * 10
            out.append(CheckupResult(
                id: "o2", title: String(localized: "O2 sensor"), value: String(localized: "\(Fmt.num(per10s)) switches / 10 s"),
                status: per10s >= 5 ? .ok : per10s >= 2 ? .warn : .bad,
                detail: String(localized: "How often the sensor flips between rich and lean. A healthy one switches several times per 10 s; a slow or flat one is lazy or dead.")))
        }

        // Charging
        if let bat = avg(samples.compactMap(\.batteryV)) {
            out.append(CheckupResult(
                id: "battery", title: String(localized: "Alternator charging"), value: "\(Fmt.num(bat, 1)) V",
                status: HealthMetric.charging.status(bat),
                detail: String(localized: "Should be 13.7-14.5 V with the engine running. Lower: alternator or belt; higher: voltage regulator.")))
        }

        // Misfires and codes
        let misfires = Set(samples.flatMap(\.misfireCylinders)).sorted()
        out.append(CheckupResult(
            id: "misfire", title: String(localized: "Misfires"),
            value: misfires.isEmpty ? "0" : misfires.map { "#\($0)" }.joined(separator: " "),
            status: misfires.isEmpty ? .ok : .bad,
            detail: misfires.isEmpty
                ? String(localized: "No cylinder flagged a misfire during the test.")
                : String(localized: "Check plugs, wires, injector and compression on the flagged cylinders.")))
        out.append(CheckupResult(
            id: "dtc", title: String(localized: "Trouble codes"),
            value: dtcCount == 0 ? "0" : "\(dtcCount)",
            status: dtcCount == 0 ? .ok : .bad,
            detail: dtcCount == 0
                ? String(localized: "The ECU has no stored codes.")
                : String(localized: "See Trouble codes for what each one means.")))
        return out
    }
}

/// Guided check-up: warm idle, standing still, ~30 s of samples, then a report.
struct CheckupView: View {
    @ObservedObject var ecu: ECUManager
    @State private var samples: [ECUData] = []
    @State private var running = false
    @State private var results: [CheckupResult]?

    private var connected: Bool { ecu.state == .connected }
    private var conditions: Checkup.Conditions { Checkup.conditions(ecu.data, connected: connected) }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if let results {
                    report(results)
                } else {
                    intro
                    checklist
                    if running { progress }
                }
            }
            .padding(.horizontal)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background { DashboardBackground() }
        .navigationTitle("Check-up")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) { actionButton }
        #if DEBUG
        // `-checkupStart YES` starts right away, for screenshots.
        .onAppear { if UserDefaults.standard.bool(forKey: "checkupStart") { running = true } }
        #endif
        .task(id: running) {
            guard running else { return }
            while running, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard running else { break }
                guard connected else { running = false; break }
                if conditions.all { samples.append(ecu.data) }
                if samples.count >= Checkup.target {
                    results = Checkup.evaluate(samples, profile: VehicleStore.shared.profile,
                                               dtcCount: ecu.dtcs.count)
                    running = false
                }
            }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Warm idle test")
                .font(.display(32))
            Text("Park, let the engine reach operating temperature and leave it idling with no load (A/C and lights off). It takes about 30 seconds and pauses whenever a condition is lost.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }

    private var checklist: some View {
        let c = conditions
        return VStack(alignment: .leading, spacing: 12) {
            condition("Connected to the ECU", ok: c.connected)
            condition("Engine warm (80 °C or more)", ok: c.warm,
                      value: ecu.data.ectC.map { "\(Fmt.num($0)) °C" })
            condition("Idling, foot off the pedal", ok: c.idling,
                      value: connected ? "\(Fmt.num(ecu.data.rpm)) rpm" : nil)
            condition("Standing still", ok: c.stopped,
                      value: connected ? "\(Fmt.num(ecu.data.speedKmh)) km/h" : nil)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard()
    }

    private func condition(_ title: LocalizedStringKey, ok: Bool, value: String? = nil) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(ok ? .green : .secondary)
            Text(title)
            Spacer()
            if let value {
                Text(value).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(conditions.all ? "Recording…" : "Paused: waiting for the conditions above")
                .font(.subheadline.weight(.semibold))
            ProgressView(value: Double(samples.count), total: Double(Checkup.target))
                .tint(Color.brand)
        }
        .glassCard()
    }

    private func report(_ results: [CheckupResult]) -> some View {
        let worst = results.map(\.status).max() ?? .neutral
        let bad = results.filter { $0.status == .bad }.count
        let warn = results.filter { $0.status == .warn }.count
        return VStack(spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(worst == .bad ? "Something to check" : worst == .warn ? "Almost all good" : "All good")
                        .font(.display(32))
                    HStack(spacing: 8) {
                        StatusPill(status: .ok, text: String(localized: "\(results.count - bad - warn) normal"))
                        if warn > 0 { StatusPill(status: .warn, text: String(localized: "\(warn) attention")) }
                        if bad > 0 { StatusPill(status: .bad, text: String(localized: "\(bad) check")) }
                    }
                    if ecu.isDemo {
                        Text("Demo data")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: worst.icon)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(worst.color)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard()

            ForEach(results) { r in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(r.title).font(.headline)
                        Spacer()
                        StatusPill(status: r.status)
                    }
                    Text(r.value)
                        .font(.display(26))
                        .monospacedDigit()
                    Text(r.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassCard()
            }
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        Group {
            if results != nil {
                Button("Run again") { results = nil; samples = []; running = true }
            } else if running {
                Button("Cancel", role: .cancel) { running = false; samples = [] }
            } else {
                Button("Start") { samples = []; running = true }
                    .disabled(!connected)
            }
        }
        .buttonStyle(.glassProminent)
        .controlSize(.large)
        .tint(Color.brand)
        .padding(.bottom, 8)
    }
}
