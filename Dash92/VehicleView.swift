import SwiftUI

/// Vehicle and ECU profile: what the cluster, alerts and fuel maths assume.
struct VehicleView: View {
    @ObservedObject var ecu: ECUManager
    @ObservedObject var fuel: FuelTracker
    @Environment(\.dismiss) private var dismiss
    @State private var store = VehicleStore.shared

    var body: some View {
        NavigationStack {
            Form {
                Section("Car") {
                    TextField("Name", text: $store.profile.name)
                    TextField("Engine", text: $store.profile.engine)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                }

                Section {
                    Stepper(value: $store.profile.cylinders, in: 1...8) {
                        LabeledContent("Cylinders", value: "\(store.profile.cylinders)")
                    }
                    rpmField("Redline", value: $store.profile.redlineRpm)
                    rpmField("Shift light", value: $store.profile.shiftLightRpm)
                    Toggle("VTEC", isOn: $store.profile.hasVTEC)
                } header: {
                    Text("Engine")
                } footer: {
                    Text("The redline sets the tachometer scale. The shift light beeps once per pull above its rpm.")
                }

                Section {
                    numberField("Tank", value: $fuel.tankSizeL, unit: "L")
                    numberField("Injector flow", value: $fuel.injectorFlowCcMin, unit: "cc/min")
                } header: {
                    Text("Fuel")
                } footer: {
                    Text("Used to estimate consumption from injector pulse width. Stock D16Y8: 45 L tank, 240 cc/min injectors.")
                }

                Section {
                    Picker("Profile", selection: $store.profile.ecu) {
                        ForEach(ECUProfile.allCases) { profile in
                            Text(profile.name).tag(profile)
                        }
                    }
                    if let id = ecu.ecuID {
                        LabeledContent("Detected ID", value: id)
                            .monospaced()
                    }
                } header: {
                    Text("ECU")
                } footer: {
                    Text(store.profile.ecu.detail)
                }

                ECUReportSection(ecu: ecu, profile: store.profile)

                BackupSection(ecu: ecu)

                Section {
                    Button("Reset to D16Y8 defaults", role: .destructive) {
                        store.profile = VehicleProfile()
                        fuel.tankSizeL = 45
                        fuel.injectorFlowCcMin = 240
                    }
                }
            }
            .navigationTitle("Vehicle")
            .navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .dashboardBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }

    private func rpmField(_ title: LocalizedStringKey, value: Binding<Double>) -> some View {
        numberField(title, value: value, unit: "rpm")
    }

    private func numberField(_ title: LocalizedStringKey, value: Binding<Double>, unit: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            TextField(unit, value: value, format: .number)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(width: 80)
            Text(unit).foregroundStyle(.secondary)
        }
    }
}
