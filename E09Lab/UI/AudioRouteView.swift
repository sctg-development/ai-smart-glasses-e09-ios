import SwiftUI

/// Current audio route, the system route picker and manual tone/command buttons.
///
/// The classic-Bluetooth pairing of the glasses cannot be done from an app: pair them in *Settings → Bluetooth*,
/// then pick them with the route button here (or from Control Centre). This screen only *shows* what iOS decided.
struct AudioRouteView: View {
    @Environment(LabEnvironment.self) private var env

    var body: some View {
        List {
            Section("Outputs") {
                if env.audio.outputs.isEmpty { Text("none") }
                ForEach(env.audio.outputs) { port in
                    VStack(alignment: .leading) {
                        Text(port.name)
                        Text(port.type + (port.isA2DP ? " — A2DP" : port.isHFP ? " — HFP (low quality)" : ""))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                HStack { Text("Choose the output"); Spacer(); RoutePickerView().frame(width: 36, height: 36) }
            }
            Section("Inputs") {
                if env.audio.inputs.isEmpty { Text("none (the session is playback-only)") }
                ForEach(env.audio.inputs) { Text("\($0.name) — \($0.type)") }
            }
            Section("Session") {
                LabeledContent("Category", value: env.audio.category)
                Button("Configure: playback") { env.audio.configurePlayback() }
                Button("Configure: playAndRecord + Bluetooth HFP/A2DP") { env.audio.configurePlayAndRecordWithBluetooth() }
            }
            Section("Try") {
                Button("Play a 3 s tone (440 Hz)") { Task { await env.audio.playTone(frequency: 440, seconds: 3) } }
                Button("Send DEVICE_CONNECT_A2DP (0x68) to the glasses") {
                    Task { _ = await env.ble.send(0x68, payload: [0x00]) }
                }.disabled(!env.ble.isReady)
                Button("Stop playback") { env.audio.stop() }
            }
            Section("Route changes since launch") {
                if env.audio.changes.isEmpty { Text("none yet").foregroundStyle(.secondary) }
                ForEach(Array(env.audio.changes.enumerated()), id: \.offset) { _, change in
                    Text(change).font(.caption.monospaced())
                }
            }
        }
        .navigationTitle("Audio route")
        .onAppear { env.audio.refresh() }
    }
}
