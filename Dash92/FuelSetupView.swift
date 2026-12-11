import SwiftUI

/// First-run fuel setup: the cluster odometer and the current fuel level, so
/// the remaining-fuel gauge and range work before the first fill-up.
struct FuelSetupView: View {
    @ObservedObject var fuel: FuelTracker
    @Environment(\.dismiss) private var dismiss
    @State private var odo = ""
    @State private var eighths = 4.0

    /// Set when the driver taps "Later", so the sheet doesn't nag every drive.
    static let deferredKey = "fuel.setupDeferred"

    private var levelL: Double { fuel.tankSizeL * eighths / 8 }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("Current km on the dash", text: $odo)
                            .keyboardType(.numberPad)
                        Text("km").foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Odometer")
                } footer: {
                    Text("The app keeps it updated from vehicle speed as you drive.")
                }

                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(levelLabel).font(.headline)
                            Spacer()
                            Text("≈ \(Fmt.num(levelL)) L")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $eighths, in: 0...8, step: 1) {
                            Text("Fuel level")
                        } minimumValueLabel: {
                            Text("E").font(.caption.weight(.bold))
                        } maximumValueLabel: {
                            Text("F").font(.caption.weight(.bold))
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("Fuel level")
                } footer: {
                    Text("Read it off the fuel gauge. The next full fill-up replaces this guess with real numbers.")
                }
            }
            .navigationTitle("Fuel tracking")
            .navigationBarTitleDisplayMode(.inline)
            .dashboardBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Later") {
                        UserDefaults.standard.set(true, forKey: Self.deferredKey)
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                }
            }
            .onAppear { odo = fuel.odometerKm.map { String(Int($0)) } ?? "" }
        }
    }

    private var levelLabel: String {
        switch Int(eighths) {
        case 0: String(localized: "Empty")
        case 8: String(localized: "Full")
        case 2: "1/4"
        case 4: "1/2"
        case 6: "3/4"
        default: "\(Int(eighths))/8"
        }
    }

    private func save() {
        let digits = odo.filter(\.isNumber)
        if let km = Double(digits) { fuel.setOdometer(km) }
        fuel.startTracking(levelL: levelL)
        UserDefaults.standard.removeObject(forKey: Self.deferredKey)
        dismiss()
    }
}
