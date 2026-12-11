import Charts
import MapKit
import SwiftUI

/// Shared chart cursor. Observable so only the views that read `x` (cursor
/// overlays, legends, map marker, readout) redraw while scrubbing — the
/// charts' marks themselves don't depend on it.
@Observable
final class ScrubState {
    var x: Double?
}

struct TripDetailView: View, Equatable {
    let trip: TripSummary
    let fileURL: URL
    let injectorFlowCcMin: Double
    /// Other trips, for the same-route comparison.
    var routeCandidates: [RouteCandidate] = []

    @State private var series: TripSeries?
    @State private var scrub = ScrubState()
    @State private var exports: [TripExport.Format: URL] = [:]
    @State private var sameRoute: [TripSummary] = []
    @Environment(\.verticalSizeClass) private var vSizeClass

    /// The parent list re-renders while a trip records; skip unless this trip changed.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        MainActor.assumeIsolated {
            a.trip.id == b.trip.id && a.trip.end == b.trip.end && a.trip.samples == b.trip.samples
        }
    }

    var body: some View {
        Group {
            if vSizeClass == .compact {
                HStack(spacing: 0) {
                    mapView(interactive: true)
                        .clipShape(.rect(cornerRadius: 28))
                        .padding(.leading, 8)
                        .padding(.vertical, 8)
                        .containerRelativeFrame(.horizontal) { w, _ in w * 0.42 }
                        .ignoresSafeArea(edges: [.top, .bottom])
                    scroll { content }
                }
            } else {
                scroll {
                    // Badge at the top: the Maps logo/legal link stay visible at the bottom.
                    ZStack(alignment: .topLeading) {
                        mapView(interactive: false)
                        headline
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .glassEffect(in: .rect(cornerRadius: 22))
                            .padding(12)
                    }
                    .frame(height: 300)
                    .clipShape(.rect(cornerRadius: 28))
                    content
                }
            }
        }
        .background { DashboardBackground() }
        .navigationTitle(Fmt.day(trip.start))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    let url = fileURL, title = Fmt.day(trip.start)
                    Task {
                        let samples = await Task.detached { TripData.samples(at: url) }.value
                        ECUManager.shared.startReplay(samples, title: title)
                    }
                } label: {
                    Image(systemName: "play.circle")
                }
                .accessibilityLabel("Replay on the dashboard")
                .disabled(!ECUManager.shared.canReplay)
            }
            ToolbarItem(placement: .topBarTrailing) {
                ShareLink(item: fileURL) { Image(systemName: "square.and.arrow.up") }
            }
        }
        .task(id: trip.id) {
            let url = fileURL, flow = injectorFlowCcMin
            let loaded = await Task.detached(priority: .userInitiated) {
                TripData.series(at: url, injectorFlowCcMin: flow)
            }.value
            series = loaded
            sameRoute = await SameRouteCard.matches(for: trip, url: url, in: routeCandidates)
            let start = trip.start
            exports = await Task.detached(priority: .utility) {
                var out: [TripExport.Format: URL] = [:]
                for format in TripExport.Format.allCases {
                    out[format] = try? TripExport.export(format, source: url, start: start)
                }
                return out
            }.value
            #if DEBUG
            // `-scrub <minutes>` places the cursor, for screenshots.
            let s = UserDefaults.standard.double(forKey: "scrub")
            if s > 0 { scrub.x = min(s, loaded.durationMin) }
            #endif
        }
    }

    private func scroll<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        let content = c()
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 14) { content }
                    .padding(.horizontal)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
            }
            #if DEBUG
            // `-detailScroll <card title>` scrolls there once loaded, for screenshots.
            .onChange(of: series == nil) {
                if let id = UserDefaults.standard.string(forKey: "detailScroll") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { proxy.scrollTo(id, anchor: .top) }
                }
            }
            #endif
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            ScrubReadout(scrub: scrub, series: series, start: trip.start)
        }
    }

    @ViewBuilder
    private func mapView(interactive: Bool) -> some View {
        if let series, series.track.count > 1 {
            TripMap(series: series, scrub: scrub, interactive: interactive)
        } else {
            Rectangle().fill(Color.brand.opacity(0.1))
                .overlay {
                    if series == nil {
                        ProgressView()
                    } else {
                        Label("No GPS track", systemImage: "location.slash")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
        }
    }

    private var headline: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(Fmt.num(trip.distanceKm, 1))
                    .font(.display(52))
                    .monospacedDigit()
                Text("km").font(.headline).foregroundStyle(.secondary)
            }
            Text(timeSpan)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var timeSpan: String {
        let end = trip.end.map { "–" + Fmt.time($0) } ?? String(localized: " · recording")
        return "\(Fmt.day(trip.start)) · \(Fmt.time(trip.start))\(end)"
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if vSizeClass == .compact {
            headline.frame(maxWidth: .infinity, alignment: .leading)
        }
        summaryCard
        if !sameRoute.isEmpty {
            SameRouteCard(trip: trip, others: sameRoute)
        }
        engineCard
        if let series {
            if series.channels.isEmpty {
                CardPlaceholder(icon: "chart.xyaxis.line", text: String(localized: "No telemetry in this trip."))
                    .glassCard()
            } else {
                TripCharts(series: series, scrub: scrub)
            }
        } else {
            ProgressView(String(localized: "Loading telemetry…"))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
        }
        exportCard
    }

    private var stats: TripStats? { trip.stats }
    private var derived: DerivedStats? { series?.derived }

    private var fuelL: Double? {
        if let f = stats?.fuelEstL, f > 0.05 { return f }
        return derived?.fuelEstL
    }

    private var summaryCard: some View {
        let kmPerL = fuelL.flatMap { $0 > 0.2 && trip.distanceKm >= 1 ? trip.distanceKm / $0 : nil }
        let idle: Double? = {
            if let s = stats, s.idleSec + s.movingSec > 60 { return s.idleSec / (s.idleSec + s.movingSec) }
            return derived?.idleFrac
        }()
        let vtecSec = (stats?.vtecSec ?? 0) > 0 ? stats!.vtecSec : (derived?.vtecSec ?? 0)
        let maxECT = stats?.maxECT ?? derived?.maxECT
        let items: [(String, String)] = [
            (Fmt.duration(trip.duration), String(localized: "duration")),
            (Fmt.num(trip.avgSpeedKmh), String(localized: "avg km/h")),
            (Fmt.num(trip.maxSpeedKmh), String(localized: "max km/h")),
            (Fmt.num(trip.maxRPM), String(localized: "max rpm")),
            (kmPerL.map { Fmt.num($0, 1) } ?? "--", String(localized: "est. km/L")),
            (fuelL.map { Fmt.num($0, 2) } ?? "--", String(localized: "est. litres")),
            (Fmt.pct(idle), String(localized: "idle")),
            (Fmt.duration(vtecSec), String(localized: "in VTEC")),
            (maxECT.map { Fmt.num($0) + "°" } ?? "--", String(localized: "max ECT")),
        ]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3),
                         alignment: .leading, spacing: 14) {
            ForEach(items, id: \.1) { Metric(value: $0.0, label: $0.1, size: 26) }
        }
        .glassCard()
    }

    // Engine health readings of this trip (TripStats, else derived from samples).
    @ViewBuilder
    private var engineCard: some View {
        let rows = engineRows
        if !rows.isEmpty || !(stats?.dtcs.isEmpty ?? true) {
            VStack(alignment: .leading, spacing: 9) {
                CardHeader(title: String(localized: "Engine this trip"), icon: "engine.combustion")
                    .padding(.bottom, 2)
                ForEach(rows, id: \.label) { r in
                    InfoRow(label: r.label, value: r.value, status: r.status)
                }
                if let dtcs = stats?.dtcs, !dtcs.isEmpty {
                    Divider().padding(.vertical, 2)
                    ForEach(dtcs, id: \.self) { code in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text("\(code)")
                                .font(.display(22))
                                .foregroundStyle(.yellow)
                                .frame(minWidth: 30)
                            Text(dtcNames[code] ?? String(localized: "Unknown code"))
                                .font(.subheadline)
                        }
                    }
                }
                if let id = stats?.ecuID {
                    Text("ECU \(id)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.tertiary)
                        .padding(.top, 2)
                }
            }
            .glassCard()
        }
    }

    private struct Row { let label: String; let value: String; let status: HealthStatus? }

    private var engineRows: [Row] {
        var rows: [Row] = []
        func metric(_ m: HealthMetric, _ label: String) {
            guard let v = m.value(trip) else { return }
            let low = m.low(trip)
            let text = low.map { "\(m.format($0))–\(m.format(v))" } ?? m.format(v)
            rows.append(Row(label: label, value: "\(text) \(m.unit)", status: m.status(v, low: low)))
        }
        metric(.preCrankBat, String(localized: "Battery before cranking"))
        if trip.stats?.maxBat != nil {
            metric(.charging, String(localized: "Battery with engine running"))
        } else if let lo = derived?.minBat, let hi = derived?.maxBat {
            rows.append(Row(label: String(localized: "Battery with engine running"),
                            value: "\(Fmt.num(lo, 1))–\(Fmt.num(hi, 1)) V",
                            status: HealthMetric.charging.status(hi, low: lo)))
        }
        if let st = stats, let w = st.warmupSec, let e = st.startECT {
            rows.append(Row(label: String(localized: "Warm-up from \(Fmt.num(e))°"),
                            value: Fmt.duration(w), status: HealthMetric.warmup.status(w / 60)))
        }
        metric(.ltft, String(localized: "LTFT (engine warm)"))
        metric(.stft, String(localized: "STFT (engine warm)"))
        metric(.o2, String(localized: "O2 sensor"))
        metric(.idleMap, String(localized: "Idle MAP (warm)"))
        if let k = stats?.maxKnock ?? derived?.maxKnock {
            rows.append(Row(label: String(localized: "Peak knock"), value: "\(Fmt.num(k, 2)) V", status: nil))
        }
        if let st = stats, st.idleSec + st.movingSec > 60 {
            rows.append(Row(label: String(localized: "Closed loop"),
                            value: Fmt.pct(st.closedLoopSec / (st.idleSec + st.movingSec)), status: nil))
        } else if let cl = derived?.closedLoopFrac {
            rows.append(Row(label: String(localized: "Closed loop"), value: Fmt.pct(cl), status: nil))
        }
        if let m = stats?.misfireSec, m > 0 {
            rows.append(Row(label: String(localized: "Misfire"), value: Fmt.duration(m), status: .bad))
        }
        let staleSec = max(stats?.staleSec ?? 0, derived?.staleSec ?? 0)
        if staleSec >= 1 {
            rows.append(Row(label: String(localized: "Frozen data (ECU)"), value: Fmt.duration(staleSec), status: .neutral))
        }
        return rows
    }

    private var exportCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            CardHeader(title: String(localized: "Export"), icon: "square.and.arrow.up")
            Text("\(trip.samples) samples at \(Fmt.num(trip.sampleHz ?? 1)) Hz")
                .font(.caption)
                .foregroundStyle(.secondary)
            exportRow(.csv, title: "CSV", detail: "All channels, for spreadsheets")
            exportRow(.gpx, title: "GPX", detail: "GPS route, for maps and Strava")
            exportRow(.jsonl, title: "JSON Lines", detail: "Raw log, incl. ECU RAM")
        }
        .glassCard()
    }

    @ViewBuilder
    private func exportRow(_ format: TripExport.Format, title: String, detail: LocalizedStringKey) -> some View {
        if let url = exports[format] {
            ShareLink(item: url) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.subheadline.weight(.semibold))
                        Text(detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "square.and.arrow.up").foregroundStyle(Color.brand)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        } else {
            HStack {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                ProgressView()
            }
        }
    }
}

