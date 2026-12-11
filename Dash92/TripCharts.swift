import Charts
import SwiftUI

/// One line on a telemetry chart.
struct ChartLine: Identifiable {
    let channel: Channel
    let name: String
    let color: Color
    var unit: String
    var digits: Int = 0
    var id: Channel { channel }
}

/// The trip's telemetry, one card per system. Every chart shares the x axis
/// (minutes since start) and the scrub cursor.
struct TripCharts: View {
    let series: TripSeries
    let scrub: ScrubState

    private var xDomain: ClosedRange<Double> { 0...max(series.durationMin, 0.1) }

    var body: some View {
        card(String(localized: "Speed and rpm"), icon: "speedometer", [.spd, .rpm]) {
            chart([ChartLine(channel: .spd, name: String(localized: "Speed"), color: .series1, unit: "km/h")],
                  area: true, yFloor: 0)
            chart([ChartLine(channel: .rpm, name: "RPM", color: .series2, unit: "rpm")],
                  highlight: series.vtec, highlightName: "VTEC", yFloor: 0)
        }
        card(String(localized: "Temperatures"), icon: "thermometer.medium", [.ect, .iat]) {
            chart([ChartLine(channel: .ect, name: String(localized: "Engine (ECT)"), color: .series1, unit: "°C"),
                   ChartLine(channel: .iat, name: String(localized: "Intake (IAT)"), color: .series2, unit: "°C")],
                  band: 85...100)
        }
        card(String(localized: "Intake and load"), icon: "gauge.with.dots.needle.bottom.50percent", [.map, .tps, .load]) {
            chart([ChartLine(channel: .map, name: "MAP", color: .series1, unit: "mbar")], yFloor: 0)
            chart([ChartLine(channel: .tps, name: String(localized: "Throttle (TPS)"), color: .series2, unit: "%"),
                   ChartLine(channel: .load, name: String(localized: "Load"), color: .series3, unit: "%")],
                  yDomain: 0...100)
        }
        card(String(localized: "Mixture"), icon: "drop.halffull", [.stft, .ltft, .o2]) {
            chart([ChartLine(channel: .stft, name: "STFT", color: .series1, unit: "%", digits: 1),
                   ChartLine(channel: .ltft, name: "LTFT", color: .series2, unit: "%", digits: 1)],
                  band: -5...5, rule: 0, symmetric: 10)
            chart([ChartLine(channel: .o2, name: String(localized: "O2 sensor"), color: .series3, unit: "V", digits: 2)],
                  rule: 0.45, yDomain: 0...1)
        }
        card(String(localized: "Ignition"), icon: "bolt", [.ign, .knk]) {
            chart([ChartLine(channel: .ign, name: String(localized: "Advance"), color: .series1, unit: "°", digits: 1)])
            chart([ChartLine(channel: .knk, name: String(localized: "Knock (peak)"), color: .series3, unit: "V", digits: 2)],
                  yFloor: 0)
        }
        card(String(localized: "Electrical"), icon: "minus.plus.batteryblock", [.bat]) {
            chart([ChartLine(channel: .bat, name: String(localized: "Battery"), color: .series1, unit: "V", digits: 1)],
                  band: 13.7...14.5)
        }
        if !series.stale.isEmpty {
            Label("Grey bands: the ECU stopped responding and the data froze — left out of the charts.",
                  systemImage: "pause.rectangle")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
        }
    }

    /// Card with its sub-charts; hidden entirely when none has data.
    @ViewBuilder
    private func card<C: View>(_ title: String, icon: String, _ channels: [Channel],
                               @ViewBuilder _ charts: () -> C) -> some View {
        let content = charts()
        if channels.contains(where: { !series.points($0).isEmpty }) {
            VStack(alignment: .leading, spacing: 14) {
                CardHeader(title: title, icon: icon)
                content
            }
            .glassCard()
            .id(title)
        }
    }

    @ViewBuilder
    private func chart(_ lines: [ChartLine],
                       area: Bool = false,
                       highlight: [ClosedRange<Double>] = [],
                       highlightName: String? = nil,
                       band: ClosedRange<Double>? = nil,
                       rule: Double? = nil,
                       yDomain: ClosedRange<Double>? = nil,
                       yFloor: Double? = nil,
                       symmetric: Double? = nil) -> some View {
        let present = lines.filter { !series.points($0.channel).isEmpty }
        if !present.isEmpty {
            TelemetryChart(series: series, lines: present, scrub: scrub, xDomain: xDomain,
                           area: area, highlight: highlight, highlightName: highlightName,
                           band: band, rule: rule,
                           yDomain: yDomain ?? autoDomain(present, band: band, floor: yFloor, symmetric: symmetric))
        }
    }

    private func autoDomain(_ lines: [ChartLine], band: ClosedRange<Double>?,
                            floor: Double?, symmetric: Double?) -> ClosedRange<Double> {
        let ys = lines.flatMap { series.points($0.channel).map(\.y) }
        var lo = ys.min() ?? 0, hi = ys.max() ?? 1
        if let band { lo = min(lo, band.lowerBound); hi = max(hi, band.upperBound) }
        if let symmetric {
            let m = max(abs(lo), abs(hi), symmetric)
            return -m...m
        }
        let pad = max((hi - lo) * 0.08, 0.05)
        lo = floor.map { max($0, lo - pad) } ?? lo - pad
        return lo...(hi + pad)
    }
}

struct TelemetryChart: View {
    let series: TripSeries
    let lines: [ChartLine]
    let scrub: ScrubState
    let xDomain: ClosedRange<Double>
    var area = false
    var highlight: [ClosedRange<Double>] = []
    var highlightName: String?
    var band: ClosedRange<Double>?
    var rule: Double?
    let yDomain: ClosedRange<Double>

