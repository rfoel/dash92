import Charts
import SwiftUI

/// One engine-health indicator tracked across trips (from `TripStats`).
/// Values are in display units (minutes, %, V, mbar…).
enum HealthMetric: String, CaseIterable, Identifiable {
    case preCrankBat, charging, ltft, stft, o2, warmup, idleMap, maxECT, maxKnock, kmPerL, idleShare

    var id: String { rawValue }

    var title: String {
        switch self {
        case .preCrankBat: String(localized: "Battery before cranking")
        case .charging: String(localized: "Alternator charging")
        case .ltft: String(localized: "Long-term fuel trim (LTFT)")
        case .stft: String(localized: "Short-term fuel trim (STFT)")
        case .o2: String(localized: "O2 sensor")
        case .warmup: String(localized: "Warm-up time")
        case .idleMap: String(localized: "Idle vacuum")
        case .maxECT: String(localized: "Max temperature")
        case .maxKnock: String(localized: "Peak knock")
        case .kmPerL: String(localized: "Estimated economy")
        case .idleShare: String(localized: "Idle time")
        }
    }

    var icon: String {
        switch self {
        case .preCrankBat: "minus.plus.batteryblock"
        case .charging: "bolt.batteryblock"
        case .ltft: "plusminus.circle"
        case .stft: "plusminus"
        case .o2: "waveform.path.ecg"
        case .warmup: "thermometer.low"
        case .idleMap: "gauge.with.dots.needle.bottom.50percent"
        case .maxECT: "thermometer.high"
        case .maxKnock: "waveform"
        case .kmPerL: "fuelpump"
        case .idleShare: "hourglass"
        }
    }

    var unit: String {
        switch self {
        case .preCrankBat, .charging, .maxKnock: "V"
        case .ltft, .stft: "%"
        case .o2: String(localized: "% rich")
        case .warmup: "min"
        case .idleMap: "mbar"
        case .maxECT: "°C"
        case .kmPerL: "km/L"
        case .idleShare: String(localized: "% idle")
        }
    }

    var digits: Int {
        switch self {
        case .preCrankBat, .charging, .ltft, .stft, .warmup, .kmPerL: 1
        case .maxKnock: 2
        default: 0
        }
    }

    /// What it measures and why it matters, in one or two sentences.
    var info: String {
        switch self {
        case .preCrankBat:
            String(localized: "Voltage with the key on, before cranking — shows the battery's resting health. Dropping trip after trip means the battery is losing capacity.")
        case .charging:
            String(localized: "Highest voltage with the engine running (dot) and the range down to the lowest (bar, includes the cranking dip). The alternator should reach 13.7–14.5 V; below that it isn't charging the battery, above it may be overcharging (regulator).")
        case .ltft:
            String(localized: "Mixture correction the ECU has learned, with the engine warm. Close to 0% is ideal; constantly positive = lean (vacuum leak, weak pump), negative = rich (leaking injector, O2 sensor).")
        case .stft:
            String(localized: "Instant mixture correction, averaged with the engine warm in closed loop. Should stay close to 0%.")
        case .o2:
            String(localized: "Share of closed-loop time the O2 sensor read rich. A healthy sensor swings and stays near 50%; far from that means a lazy sensor or a skewed mixture.")
        case .warmup:
            String(localized: "From a cold start to 80 °C. Only shown for cold starts. If it keeps getting longer, the thermostat may be sticking open.")
        case .idleMap:
            String(localized: "Manifold pressure at idle, engine warm. Lower = more vacuum. The absolute value depends on altitude; compare with the car's own history — rising over time suggests a vacuum leak, retarded timing or wear.")
        case .maxECT:
            String(localized: "Highest engine temperature in the trip. Normal is 85–100 °C, with the fan holding it in traffic. Above 105 °C is overheating.")
        case .maxKnock:
            String(localized: "Highest knock sensor signal. Isolated spikes are normal; a steady rise means knock (bad fuel, lean mixture or carbon build-up).")
        case .kmPerL:
            String(localized: "Distance ÷ fuel estimated from the injectors on each trip. Short trips and traffic pull it down.")
        case .idleShare:
            String(localized: "Share of time with the engine running and the car stopped (traffic, warm-up). Explains much of the variation in economy.")
        }
    }

