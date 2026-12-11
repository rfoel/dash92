import SwiftUI

// Shared look for the secondary screens (trips, health, fuel, settings):
// condensed display numbers, glass cards over the DashboardBackground,
// pt-BR number formatting, a validated chart palette and status colours.

extension Font {
    /// Big display numbers — condensed bold, reads like a cluster readout.
    static func display(_ size: CGFloat) -> Font {
        .system(size: size, weight: .bold).width(.condensed)
    }
}

extension Color {
    private static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }

    private static func hex(_ v: UInt32) -> UIColor {
        UIColor(red: CGFloat((v >> 16) & 0xFF) / 255,
                green: CGFloat((v >> 8) & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }

    /// Chart series colours in fixed order (validated for CVD separation and
    /// contrast against light and dark surfaces). Never cycle past three.
    static let series1 = dynamic(light: hex(0xC8344A), dark: hex(0xE0485E))   // wine red
    static let series2 = dynamic(light: hex(0x2F7BC4), dark: hex(0x4C95DD))   // blue
    static let series3 = dynamic(light: hex(0xB97F10), dark: hex(0xBC8616))   // amber
}

// MARK: - Status

/// Health of a reading against its reference band. Always shown with an icon
/// and a word, never colour alone.
enum HealthStatus: Int, Comparable {
    case neutral, ok, warn, bad

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    var color: Color {
        switch self {
        case .neutral: .secondary
        case .ok: .green
        case .warn: .orange
        case .bad: .red
        }
    }

    var icon: String {
        switch self {
        case .neutral: "circle.dashed"
        case .ok: "checkmark.circle.fill"
        case .warn: "exclamationmark.triangle.fill"
        case .bad: "xmark.octagon.fill"
        }
    }

    var label: String {
        switch self {
        case .neutral: "Info"
        case .ok: "Normal"
        case .warn: String(localized: "Attention")
        case .bad: String(localized: "Check")
        }
    }
}

struct StatusPill: View {
    let status: HealthStatus
    var text: String?

    var body: some View {
        Label(text ?? status.label, systemImage: status.icon)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(status == .neutral ? AnyShapeStyle(.secondary) : AnyShapeStyle(status.color))
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(status.color.opacity(0.14), in: Capsule())
    }
}

// MARK: - Cards

/// A content card on Liquid Glass.
struct GlassCard: ViewModifier {
    var radius: CGFloat = 24
    var padding: CGFloat = 16
    var tint: Color?

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(tint.map { .regular.tint($0) } ?? .regular, in: .rect(cornerRadius: radius))
    }
}

extension View {
    func glassCard(radius: CGFloat = 24, padding: CGFloat = 16, tint: Color? = nil) -> some View {
        modifier(GlassCard(radius: radius, padding: padding, tint: tint))
    }

    /// A List row that shows only its own content (a glass card), no cell chrome.
    func cardRow(top: CGFloat = 6, bottom: CGFloat = 6) -> some View {
        listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: top, leading: 16, bottom: bottom, trailing: 16))
    }
}

/// Card heading: SF Symbol + title, optional trailing accessory.
struct CardHeader<Trailing: View>: View {
    let title: String
    let icon: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(Color.series1)
                .frame(width: 20)
            Text(title).font(.headline)
            Spacer(minLength: 4)
            trailing
        }
    }
}

extension CardHeader where Trailing == EmptyView {
    init(title: String, icon: String) {
        self.init(title: title, icon: icon) { EmptyView() }
    }
}

/// A labelled number: "12,4" over "km/L".
struct Metric: View {
    let value: String
    let label: String
    var size: CGFloat = 28
    var color: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value)
                .font(.display(size))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

/// A key/value line inside a card.
struct InfoRow: View {
    let label: String
    let value: String
    var status: HealthStatus?

    var body: some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .monospacedDigit()
                .fontWeight(.semibold)
            if let status, status != .neutral {
                Image(systemName: status.icon)
                    .foregroundStyle(status.color)
                    .font(.caption)
                    .accessibilityLabel(status.label)
            }
        }
        .font(.subheadline)
    }
}

// MARK: - Formatting (pt-BR)

enum Fmt {
    static let locale = Locale.autoupdatingCurrent

    static func num(_ v: Double?, _ digits: Int = 0, signed: Bool = false) -> String {
        guard let v, v.isFinite else { return "--" }
        let s = v.formatted(.number.precision(.fractionLength(digits)).locale(locale).grouping(.automatic))
        return signed && v > 0 ? "+" + s : s
    }

    static func pct(_ fraction: Double?) -> String {
        guard let fraction else { return "--" }
        return num(fraction * 100) + "%"
    }

    /// "1 h 05" / "23 min" / "45 s".
    static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s < 60 { return "\(s) s" }
        let m = s / 60
        if m < 60 { return "\(m) min" }
        return String(format: "%d h %02d", m / 60, m % 60)
    }

    /// "sáb., 26 de set." style day.
    static func day(_ d: Date) -> String {
        d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(locale))
    }

    private static let shortDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = locale
        f.setLocalizedDateFormatFromTemplate("dMMMyy")
        return f
    }()

    /// "21 de ago. de 26" → compact "21 ago. 26".
    static func shortDate(_ d: Date) -> String {
        shortDateFormatter.string(from: d).replacingOccurrences(of: " de ", with: " ")
    }

    static func time(_ d: Date) -> String {
        d.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(locale))
    }

    static func month(_ d: Date) -> String {
        let s = d.formatted(.dateTime.month(.wide).year().locale(locale))
        return s.prefix(1).uppercased() + s.dropFirst()
    }
}

/// Empty state for a card with nothing to show yet.
struct CardPlaceholder: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(.tertiary)
            Text(text).font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