    /// Round-minute ticks; none hugging the right edge (its label would clip).
    private var xTicks: [Double] {
        let span = xDomain.upperBound - xDomain.lowerBound
        let step = [1.0, 2, 5, 10, 15, 20, 30, 60, 120].first { span / $0 <= 5 } ?? 240
        return Array(stride(from: 0, through: span - step * 0.35, by: step))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ChartLegend(series: series, lines: lines, scrub: scrub,
                        highlightName: highlight.isEmpty ? nil : highlightName)
            Chart {
                ForEach(Array(series.stale.enumerated()), id: \.offset) { _, r in
                    RectangleMark(xStart: .value("t", r.lowerBound), xEnd: .value("t", r.upperBound))
                        .foregroundStyle(.gray.opacity(0.22))
                }
                ForEach(Array(highlight.enumerated()), id: \.offset) { _, r in
                    RectangleMark(xStart: .value("t", r.lowerBound), xEnd: .value("t", max(r.upperBound, r.lowerBound + 0.05)))
                        .foregroundStyle(Color.series3.opacity(0.22))
                }
                if let band {
                    RectangleMark(yStart: .value("min", band.lowerBound), yEnd: .value("max", band.upperBound))
                        .foregroundStyle(.green.opacity(0.1))
                }
                if let rule {
                    RuleMark(y: .value("ref", rule))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .foregroundStyle(.secondary.opacity(0.6))
                }
                ForEach(lines) { line in
                    ForEach(series.points(line.channel)) { p in
                        if area {
                            AreaMark(x: .value("min", p.x), y: .value(line.name, p.y),
                                     series: .value("s", "\(line.name)\(p.seg)"), stacking: .unstacked)
                                .foregroundStyle(line.color.opacity(0.15))
                        }
                        LineMark(x: .value("min", p.x), y: .value(line.name, p.y),
                                 series: .value("s", "\(line.name)\(p.seg)"))
                            .foregroundStyle(line.color)
                            .lineStyle(StrokeStyle(lineWidth: 1.6, lineJoin: .round))
                    }
                }
            }
            .chartXScale(domain: xDomain)
            .chartYScale(domain: yDomain)
            .chartXAxis {
                AxisMarks(values: xTicks) { v in
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                    AxisValueLabel { if let m = v.as(Double.self) { Text("\(Int(m.rounded())) min") } }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                    AxisValueLabel {
                        // Fixed width so every chart's plot area lines up (shared cursor).
                        if let d = v.as(Double.self) {
                            Text(Fmt.num(d, yDomain.upperBound - yDomain.lowerBound < 3 ? 1 : 0))
                                .frame(width: 34, alignment: .trailing)
                        }
                    }
                }
            }
            .chartOverlay { proxy in
                ScrubLayer(proxy: proxy, series: series, lines: lines, scrub: scrub, xDomain: xDomain)
            }
            .frame(height: 120)
        }
    }
}

/// Colour key; shows each line's value at the cursor while scrubbing.
private struct ChartLegend: View {
    let series: TripSeries
    let lines: [ChartLine]
    let scrub: ScrubState
    let highlightName: String?

    var body: some View {
        HStack(spacing: 12) {
            ForEach(lines) { line in
                HStack(spacing: 5) {
                    Capsule().fill(line.color).frame(width: 12, height: 3)
                    Text(line.name).foregroundStyle(.secondary)
                    if let x = scrub.x {
                        Text("\(Fmt.num(series.value(line.channel, at: x), line.digits)) \(line.unit)")
                            .fontWeight(.semibold)
                            .monospacedDigit()
                    }
                }
            }
            if let highlightName {
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(Color.series3.opacity(0.35)).frame(width: 12, height: 9)
                    Text(highlightName).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if scrub.x == nil, let unit = lines.first?.unit {
                Text(unit).foregroundStyle(.tertiary)
            }
        }
        .font(.caption)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

/// Touch layer over the plot: tap or long-press-and-drag moves the shared
/// cursor (a plain drag still scrolls the page); draws the cursor line + dots.
private struct ScrubLayer: View {
    let proxy: ChartProxy
    let series: TripSeries
    let lines: [ChartLine]
    let scrub: ScrubState
    let xDomain: ClosedRange<Double>

    var body: some View {
        GeometryReader { geo in
            let plot = proxy.plotFrame.map { geo[$0] } ?? geo.frame(in: .local)
            ZStack(alignment: .topLeading) {
                Rectangle()
                    .fill(.clear)
                    .contentShape(.rect)
                    .onTapGesture { loc in set(loc.x, plot) }
                    .gesture(
                        LongPressGesture(minimumDuration: 0.2)
                            .sequenced(before: DragGesture(minimumDistance: 0))
                            .onChanged { value in
                                if case .second(true, let drag?) = value { set(drag.location.x, plot) }
                            }
                    )
                if let x = scrub.x, let px = proxy.position(forX: x) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.55))
                        .frame(width: 1, height: plot.height)
                        .position(x: plot.minX + px, y: plot.midY)
                        .allowsHitTesting(false)
                    ForEach(lines) { line in
                        if let y = series.value(line.channel, at: x), let py = proxy.position(forY: y) {
                            Circle()
                                .fill(line.color)
                                .stroke(Color(.systemBackground), lineWidth: 2)
                                .frame(width: 9, height: 9)
                                .position(x: plot.minX + px, y: plot.minY + py)
                                .allowsHitTesting(false)
                        }
                    }
                }
            }
        }
    }

    private func set(_ locX: CGFloat, _ plot: CGRect) {
        guard let v: Double = proxy.value(atX: locX - plot.minX) else { return }
        scrub.x = min(max(v, xDomain.lowerBound), xDomain.upperBound)
    }
}
