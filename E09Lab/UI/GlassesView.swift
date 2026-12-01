import CoreBluetooth
import E09Core
import SwiftUI

/// Scan, connect and inspect the glasses.
///
/// Tip shown on screen: after the first connection the app remembers the glasses and can reconnect **without
/// scanning** — the only way to reach them from the background, because their advertisement has no service UUID.
struct GlassesView: View {
    @Environment(LabEnvironment.self) private var env

    var body: some View {
        @Bindable var settings = env.settings
        List {
            Section("Status") {
                LabeledContent("Bluetooth", value: bluetoothText(env.ble.bluetoothState))
                LabeledContent("Connection", value: env.ble.state.label)
                if env.ble.isReady {
                    LabeledContent("Name", value: env.ble.connectedName ?? "—")
                    LabeledContent("Battery", value: env.ble.batteryPercent.map { "\($0) %" } ?? "—")
                    LabeledContent("Project / customer", value: "\(env.ble.identity.project ?? "?") / \(env.ble.identity.customer ?? "?")")
                    LabeledContent("Firmware BT / ISP", value: "\(env.ble.identity.btVersion ?? "?") / \(env.ble.identity.ispVersion ?? "?")")
                    LabeledContent("Capability mask", value: env.ble.identity.capabilityMask.map { String(format: "0x%08X", $0) } ?? "?")
                }
                LabeledContent("Unexpected disconnections", value: "\(env.ble.disconnectCount)")
                if env.ble.restoredByIOS { Label("Relaunched by iOS (state restoration)", systemImage: "arrow.clockwise") }
            }

            Section {
                Button("Scan (20 s)") { env.ble.startScan() }
                if env.ble.state == .scanning { Button("Stop scan") { env.ble.stopScan() } }
                Button("Reconnect to the last device (no scan)") { env.ble.reconnectToLastDevice() }
                    .disabled(env.settings.lastPeripheralID == nil)
                if env.ble.state == .ready || env.ble.state == .connecting || env.ble.state == .discovering {
                    Button("Disconnect", role: .destructive) { env.ble.disconnect() }
                }
            } footer: {
                Text("The glasses do not advertise their service, so the scan has no filter and only works in the foreground. Reconnecting by identifier also works in the background.")
            }

            Section("Devices seen") {
                if env.ble.devices.isEmpty { Text("None yet. Switch the glasses on and scan.").foregroundStyle(.secondary) }
                ForEach(env.ble.devices) { device in
                    Button {
                        env.ble.connect(to: device)
                    } label: {
                        VStack(alignment: .leading) {
                            HStack {
                                Text(device.name)
                                Spacer()
                                Text(badge(device.match)).font(.caption).foregroundStyle(device.match == .strict ? .green : .secondary)
                            }
                            Text("RSSI \(device.rssi) dBm · services \(device.advertisedServices.isEmpty ? "none advertised" : device.advertisedServices.joined(separator: ","))")
                                .font(.caption).foregroundStyle(.secondary)
                            if !device.manufacturerHex.isEmpty {
                                Text("manufacturer \(device.manufacturerHex)").font(.caption2.monospaced()).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Toggle("Show every Bluetooth device", isOn: $settings.showAllDevices)
            }
        }
        .navigationTitle("Glasses")
    }

    private func badge(_ match: E09Advertisement.Match) -> String {
        switch match {
        case .strict: return "E09 (name + company ID)"
        case .nameOnly: return "name only"
        case .companyOnly: return "company ID only"
        case .none: return ""
        }
    }

    private func bluetoothText(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOn: return "On"
        case .poweredOff: return "Off"
        case .unauthorized: return "Not authorised (Settings → E09 Lab)"
        case .unsupported: return "Unsupported"
        case .resetting: return "Resetting"
        default: return "Unknown"
        }
    }
}
