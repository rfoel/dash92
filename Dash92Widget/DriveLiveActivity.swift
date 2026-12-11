import ActivityKit
import SwiftUI
import WidgetKit

/// Lock Screen banner + Dynamic Island for a recording trip.
struct DriveLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DriveAttributes.self) { context in
            LockScreenView(attributes: context.attributes, state: context.state)
                .activityBackgroundTint(Color(hex: 0x1A1B1F))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    SpeedReadout(state: s, size: 40)
                        .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 4) {
                        ValueLabel(icon: "thermometer.medium", text: s.ectC.map { "\($0) °C" } ?? "--",
                                   hot: (s.ectC ?? 0) > 105)
                        ValueLabel(icon: "fuelpump.fill", text: s.fuelL.map { "\(num($0, 1)) L" } ?? "--",
                                   hot: (s.fuelL ?? 99) < 5)
                    }
                    .padding(.trailing, 6)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        if let alert = s.alert { AlertLine(text: alert, critical: s.alertCritical) }
                        TripLine(attributes: context.attributes, state: s)
                    }
                    .padding(.horizontal, 6)
                }
            } compactLeading: {
                Text("\(s.speedKmh)")
                    .font(.system(.body, design: .rounded).weight(.bold))
                    .monospacedDigit()
            } compactTrailing: {
                if s.alert != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(s.alertCritical ? .red : .orange)
                } else {
                    Text(s.ectC.map { "\($0)°" } ?? "--")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            } minimal: {
                Text("\(s.speedKmh)")
                    .font(.caption.weight(.bold))
                    .monospacedDigit()
            }
            .keylineTint(.white)
        }
    }
}

private func num(_ v: Double, _ digits: Int = 0) -> String {
    v.formatted(.number.precision(.fractionLength(digits)))
}

private struct LockScreenView: View {
    let attributes: DriveAttributes
    let state: DriveAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                SpeedReadout(state: state, size: 44)
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 5) {
                    ValueLabel(icon: "gauge.with.needle", text: "\(num(Double(state.rpm))) rpm", hot: false)
                    ValueLabel(icon: "thermometer.medium", text: state.ectC.map { "\($0) °C" } ?? "--",
                               hot: (state.ectC ?? 0) > 105)
                    if state.dtcCount > 0 {
                        ValueLabel(icon: "engine.combustion.fill", text: String(localized: "\(state.dtcCount) code(s)"),
                                   hot: false, tint: .yellow)
                    }
                }
            }
            if let fuel = state.fuelL {
                FuelLine(fuelL: fuel, tankL: state.tankL)
            }
            if let alert = state.alert { AlertLine(text: alert, critical: state.alertCritical) }
            TripLine(attributes: attributes, state: state)
        }
        .foregroundStyle(.white)
        .padding(16)
    }
}

private struct SpeedReadout: View {
    let state: DriveAttributes.ContentState
    let size: CGFloat

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text("\(state.speedKmh)")
                .font(.system(size: size, weight: .heavy).width(.condensed))
                .monospacedDigit()
                .contentTransition(.numericText())
            Text("km/h")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }
}

private struct ValueLabel: View {
    let icon: String
    let text: String
    let hot: Bool
    var tint: Color?

    var body: some View {
        Label {
            Text(text).monospacedDigit()
        } icon: {
            Image(systemName: icon)
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(hot ? Color.red : tint ?? Color.white)
    }
}

private struct FuelLine: View {
    let fuelL: Double
    let tankL: Double

    var body: some View {
        let fraction = min(max(fuelL / max(tankL, 1), 0), 1)
        HStack(spacing: 8) {
            Image(systemName: "fuelpump.fill").font(.caption)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.18))
                    Capsule()
                        .fill(fraction < 0.12 ? Color.red : Color.white)
                        .frame(width: max(geo.size.width * fraction, 6))
                }
            }
            .frame(height: 6)
            Text("\(num(fuelL, 1)) L")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
        }
    }
}

private struct AlertLine: View {
    let text: String
    let critical: Bool

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(critical ? .red : .orange)
            .lineLimit(1)
    }
}

private struct TripLine: View {
    let attributes: DriveAttributes
    let state: DriveAttributes.ContentState

    var body: some View {
        HStack {
            Label("\(num(state.distanceKm, 1)) km", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
            Spacer()
            Label {
                Text(timerInterval: attributes.tripStart...Date.distantFuture, countsDown: false)
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 70, alignment: .trailing)
            } icon: {
                Image(systemName: "clock")
            }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
    }
}
