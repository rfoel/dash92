import Charts
import SwiftUI

struct FuelView: View {
    @ObservedObject var fuel: FuelTracker
    @Environment(\.dismiss) private var dismiss
    @State private var confirmFill = false
    @State private var confirmUndo = false
    @State private var odoField = ""
    @State private var fillLiters = ""
    @State private var fillOdo = ""
    @State private var fillFull = true
    @State private var showSetup = false

    /// One point per full-to-full group (partial top-ups folded in).
    private struct GroupPoint: Identifiable {
        let id: UUID
        let date: Date
        let kmPerL: Double
        let sessions: Int
    }

    private var groups: [GroupPoint] {
        fuel.history.reversed().filter(\.closedFull).compactMap { s in
            fuel.groupKmPerL(for: s).map {
                GroupPoint(id: s.id, date: s.endDate ?? s.startDate, kmPerL: $0.kmPerL, sessions: $0.sessions)
            }
        }
    }

    /// Same idea as FuelTracker's best estimate: this tank once it has some
    /// km, else the average of closed groups.
    private var bestKmPerL: Double? {
        if let cur = fuel.current, let avg = cur.avgKmPerL, cur.distanceKm > 20 { return avg }
        let g = groups.map(\.kmPerL)
        return g.isEmpty ? nil : g.reduce(0, +) / Double(g.count)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
            List {
                currentTank.cardRow(top: 8)
                if groups.count > 1 {
                    consumptionChart.cardRow()
                }

                Section {
                    if let odo = fuel.odometerKm {
                        HStack {
                            RollingOdometer(km: odo)
                            Text("km").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            Spacer()
                        }
                        .padding(.vertical, 4)
                    }
                    HStack {
                        Text("Correct")
                        Spacer()
                        TextField("km", text: $odoField)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 110)
                            .onSubmit { applyOdometer() }
                        Text("km").foregroundStyle(.secondary)
                    }
                    if odoChanged {
                        Button("Update odometer") { applyOdometer() }
                    }
                } header: {
                    Text("Odometer")
                } footer: {
                    Text("Drove without the app? Correct the km here — the fuel used over that distance is taken from the tank using your average economy.")
                }

                Section {
                    if fuel.history.isEmpty {
                        CardPlaceholder(icon: "clock.arrow.circlepath", text: String(localized: "Closed tanks show up here."))
                            .glassCard()
                            .cardRow()
                    }
                    ForEach(fuel.history) { session in
                        HistoryRow(session: session, group: fuel.groupKmPerL(for: session))
                            .cardRow(top: 4, bottom: 4)
                    }
                    .onDelete { offsets in
                        let history = fuel.history
                        for offset in offsets {
                            fuel.deleteSession(history[offset])
                        }
                    }
                } header: {
                    Text("History").id("history")
                }

                Section {
                    HStack {
                        Text("Tank")
                        Spacer()
                        TextField("L", value: $fuel.tankSizeL, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 70)
                        Text("L").foregroundStyle(.secondary)
                    }
                    HStack {
                        Text("Injector flow")
                        Spacer()
                        TextField("cc/min", value: $fuel.injectorFlowCcMin, format: .number)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 70)
                        Text("cc/min").foregroundStyle(.secondary)
                    }
                    Toggle("Calibrate flow automatically", isOn: $fuel.autoCalibrate)
                    if let cal = fuel.lastCalibration {
                        Label("Last calibration — \(cal)", systemImage: "scope")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Settings").id("settings")
                } footer: {
                    Text("Injector flow turns injection time into litres. With calibration on, each full tank adjusts it to the real fuel used.")
                }
            }
            .navigationTitle("Fuel")
            .navigationBarTitleDisplayMode(.inline)
            .dashboardBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
            .sheet(isPresented: $confirmFill) { fillSheet }
            .sheet(isPresented: $showSetup) {
                FuelSetupView(fuel: fuel).presentationDetents([.medium, .large])
            }
            .confirmationDialog("Delete this fill-up? The previous tank resumes counting from where it stopped.",
                                isPresented: $confirmUndo, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { fuel.deleteCurrentSession() }
            }
            .onAppear {
                odoField = fuel.odometerKm.map { String(Int($0)) } ?? ""
                #if DEBUG
                // `-listScroll history|settings`, for screenshots.
                if let id = UserDefaults.standard.string(forKey: "listScroll") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { proxy.scrollTo(id, anchor: .top) }
                }
                #endif
            }
            }
        }
    }

    // MARK: Current tank

    private var currentTank: some View {
        VStack(alignment: .leading, spacing: 14) {
            CardHeader(title: String(localized: "Current tank"), icon: "fuelpump.fill") {
                if let s = fuel.current {
                    Text("since \(Fmt.shortDate(s.startDate))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let session = fuel.current {
                let tank = max(session.tankSizeL, 1)
                let remaining = fuel.remainingL ?? 0
                let low = remaining < 5

                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(Fmt.num(remaining, 1))
                        .font(.display(60))
                        .monospacedDigit()
                        .foregroundStyle(low ? .red : .primary)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("litres").font(.headline)
                        Text("of \(Fmt.num(tank)) L").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if let kmPerL = bestKmPerL {
                        VStack(alignment: .trailing, spacing: 0) {
                            Text("≈ \(Fmt.num(remaining * kmPerL))")
                                .font(.display(30))
                                .monospacedDigit()
                            Text("km of range").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }

                FuelBar(fraction: remaining / tank, low: low)

                HStack(spacing: 0) {
                    Metric(value: Fmt.num(session.fuelUsedL, 1), label: String(localized: "litres used"), size: 24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Metric(value: Fmt.num(session.distanceKm), label: String(localized: "km driven"), size: 24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Metric(value: session.avgKmPerL.map { Fmt.num($0, 1) } ?? "--", label: "km/L", size: 24)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text("No tank open. Set the current level from the fuel gauge, or tap “Filled up” after refuelling.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button {
                    showSetup = true
                } label: {
                    Label("Set current level", systemImage: "gauge.with.dots.needle.33percent")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
            }

            HStack(spacing: 10) {
                Button {
                    fillLiters = ""
                    fillOdo = fuel.odometerKm.map { String(Int($0)) } ?? ""
                    fillFull = true
                    confirmFill = true
                } label: {
                    Label("Filled up", systemImage: "fuelpump.fill")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.brandLabel)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .tint(Color.brand)
                .controlSize(.large)

                if fuel.current != nil {
                    Menu {
                        Button("Delete this fill-up", systemImage: "arrow.uturn.backward", role: .destructive) {
                            confirmUndo = true
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.body.weight(.semibold))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .accessibilityLabel("More options")
                }
            }
        }
        .glassCard()
    }

    // MARK: Chart

    private var consumptionChart: some View {
        let pts = groups
        let mean = pts.map(\.kmPerL).reduce(0, +) / Double(max(pts.count, 1))
        let lo = (pts.map(\.kmPerL).min() ?? 0), hi = (pts.map(\.kmPerL).max() ?? 1)
        return VStack(alignment: .leading, spacing: 10) {
            CardHeader(title: String(localized: "Economy per tank"), icon: "chart.xyaxis.line") {
                Text("average \(Fmt.num(mean, 1)) km/L")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            Chart {
                RuleMark(y: .value(String(localized: "Average"), mean))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(.secondary.opacity(0.7))
                ForEach(pts) { p in
                    LineMark(x: .value(String(localized: "Date"), p.date), y: .value("km/L", p.kmPerL))
                        .foregroundStyle(Color.series1.opacity(0.45))
                        .lineStyle(StrokeStyle(lineWidth: 1.5))
                    PointMark(x: .value(String(localized: "Date"), p.date), y: .value("km/L", p.kmPerL))
                        .foregroundStyle(Color.series1)
                        .symbol(p.sessions > 1 ? .diamond : .circle)
                        .symbolSize(p.id == pts.last?.id ? 80 : 30)
                }
            }
            .chartYScale(domain: max(0, lo - 1)...(hi + 1))
            .chartXScale(range: .plotDimension(startPadding: 6, endPadding: 18))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                    AxisValueLabel(format: .dateTime.month(.abbreviated).year(.twoDigits).locale(Fmt.locale))
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { v in
                    AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                    AxisValueLabel { if let d = v.as(Double.self) { Text(Fmt.num(d)) } }
                }
            }
            .frame(height: 150)
            if pts.contains(where: { $0.sessions > 1 }) {
                Label("Diamond = stretch with a partial fill-up, measured between two full tanks.",
                      systemImage: "diamond")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .glassCard()
    }

    // MARK: Fill-up sheet

    private var fillSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Litres added", text: $fillLiters)
                        .keyboardType(.decimalPad)
                    TextField("Current odometer (km)", text: $fillOdo)
                        .keyboardType(.numberPad)
                } footer: {
                    Text("Enter how much you added and the dash km so economy is exact.")
                }
                Section {
                    Toggle("Filled to the top", isOn: $fillFull)
                } footer: {
                    Text("On: filled to the brim. Off: partial fill-up (by amount) — economy is calculated between two full tanks.")
                }
            }
            .navigationTitle("Filled up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { confirmFill = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let liters = Double(fillLiters.replacingOccurrences(of: ",", with: "."))
                        let odo = Double(fillOdo.replacingOccurrences(of: ".", with: ""))
                        fuel.fillTank(litersAdded: liters, odometerKm: odo, full: fillFull)
                        odoField = fuel.odometerKm.map { String(Int($0)) } ?? ""
                        confirmFill = false
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var odoChanged: Bool {
        guard let typed = Double(odoField) else { return false }
        return Int(typed) != fuel.odometerKm.map { Int($0) }
    }

    private func applyOdometer() {
        if let km = Double(odoField) {
            fuel.setOdometer(km)
            odoField = String(Int(km))
        }
    }
}

/// Horizontal fuel gauge with E / ½ / F marks.
private struct FuelBar: View {
    let fraction: Double
    let low: Bool

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule()
                        .fill(low ? AnyShapeStyle(Color.red)
                                  : AnyShapeStyle(Color.series1))
                        .frame(width: max(geo.size.width * min(max(fraction, 0), 1), 10))
                    // Quarter ticks.
                    ForEach(1..<4) { q in
                        Rectangle()
                            .fill(Color(.systemBackground).opacity(0.6))
                            .frame(width: 2, height: 10)
                            .offset(x: geo.size.width * Double(q) / 4 - 1)
                    }
                }
            }
            .frame(height: 10)
            HStack {
                Text("E"); Spacer(); Text("½"); Spacer(); Text("F")
            }
            .font(.caption2.weight(.bold))
            .foregroundStyle(.tertiary)
        }
        .accessibilityElement()
        .accessibilityLabel("Tank level \(Fmt.pct(fraction))")
    }
}

private struct HistoryRow: View {
    let session: TankSession
    let group: (kmPerL: Double, sessions: Int)?

    private var days: String {
        guard let end = session.endDate else { return "" }
        let d = Int((end.timeIntervalSince(session.startDate) / 86_400).rounded())
        return d < 1 ? "" : d == 1 ? String(localized: " · 1 day") : String(localized: " · \(d) days")
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(Fmt.shortDate(session.startDate))
                        .font(.headline)
                        .lineLimit(1)
                    if session.full == false {
                        Text("partial")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.orange.opacity(0.15), in: Capsule())
                    }
                }
                Text("\(Fmt.num(session.fuelUsedL, 1)) L · \(Fmt.num(session.distanceKm)) km\(days)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(group.map { Fmt.num($0.kmPerL, 1) } ?? "--")
                        .font(.display(28))
                        .monospacedDigit()
                    Text("km/L").font(.caption).foregroundStyle(.secondary)
                }
                if let g = group, g.sessions > 1 {
                    Text("\(g.sessions) fill-ups")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .glassCard(radius: 20, padding: 14)
    }
}
