import Charts
import SwiftUI

/// Another recorded trip that may share this one's route.
struct RouteCandidate {
    let trip: TripSummary
    let url: URL
}

/// Compares a trip with the others driven on the same route (same start and
/// end within `radius`, same direction, similar distance): how long it took
/// and its economy against the usual, plus a small history chart.
struct SameRouteCard: View {
    let trip: TripSummary
    /// From `matches(for:url:in:)`, non-empty.
    let others: [TripSummary]

    private static let radius = 400.0   // metres

    var body: some View { card(others) }

    // MARK: Matching

    static func matches(for trip: TripSummary, url: URL, in candidates: [RouteCandidate]) async -> [TripSummary] {
        guard trip.end != nil, trip.distanceKm >= 1,
              let mine = await endpoints(trip, url) else { return [] }
        var out: [TripSummary] = []
        for c in candidates where c.trip.id != trip.id && c.trip.end != nil {
            let ratio = c.trip.distanceKm / trip.distanceKm
            guard (0.75...1.33).contains(ratio), let theirs = await endpoints(c.trip, c.url) else { continue }
            if metres(mine.start, theirs.start) < radius,
               metres(mine.end, theirs.end) < radius {
                out.append(c.trip)
            }
        }
        return out.sorted { $0.start < $1.start }
    }

    private static func endpoints(_ t: TripSummary, _ url: URL) async -> (start: [Double], end: [Double])? {
        let route = await TripThumbnails.shared.route(id: t.id, url: url, cacheable: true)
        guard let a = route.first, let b = route.last, route.count > 1 else { return nil }
        return (a, b)
    }

    private static func metres(_ a: [Double], _ b: [Double]) -> Double {
        let dLat = (b[0] - a[0]) * 111_320
        let dLon = (b[1] - a[1]) * 111_320 * cos(a[0] * .pi / 180)
        return (dLat * dLat + dLon * dLon).squareRoot()
    }

    // MARK: Card

    private func card(_ others: [TripSummary]) -> some View {
        let durations = others.map(\.duration)
        let usualMin = durations.reduce(0, +) / Double(durations.count) / 60
        let mineMin = trip.duration / 60
        let economies = others.compactMap { HealthMetric.kmPerL.value($0) }
        let usualKmPerL = economies.isEmpty ? nil : economies.reduce(0, +) / Double(economies.count)
        let mineKmPerL = HealthMetric.kmPerL.value(trip)
        let best = durations.min().map { $0 / 60 }

        return VStack(alignment: .leading, spacing: 12) {
            CardHeader(title: String(localized: "Same route"), icon: "arrow.triangle.swap") {
                Text(others.count == 1 ? String(localized: "1 other trip") : String(localized: "\(others.count) other trips"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 0) {
                Metric(value: Fmt.num(usualMin), label: String(localized: "usual min"), size: 26)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Metric(value: best.map { Fmt.num($0) } ?? "--", label: String(localized: "best min"), size: 26)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Metric(value: usualKmPerL.map { Fmt.num($0, 1) } ?? "--", label: String(localized: "usual km/L"), size: 26)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: 6) {
                comparison(timeText(mine: mineMin, usual: usualMin), up: mineMin > usualMin,
                           better: mineMin <= usualMin)
                if let mineKmPerL, let usualKmPerL {
                    let change = (mineKmPerL - usualKmPerL) / usualKmPerL * 100
                    comparison(economyText(change), up: change >= 0, better: change >= 0)
                }
            }

            chart(others, highlight: mineMin)
        }
        .glassCard()
    }

    /// `up`: the value went up (arrow direction); `better`: colour.
    private func comparison(_ text: String, up: Bool, better: Bool) -> some View {
        Label(text, systemImage: up ? "arrow.up.right.circle.fill" : "arrow.down.right.circle.fill")
            .font(.subheadline.weight(.medium))
            .foregroundStyle(better ? Color.green : Color.orange)
            .symbolRenderingMode(.hierarchical)
    }

    private func timeText(mine: Double, usual: Double) -> String {
        let diff = mine - usual
        if abs(diff) < 1 { return String(localized: "About the usual time") }
        let n = Fmt.num(abs(diff))
        return diff < 0 ? String(localized: "\(n) min faster than usual") : String(localized: "\(n) min slower than usual")
    }

    private func economyText(_ change: Double) -> String {
        if abs(change) < 3 { return String(localized: "Usual economy") }
        let n = Fmt.num(abs(change))
        return change > 0 ? String(localized: "\(n)% more economical") : String(localized: "\(n)% less economical")
    }

    /// Duration of every trip on the route, this one highlighted.
    private func chart(_ others: [TripSummary], highlight mineMin: Double) -> some View {
        let all = (others + [trip]).sorted { $0.start < $1.start }
        return Chart(all) { t in
            BarMark(x: .value(String(localized: "Date"), t.start, unit: .day),
                    y: .value("min", t.duration / 60))
                .foregroundStyle(t.id == trip.id ? Color.series1 : Color.secondary.opacity(0.35))
                .cornerRadius(3)
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisValueLabel(format: .dateTime.day(.twoDigits).month(.twoDigits).locale(Fmt.locale))
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { v in
                AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.num(d)) } }
            }
        }
        .frame(height: 90)
        .accessibilityLabel(String(localized: "Duration of each trip on this route"))
    }
}