// MARK: - Map

private struct TripMap: View {
    let series: TripSeries
    let scrub: ScrubState
    let interactive: Bool

    var body: some View {
        let coords = series.track.map(\.coordinate)
        Map(initialPosition: .rect(boundingRect(coords)),
            interactionModes: interactive ? [.pan, .zoom] : []) {
            MapPolyline(coordinates: coords)
                .stroke(.white.opacity(0.85), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
            MapPolyline(coordinates: coords)
                .stroke(Color.series1, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            Annotation("", coordinate: coords.first!) {
                Circle().fill(.green).stroke(.white, lineWidth: 2).frame(width: 13, height: 13)
            }
            Annotation("", coordinate: coords.last!) {
                Image(systemName: "flag.checkered")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 22, height: 22)
                    .background(Color.black, in: Circle())
                    .overlay(Circle().stroke(.white, lineWidth: 2))
            }
            if let x = scrub.x, let p = series.position(at: x) {
                Annotation("", coordinate: p.coordinate) {
                    ZStack {
                        Circle().fill(Color.series1.opacity(0.25)).frame(width: 34, height: 34)
                        Circle().fill(Color.series1).stroke(.white, lineWidth: 3).frame(width: 16, height: 16)
                    }
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
    }

    private func boundingRect(_ coords: [CLLocationCoordinate2D]) -> MKMapRect {
        let points = coords.map(MKMapPoint.init)
        let xs = points.map(\.x), ys = points.map(\.y)
        let rect = MKMapRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        // Room around the route, extra at the top for the distance badge (portrait).
        let padX = rect.width * 0.15 + 300, pad = rect.height * 0.15 + 300
        let padTop = interactive ? pad : rect.height * 0.75 + 900   // room for the badge
        return MKMapRect(x: rect.minX - padX, y: rect.minY - padTop,
                         width: rect.width + padX * 2, height: rect.height + padTop + pad)
    }
}

// MARK: - Readout

/// Pinned above the charts while the cursor is set: clock time + key values.
private struct ScrubReadout: View {
    let scrub: ScrubState
    let series: TripSeries?
    let start: Date

    var body: some View {
        if let x = scrub.x, let s = series {
            HStack(spacing: 12) {
                Text(Fmt.time(start.addingTimeInterval(x * 60)))
                    .font(.display(22))
                    .monospacedDigit()
                if s.stale.contains(where: { $0.contains(x) }) {
                    Label("ECU not responding", systemImage: "pause.circle")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    item(s.value(.spd, at: x), 0, "km/h")
                    item(s.value(.rpm, at: x), 0, "rpm")
                    item(s.value(.ect, at: x), 0, "°C")
                }
                Spacer(minLength: 0)
                Button {
                    scrub.x = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .padding(8)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close cursor")
            }
            .padding(.leading, 16)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .glassEffect(in: Capsule())
            .padding(.horizontal)
            .padding(.bottom, 6)
        }
    }

    private func item(_ v: Double?, _ digits: Int, _ unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(Fmt.num(v, digits)).font(.subheadline.weight(.semibold)).monospacedDigit()
            Text(unit).font(.caption2).foregroundStyle(.secondary)
        }
    }
}