    var reference: String? {
        switch self {
        case .preCrankBat: String(localized: "Healthy: 12.2 V or more")
        case .charging: String(localized: "Expected: 13.7–14.5 V")
        case .ltft, .stft: String(localized: "Ideal: ±5% · concerning beyond ±10%")
        case .o2: String(localized: "Ideal: close to 50%")
        case .warmup: String(localized: "Typical: up to 12 min")
        case .maxECT: String(localized: "Normal: 85–100 °C")
        default: nil
        }
    }

    /// Healthy band, shaded on the charts.
    var band: ClosedRange<Double>? {
        switch self {
        case .preCrankBat: 12.2...12.9
        case .charging: 13.7...14.5
        case .ltft, .stft: -5...5
        case .o2: 35...65
        case .warmup: 0...12
        case .maxECT: 85...100
        default: nil
        }
    }

    func value(_ t: TripSummary) -> Double? {
        guard let st = t.stats else { return nil }
        switch self {
        case .preCrankBat: return st.preCrankBat
        case .charging: return st.maxBat
        // This ECU leaves 0x22 at 0x80 (no learned trim): exactly 0 = no data.
        case .ltft: return st.ltftWarmAvg.flatMap { $0 == 0 ? nil : $0 }
        case .stft: return st.stftWarmAvg
        case .o2: return st.o2RichFrac.map { $0 * 100 }
        case .warmup: return st.warmupSec.map { $0 / 60 }
        case .idleMap: return st.idleMapWarmAvg
        case .maxECT: return st.maxECT
        case .maxKnock: return st.maxKnock
        case .kmPerL:
            guard t.distanceKm >= 3, st.fuelEstL > 0.2 else { return nil }
            return t.distanceKm / st.fuelEstL
        case .idleShare:
            let total = st.idleSec + st.movingSec
            return total > 120 ? st.idleSec / total * 100 : nil
        }
    }

    /// Lower end for range metrics (charging: min battery while running).
    func low(_ t: TripSummary) -> Double? {
        self == .charging ? t.stats?.minBat : nil
    }

    func status(_ v: Double, low: Double? = nil) -> HealthStatus {
        switch self {
        case .preCrankBat:
            return v >= 12.2 ? .ok : v >= 12.0 ? .warn : .bad
        case .charging:
            // Judged on the peak: the minimum includes the cranking dip.
            return v > 14.8 ? .bad : v > 14.5 ? .warn : v >= 13.7 ? .ok : v >= 13.3 ? .warn : .bad
        case .ltft, .stft:
            return abs(v) <= 5 ? .ok : abs(v) <= 10 ? .warn : .bad
        case .o2:
            return (35...65).contains(v) ? .ok : (20...80).contains(v) ? .warn : .bad
        case .warmup:
            return v <= 12 ? .ok : v <= 20 ? .warn : .bad
        case .maxECT:
            return v > 105 ? .bad : v > 100 ? .warn : v >= 70 ? .ok : .neutral
        case .idleMap, .maxKnock, .kmPerL, .idleShare:
            return .neutral
        }
    }

    func format(_ v: Double) -> String {
        Fmt.num(v, digits, signed: self == .ltft || self == .stft)
    }
}

/// Trends of the per-trip engine stats, with reference bands.
struct EngineHealthView: View {
    /// Not observed: the logger publishes at 5 Hz while recording.
    let logger: TripLogger
    let ecu: ECUManager
    @State private var trips: [TripSummary] = []
    @State private var loaded = false
    @Environment(\.verticalSizeClass) private var vSizeClass

