import SwiftUI

struct TripsView: View {
    @ObservedObject var trips: TripLogger
    /// For the detail's derived fuel estimate on trips without stats.
    var injectorFlowCcMin: Double = 240
    @State private var debugOpen: UUID?

    private var visible: [TripSummary] { trips.trips.reversed() }

    private var months: [(month: Date, items: [TripSummary])] {
        let cal = Calendar.current
        let groups = Dictionary(grouping: visible) {
            cal.date(from: cal.dateComponents([.year, .month], from: $0.start))!
        }
        return groups.keys.sorted(by: >).map { ($0, groups[$0]!.sorted { $0.start > $1.start }) }
    }

    var body: some View {
        List {
            if visible.isEmpty {
                ContentUnavailableView("No trips",
                                       systemImage: "map",
                                       description: Text("Trips are recorded automatically while the app is connected to the car."))
                    .cardRow(top: 60)
            } else {
                TripsTotals(trips: visible.filter { $0.demo != true })
                    .cardRow(top: 8, bottom: 4)
            }
            ForEach(months, id: \.month) { group in
                Section {
                    ForEach(group.items) { trip in
                        ZStack {
                            // Hidden link: keeps the card free of the list chevron.
                            NavigationLink(value: trip.id) { EmptyView() }.opacity(0)
                            TripRow(trip: trip, url: trips.fileURL(for: trip))
                        }
                        .cardRow()
                    }
                    .onDelete { offsets in
                        for offset in offsets { trips.deleteTrip(group.items[offset]) }
                    }
                } header: {
                    MonthHeader(month: group.month, items: group.items)
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Trips")
        .dashboardBackground()
        .navigationDestination(for: UUID.self) { detail($0) }
        .navigationDestination(item: $debugOpen) { detail($0) }
        .onAppear {
            #if DEBUG
            // `-openTrip N` pushes the Nth most recent trip, for screenshots.
            let n = UserDefaults.standard.integer(forKey: "openTrip")
            if n > 0, debugOpen == nil, visible.indices.contains(n - 1) {
                debugOpen = visible[n - 1].id
            }
            #endif
        }
    }

    @ViewBuilder
    private func detail(_ id: UUID) -> some View {
        if let trip = trips.trips.first(where: { $0.id == id }) {
            TripDetailView(trip: trip, fileURL: trips.fileURL(for: trip), injectorFlowCcMin: injectorFlowCcMin,
                           routeCandidates: trips.trips.filter { $0.demo == trip.demo }
                               .map { RouteCandidate(trip: $0, url: trips.fileURL(for: $0)) })
                .equatable()
                .landscapeChrome()
        }
    }
}

/// All-time totals above the list.
private struct TripsTotals: View {
    let trips: [TripSummary]

    var body: some View {
        let km = trips.reduce(0) { $0 + $1.distanceKm }
        let hours = trips.reduce(0) { $0 + $1.duration }
        HStack(spacing: 0) {
            Metric(value: Fmt.num(km), label: String(localized: "km logged"), size: 32)
                .frame(maxWidth: .infinity, alignment: .leading)
            Metric(value: "\(trips.count)", label: String(localized: "trips"), size: 32)
                .frame(maxWidth: .infinity, alignment: .leading)
            Metric(value: Fmt.duration(hours), label: String(localized: "behind the wheel"), size: 32)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .glassCard(tint: Color.brand.opacity(0.18))
    }
}

private struct MonthHeader: View {
    let month: Date
    let items: [TripSummary]

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(Fmt.month(month)).font(.headline)
            Spacer()
            Text("\(Fmt.num(items.reduce(0) { $0 + $1.distanceKm })) km · \(items.count)")
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .glassEffect()
        .padding(.top, 4)
    }
}

struct TripRow: View {
    let trip: TripSummary
    let url: URL

    private var kmPerL: Double? { HealthMetric.kmPerL.value(trip) }

    var body: some View {
        HStack(spacing: 14) {
            RouteThumb(trip: trip, url: url)
                .frame(width: 66, height: 66)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(Fmt.day(trip.start))
                        .font(.headline)
                        .lineLimit(1)
                    Text(Fmt.time(trip.start))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    badges
                }
                HStack(spacing: 14) {
                    Metric(value: Fmt.num(trip.distanceKm, 1), label: "km", size: 22)
                    Metric(value: Fmt.duration(trip.duration), label: String(localized: "time"), size: 22)
                    Metric(value: Fmt.num(trip.duration > 60 ? trip.avgSpeedKmh : nil), label: "km/h", size: 22)
                    if let kmPerL {
                        Metric(value: Fmt.num(kmPerL, 1), label: "km/L", size: 22)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .glassCard(padding: 12)
    }

    @ViewBuilder
    private var badges: some View {
        if trip.end == nil {
            Text("RECORDING")
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(.red, in: Capsule())
                .foregroundStyle(.white)
        }
        if trip.demo == true {
            Text("DEMO")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
        }
        if let dtcs = trip.stats?.dtcs, !dtcs.isEmpty {
            Image(systemName: "engine.combustion.fill")
                .font(.caption)
                .foregroundStyle(.yellow)
                .accessibilityLabel("Trouble codes")
        }
    }
}

/// The route drawn as a line in a rounded tile (no map tiles: cheap).
struct RouteThumb: View {
    let trip: TripSummary
    let url: URL
    @State private var route: [[Double]]?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.brand.opacity(0.12))
            if let route, route.count > 1 {
                RouteShape(points: route)
                    .stroke(Color.series1, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    .padding(10)
            } else if route != nil || trip.end == nil {
                Image(systemName: trip.end == nil ? "record.circle" : "car.side")
                    .font(.title3)
                    .foregroundStyle(trip.end == nil ? AnyShapeStyle(.red) : AnyShapeStyle(.tertiary))
            }
        }
        .task(id: trip.id) {
            guard trip.end != nil else { return }   // still recording
            route = await TripThumbnails.shared.route(id: trip.id, url: url, cacheable: true)
        }
    }
}

/// Lat/lon pairs projected (equirectangular, aspect-correct) into the rect.
struct RouteShape: Shape {
    let points: [[Double]]

    func path(in rect: CGRect) -> Path {
        let lats = points.map { $0[0] }, lons = points.map { $0[1] }
        guard let minLat = lats.min(), let maxLat = lats.max(),
              let minLon = lons.min(), let maxLon = lons.max() else { return Path() }
        let k = cos((minLat + maxLat) / 2 * .pi / 180)
        let w = max((maxLon - minLon) * k, 1e-6), h = max(maxLat - minLat, 1e-6)
        let scale = min(rect.width / w, rect.height / h)
        let dx = (rect.width - w * scale) / 2, dy = (rect.height - h * scale) / 2
        var path = Path()
        for (i, p) in points.enumerated() {
            let pt = CGPoint(x: rect.minX + dx + (p[1] - minLon) * k * scale,
                             y: rect.minY + dy + (maxLat - p[0]) * scale)
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        return path
    }
}
