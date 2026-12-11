import SwiftUI
import WidgetKit

// Home/lock screen widget: last known car state written by the app
// (`CarSnapshot` in the App Group). Not live — WidgetKit budgets reloads, so
// the app refreshes it on engine on/off, new codes, every ~5 min while driving
// and whenever the app goes to/from the foreground.

@main
struct EGWidgetBundle: WidgetBundle {
    var body: some Widget {
        CarWidget()
        DriveLiveActivity()
    }
}

struct CarWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: CarSnapshot.widgetKind, provider: Provider()) { entry in
            CarWidgetView(entry: entry)
        }
        .configurationDisplayName("Dash92")
        .description("Fuel, range, odometer and check engine.")
        .supportedFamilies([.systemSmall, .systemMedium,
                            .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

// MARK: - Timeline

struct Entry: TimelineEntry {
    let date: Date
    let snap: CarSnapshot?
}

struct Provider: TimelineProvider {
    /// An "engine on" snapshot this old means the app stopped updating
    /// mid-drive (killed, phone died): show it as off from then on.
    private let staleAfter: TimeInterval = 15 * 60

    func placeholder(in context: Context) -> Entry {
        Entry(date: .now, snap: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        let snap = CarSnapshot.load()
        completion(Entry(date: .now, snap: context.isPreview ? (snap ?? .placeholder) : snap))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        let snap = CarSnapshot.load()
        var entries = [Entry(date: .now, snap: snap)]
        if let snap, snap.engineOn {
            var off = snap
            off.engineOn = false
            off.lastSeen = snap.updated
            off.ectC = nil
            off.batteryV = nil
            let staleAt = snap.updated.addingTimeInterval(staleAfter)
            if staleAt <= .now {
                entries = [Entry(date: .now, snap: off)]
            } else {
                entries.append(Entry(date: staleAt, snap: off))
            }
        }
        // Only the app knows when data changes; it calls reloadTimelines.
        completion(Timeline(entries: entries, policy: .never))
    }
}

// MARK: - Formatting

private enum Fmt {
    static let ptBR = Locale.autoupdatingCurrent

    static func num(_ v: Double, _ digits: Int = 0) -> String {
        v.formatted(.number.precision(.fractionLength(digits)).locale(ptBR))
    }

    static func duration(_ sec: Double) -> String {
        Duration.seconds(sec).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }
}

private func fuelTint(_ fraction: Double?) -> Color {
    guard let fraction else { return .white }
    return fraction < 0.12 ? .red : fraction < 0.25 ? .orange : .white
}

// MARK: - Views

struct CarWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: Entry

    var body: some View {
        Group {
            if let snap = entry.snap {
                switch family {
                case .accessoryCircular: CircularView(snap: snap)
                case .accessoryRectangular: RectangularView(snap: snap)
                case .accessoryInline: InlineView(snap: snap)
                case .systemMedium: MediumView(snap: snap)
                default: SmallView(snap: snap)
                }
            } else {
                EmptyStateView(family: family)
            }
        }
        .containerBackground(for: .widget) {
            Color(hex: 0x1A1B1F)
        }
    }
}

private struct EmptyStateView: View {
    let family: WidgetFamily

    var body: some View {
        switch family {
        case .accessoryInline:
            Label("Open Dash92", systemImage: "car.side")
        case .accessoryCircular:
            Image(systemName: "car.side").font(.title2)
        default:
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: "car.side").font(.title2)
                Text("Open the app to load the car's data.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// String(localized: "Running") with a green dot, or how long ago the engine was last on.
private struct StatusBadge: View {
    let snap: CarSnapshot

    var body: some View {
        if snap.engineOn {
            HStack(spacing: 4) {
                Circle().fill(.green).frame(width: 6, height: 6)
                Text("Running")
            }
            .font(.caption2.weight(.semibold))
        } else if let seen = snap.lastSeen {
            Text(seen, style: .relative)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

/// Fuel block shared by the small and medium widgets.
private struct FuelBlock: View {
    let snap: CarSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Dash92")
                    .font(.system(size: 15, weight: .heavy).width(.condensed))
                if snap.checkEngine {
                    Image(systemName: "engine.combustion.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .widgetAccentable()
                }
                Spacer(minLength: 4)
                StatusBadge(snap: snap)
            }
            Spacer(minLength: 0)
            Label("Fuel", systemImage: "fuelpump.fill")
                .font(.caption2)
                .foregroundStyle(.secondary)
            if let fuelL = snap.fuelL {
                Text("\(Fmt.num(fuelL, 1)) L")
                    .font(.system(size: 30, weight: .bold).width(.condensed))
                    .foregroundStyle(fuelTint(snap.fuelFraction))
                    .widgetAccentable()
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
            } else {
                Text("—").font(.system(size: 30, weight: .bold).width(.condensed))
            }
            if let fraction = snap.fuelFraction {
                Gauge(value: fraction) { EmptyView() }
                    .gaugeStyle(.accessoryLinearCapacity)
                    .tint(fuelTint(fraction))
            }
            Text(snap.rangeKm.map { String(localized: "≈ \(Fmt.num($0)) km of range") } ?? String(localized: "Range: no data"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }
}

private struct SmallView: View {
    let snap: CarSnapshot
    var body: some View { FuelBlock(snap: snap) }
}

private struct InfoRow: View {
    let icon: String
    let title: String
    let value: String
    var tint: Color = .primary

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(tint == .primary ? .secondary : tint)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.caption2).foregroundStyle(.secondary)
                Text(value)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
        }
    }
}

private struct MediumView: View {
    let snap: CarSnapshot

    var body: some View {
        HStack(spacing: 14) {
            FuelBlock(snap: snap)
                .frame(maxWidth: .infinity)
            VStack(alignment: .leading, spacing: 8) {
                if snap.engineOn {
                    if let ect = snap.ectC {
                        InfoRow(icon: "thermometer.medium", title: String(localized: "Engine"),
                                value: "\(Fmt.num(ect)) °C", tint: ect > 105 ? .red : .primary)
                    }
                    if let bat = snap.batteryV {
                        InfoRow(icon: "minus.plus.batteryblock", title: String(localized: "Battery"),
                                value: "\(Fmt.num(bat, 1)) V",
                                tint: bat < 11.5 || bat > 15.5 ? .orange : .primary)
                    }
                } else if let trip = snap.lastTrip {
                    InfoRow(icon: "point.topleft.down.to.point.bottomright.curvepath",
                            title: String(localized: "Last trip"),
                            value: tripText(trip))
                }
                if let odo = snap.odometerKm {
                    InfoRow(icon: "gauge.with.dots.needle.67percent", title: String(localized: "Odometer"),
                            value: "\(Fmt.num(odo)) km")
                }
                if snap.checkEngine {
                    InfoRow(icon: "engine.combustion.fill", title: "Check engine",
                            value: snap.dtcs.isEmpty ? String(localized: "Lamp on")
                                : snap.dtcs.count > 1
                                    ? String(localized: "Codes \(snap.dtcs.map(String.init).joined(separator: ", "))")
                                    : String(localized: "Code \(snap.dtcs[0])"),
                            tint: .orange)
                } else {
                    InfoRow(icon: "checkmark.circle.fill", title: "Check engine",
                            value: String(localized: "No codes"), tint: .green)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func tripText(_ t: CarSnapshot.Trip) -> String {
        var parts = ["\(Fmt.num(t.distanceKm, 1)) km", Fmt.duration(t.durationSec)]
        if let kmPerL = t.kmPerL { parts.append("\(Fmt.num(kmPerL, 1)) km/L") }
        return parts.joined(separator: " · ")
    }
}

// MARK: Lock screen

private struct CircularView: View {
    let snap: CarSnapshot

    var body: some View {
        if let fraction = snap.fuelFraction, let fuelL = snap.fuelL {
            Gauge(value: fraction) {
                Image(systemName: snap.checkEngine ? "engine.combustion.fill" : "fuelpump.fill")
            } currentValueLabel: {
                Text(Fmt.num(fuelL))
            }
            .gaugeStyle(.accessoryCircular)
            .widgetAccentable()
        } else {
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "fuelpump.fill")
            }
        }
    }
}

private struct RectangularView: View {
    let snap: CarSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: "fuelpump.fill")
                Text(snap.fuelL.map { "\(Fmt.num($0, 1)) L" } ?? "—")
                    .fontWeight(.bold)
                if snap.checkEngine {
                    Spacer(minLength: 2)
                    Image(systemName: "engine.combustion.fill")
                }
            }
            .font(.headline)
            .widgetAccentable()
            if let range = snap.rangeKm {
                Text("≈ \(Fmt.num(range)) km of range").font(.caption)
            }
            if let fraction = snap.fuelFraction {
                Gauge(value: fraction) { EmptyView() }
                    .gaugeStyle(.accessoryLinearCapacity)
            }
        }
    }
}

private struct InlineView: View {
    let snap: CarSnapshot

    var body: some View {
        let fuel = snap.fuelL.map { "\(Fmt.num($0)) L" } ?? "—"
        let range = snap.rangeKm.map { " · ≈\(Fmt.num($0)) km" } ?? ""
        Label(fuel + range, systemImage: snap.checkEngine ? "engine.combustion.fill" : "fuelpump.fill")
    }
}

// MARK: - Previews

#Preview(as: .systemSmall) {
    CarWidget()
} timeline: {
    Entry(date: .now, snap: .placeholder)
}

#Preview(as: .systemMedium) {
    CarWidget()
} timeline: {
    Entry(date: .now, snap: .placeholder)
    Entry(date: .now, snap: {
        var s = CarSnapshot.placeholder
        s.engineOn = true; s.ectC = 88; s.batteryV = 14.1; s.dtcs = [14]
        return s
    }())
}