    struct Point: Identifiable {
        let id: UUID
        let date: Date
        let value: Double
        let low: Double?
    }

    private func points(_ m: HealthMetric) -> [Point] {
        trips.compactMap { t in
            m.value(t).map { Point(id: t.id, date: t.start, value: $0, low: m.low(t)) }
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            let withData = HealthMetric.allCases.filter { !points($0).isEmpty }
            let empty = HealthMetric.allCases.filter { points($0).isEmpty }
            VStack(spacing: 14) {
                summary(withData)
                checkupLink
                if !withData.isEmpty {
                    let columns = vSizeClass == .compact
                        ? [GridItem(.flexible(), spacing: 14, alignment: .top), GridItem(.flexible(), spacing: 14, alignment: .top)]
                        : [GridItem(.flexible(), alignment: .top)]
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(withData) { MetricCard(metric: $0, points: points($0)).id($0.id) }
                    }
                }
                if !empty.isEmpty, loaded {
                    waiting(empty).id("waiting")
                }
            }
            .padding(.horizontal)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .background { DashboardBackground() }
        .navigationTitle("Engine health")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            trips = logger.trips.filter { $0.end != nil && $0.demo != true }
            loaded = true
            #if DEBUG
            // `-listScroll <metric id>|waiting`, for screenshots.
            if let id = UserDefaults.standard.string(forKey: "listScroll") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { proxy.scrollTo(id, anchor: .top) }
            }
            #endif
        }
        }
    }

    private var checkupLink: some View {
        NavigationLink {
            CheckupView(ecu: ecu).landscapeChrome()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "stethoscope")
                    .font(.title2)
                    .foregroundStyle(Color.brand)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Run a check-up")
                        .font(.headline)
                    Text("30 seconds at warm idle: idle, vacuum, trims, O2, charging, misfires")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .glassCard()
    }

    @ViewBuilder
    private func summary(_ metrics: [HealthMetric]) -> some View {
        let analysed = trips.filter { $0.stats != nil }.count
        let statuses = metrics.map { m -> HealthStatus in
            guard let last = points(m).last else { return .neutral }
            return m.status(last.value, low: last.low)
        }
        let ok = statuses.filter { $0 == .ok }.count
        let warn = statuses.filter { $0 == .warn }.count
        let bad = statuses.filter { $0 == .bad }.count
        let worst = statuses.max() ?? .neutral

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline(worst: worst, rated: ok + warn + bad))
                        .font(.display(32))
                    Text("Latest reading of each indicator · \(analysed) of \(trips.count) trips with data")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Image(systemName: worst == .neutral ? "stethoscope" : worst.icon)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(worst == .neutral ? Color.brand : worst.color)
            }
            if ok + warn + bad > 0 {
                HStack(spacing: 8) {
                    if ok > 0 { StatusPill(status: .ok, text: String(localized: "\(ok) normal")) }
                    if warn > 0 { StatusPill(status: .warn, text: String(localized: "\(warn) attention")) }
                    if bad > 0 { StatusPill(status: .bad, text: String(localized: "\(bad) check")) }
                }
            }
        }
        .glassCard()
    }

    private func headline(worst: HealthStatus, rated: Int) -> String {
        guard loaded, rated > 0 else { return trips.isEmpty ? String(localized: "No trips yet") : String(localized: "Collecting data") }
        switch worst {
        case .bad: return String(localized: "Something to check")
        case .warn: return String(localized: "Almost all good")
        default: return String(localized: "Healthy engine")
        }
    }

    private func waiting(_ metrics: [HealthMetric]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            CardHeader(title: String(localized: "Waiting for data"), icon: "clock")
            Text("These indicators appear as the app records trips with full telemetry (5 Hz). Older trips don't have these measurements.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            ForEach(metrics) { m in
                Label(m.title, systemImage: m.icon)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .glassCard()
    }
}

private struct MetricCard: View {
    let metric: HealthMetric
    let points: [EngineHealthView.Point]

