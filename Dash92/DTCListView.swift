import SwiftUI

struct DTCListView: View {
    @ObservedObject var ecu: ECUManager
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    if ecu.dtcs.isEmpty {
                        ContentUnavailableView {
                            Label("No codes", systemImage: "checkmark.seal.fill")
                                .foregroundStyle(.green)
                        } description: {
                            Text("The ECU has no trouble codes stored.")
                        }
                        .padding(.top, 30)
                    } else {
                        GlassEffectContainer(spacing: 10) {
                            VStack(spacing: 10) {
                                ForEach(ecu.dtcs, id: \.self) { code in codeCard(code) }
                            }
                        }
                        if let f = ecu.freezeFrame { freezeFrame(f) }
                    }
                }
                .padding(.horizontal)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background { DashboardBackground() }
            .navigationTitle("Check Engine")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear", systemImage: "trash", role: .destructive) { confirmClear = true }
                        .tint(.red)
                        .disabled(ecu.dtcs.isEmpty)
                }
            }
            .confirmationDialog("Clear all codes stored in the ECU?",
                                isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Clear codes", role: .destructive) { ecu.clearDTCs() }
            }
        }
    }

    private func codeCard(_ code: Int) -> some View {
        HStack(spacing: 14) {
            Text("\(code)")
                .font(.display(34))
                .monospacedDigit()
                .foregroundStyle(.yellow)
                .frame(width: 58, height: 58)
                .glassEffect(.regular.tint(.yellow.opacity(0.18)), in: .rect(cornerRadius: 16))
            VStack(alignment: .leading, spacing: 2) {
                Text(dtcNames[code] ?? String(localized: "Unknown code"))
                    .font(.headline)
                Text(dtcNames[code] == nil ? String(localized: "Check the service manual") : String(localized: "Code \(code) · Honda OBD1"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .glassCard(padding: 12)
    }

    private func freezeFrame(_ f: FreezeFrame) -> some View {
        let items: [(Double?, Int, String, String)] = [
            (f.vssKmh, 0, "km/h", String(localized: "Speed")),
            (f.ectC, 0, "°C", "ECT"),
            (f.iatC, 0, "°C", "IAT"),
            (f.mapMbar, 0, "mbar", "MAP"),
            (f.tpsPct, 0, "%", "TPS"),
            (f.batteryV, 1, "V", String(localized: "Battery")),
            (f.injMs, 1, "ms", String(localized: "Injector")),
            (f.o2V, 2, "V", "O2"),
            (f.stftPct, 1, "%", "STFT"),
            (f.ltftPct, 1, "%", "LTFT"),
            (f.iacvPct, 0, "%", "IACV"),
            (f.clv, 0, "", String(localized: "Load")),
        ]
        return VStack(alignment: .leading, spacing: 14) {
            CardHeader(title: "Freeze frame", icon: "camera.metering.matrix")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3),
                      alignment: .leading, spacing: 14) {
                ForEach(items, id: \.3) { v, digits, unit, label in
                    Metric(value: v.map { Fmt.num($0, digits, signed: label.hasSuffix("FT")) + (unit.isEmpty ? "" : " \(unit)") } ?? "--",
                           label: label, size: 24)
                }
            }
            Text("Sensor readings at the moment the code was stored. OBD1 doesn't store rpm.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .glassCard()
    }
}
