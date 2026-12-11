import CoreBluetooth
import SwiftUI

struct DeviceView: View {
    @ObservedObject var ecu: ECUManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                statusCard.cardRow(top: 8)

                Section {
                    if ecu.devices.isEmpty {
                        HStack(spacing: 10) {
                            if ecu.state == .scanning { ProgressView() }
                            Text(ecu.state == .scanning ? String(localized: "Looking for nearby adapters…") : String(localized: "No devices yet."))
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(ecu.devices, id: \.0.identifier) { peripheral, name in
                        Button {
                            ecu.connect(peripheral)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "antenna.radiowaves.left.and.right")
                                    .foregroundStyle(Color.brand)
                                    .frame(width: 24)
                                Text(name)
                                Spacer()
                                Text("Connect")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color.brand)
                            }
                        }
                        .tint(.primary)
                    }
                } header: {
                    HStack {
                        Text("Devices")
                        Spacer()
                        if ecu.state == .scanning {
                            Button("Stop") { ecu.stopScanning() }
                                .font(.subheadline)
                        } else {
                            Button("Scan") { ecu.startScanning() }
                                .font(.subheadline.weight(.semibold))
                        }
                    }
                    .textCase(nil)
                } footer: {
                    Text("OBD1 Bluetooth LE adapter (DX-BT04-E module). Classic-Bluetooth-only adapters don't show up on iPhone.")
                }
            }
            .navigationTitle("Device")
            .navigationBarTitleDisplayMode(.inline)
            .dashboardBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }

    private var statusText: (String, HealthStatus) {
        switch ecu.state {
        case .connected: (String(localized: "Connected"), .ok)
        case .connecting: (String(localized: "Connecting…"), .neutral)
        case .scanning: (String(localized: "Scanning…"), .neutral)
        case .idle: (ecu.savedName == nil ? String(localized: "Disconnected") : String(localized: "Out of range"), .neutral)
        }
    }

    private var statusCard: some View {
        let (text, status) = statusText
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: ecu.state == .connected ? "bolt.horizontal.circle.fill" : "bolt.horizontal.circle")
                    .font(.system(size: 38))
                    .foregroundStyle(ecu.state == .connected ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                    .symbolEffect(.pulse, isActive: ecu.state == .connecting || ecu.state == .scanning)
                VStack(alignment: .leading, spacing: 4) {
                    Text(ecu.connectedName ?? ecu.savedName ?? String(localized: "No adapter"))
                        .font(.display(28))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    StatusPill(status: status, text: text)
                }
                Spacer(minLength: 0)
            }

            if let id = ecu.ecuID {
                InfoRow(label: "ECU ID", value: id)
                    .fontDesign(.monospaced)
            }

            if ecu.savedName != nil {
                HStack(spacing: 10) {
                    if ecu.state == .idle {
                        Button {
                            ecu.reconnect()
                        } label: {
                            Label("Reconnect", systemImage: "arrow.clockwise")
                                .foregroundStyle(Color.brandLabel)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(Color.brand)
                    }
                    Button(role: .destructive) {
                        ecu.forgetSavedDevice()
                    } label: {
                        Label("Forget", systemImage: "trash")
                            .frame(maxWidth: ecu.state == .idle ? nil : .infinity)
                    }
                    .buttonStyle(.glass)
                }
                .controlSize(.large)
            } else {
                Text("The app reconnects to the saved adapter by itself whenever the ignition turns on.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .glassCard()
    }
}