    var body: some View {
        let last = points.last!
        let status = metric.status(last.value, low: last.low)
        let values = points.map(\.value)
        let mean = values.reduce(0, +) / Double(values.count)

        VStack(alignment: .leading, spacing: 10) {
            CardHeader(title: metric.title, icon: metric.icon) {
                if status != .neutral { StatusPill(status: status) }
            }

            HStack(alignment: .firstTextBaseline, spacing: 18) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(lastText(last))
                        .font(.display(40))
                        .monospacedDigit()
                    Text(metric.unit)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 1) {
                    HStack(spacing: 4) {
                        if let trend = trend(values) {
                            Image(systemName: trend)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                        }
                        Text("average \(metric.format(mean))")
                            .font(.subheadline.monospacedDigit())
                    }
                    Text(points.count == 1 ? String(localized: "1 trip") : String(localized: "\(points.count) trips"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let low = last.low {
                        Text("min \(metric.format(low)) (includes cranking)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if points.count > 1 { chart }

            Text(metric.info)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let ref = metric.reference {
                Label(ref, systemImage: "ruler")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
        .glassCard()
    }

    private func lastText(_ p: EngineHealthView.Point) -> String {
        metric.format(p.value)
    }

    /// Arrow comparing the latest few trips with the ones before them.
    private func trend(_ v: [Double]) -> String? {
        guard v.count >= 4 else { return nil }
        let n = min(5, v.count / 2)
        let recent = v.suffix(n).reduce(0, +) / Double(n)
        let before = v.dropLast(n).suffix(n).reduce(0, +) / Double(n)
        let scale = max(abs(before), 0.001)
        let change = (recent - before) / scale
        if abs(change) < 0.03 { return "arrow.right" }
        return change > 0 ? "arrow.up.right" : "arrow.down.right"
    }

    private var chart: some View {
        let values = points.flatMap { [$0.value] + ($0.low.map { [$0] } ?? []) }
        let band = metric.band
        var lo = values.min()!, hi = values.max()!
        if let band { lo = min(lo, band.lowerBound); hi = max(hi, band.upperBound) }
        let pad = max((hi - lo) * 0.12, 0.05)
        let domain = (lo - pad)...(hi + pad)

        return Chart {
            if let band {
                RectangleMark(yStart: .value("min", band.lowerBound), yEnd: .value("max", band.upperBound))
                    .foregroundStyle(.green.opacity(0.12))
            }
            ForEach(points) { p in
                if let low = p.low {
                    RuleMark(x: .value(String(localized: "Date"), p.date),
                             yStart: .value(String(localized: "min"), low), yEnd: .value(String(localized: "max"), p.value))
                        .lineStyle(StrokeStyle(lineWidth: 3, lineCap: .round))
                        .foregroundStyle(Color.series1.opacity(0.22))
                    PointMark(x: .value(String(localized: "Date"), p.date), y: .value(metric.unit, p.value))
                        .foregroundStyle(Color.series1)
                        .symbolSize(p.id == points.last?.id ? 70 : 22)
                } else {
                    LineMark(x: .value(String(localized: "Date"), p.date), y: .value(metric.unit, p.value))
                        .foregroundStyle(Color.series1.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                    PointMark(x: .value(String(localized: "Date"), p.date), y: .value(metric.unit, p.value))
                        .foregroundStyle(Color.series1)
                        .symbolSize(p.id == points.last?.id ? 70 : 22)
                }
            }
        }
        .chartYScale(domain: domain)
        .chartXScale(range: .plotDimension(startPadding: 6, endPadding: 16))
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                AxisValueLabel(format: .dateTime.day(.twoDigits).month(.twoDigits).locale(Fmt.locale))
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
                AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.num(d, metric.digits > 0 && (domain.upperBound - domain.lowerBound) < 5 ? 1 : 0)) } }
            }
        }
        .frame(height: 120)
    }
}
