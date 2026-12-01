import SwiftUI

/// Instructions, parameters, Run/Stop, live progress and the report of one experiment.
struct ExperimentDetailView: View {
    @Environment(LabEnvironment.self) private var env
    let runner: ExperimentRunner

    var body: some View {
        @Bindable var runner = runner
        List {
            Section("What it measures") { Text(runner.spec.summary) }
            Section("What to do") { Text(runner.spec.instructions) }

            if !runner.spec.parameters.isEmpty {
                Section("Parameters") {
                    ForEach(runner.spec.parameters) { parameter in
                        Stepper(value: Binding(
                            get: { runner.parameters[parameter.key] ?? parameter.defaultValue },
                            set: { runner.parameters[parameter.key] = $0 }
                        ), in: parameter.range, step: parameter.step) {
                            HStack {
                                Text(parameter.label)
                                Spacer()
                                Text("\(Int(runner.parameters[parameter.key] ?? parameter.defaultValue)) \(parameter.unit)")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            Section {
                if runner.isRunning {
                    Button("Stop", role: .destructive) { runner.stop() }
                } else {
                    Button("Run") { runner.start(environment: env) }
                        .disabled(!env.ble.isReady && runner.spec.id != "none")
                }
                statusRow
            } footer: {
                if !env.ble.isReady { Text("Connect the glasses first (Glasses screen).") }
            }

            if !runner.progressLines.isEmpty {
                Section("Progress") {
                    ForEach(Array(runner.progressLines.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.footnote.monospaced())
                    }
                }
            }

            if let url = runner.lastReportURL {
                Section("Report") {
                    ShareLink(item: url) { Label(url.lastPathComponent, systemImage: "square.and.arrow.up") }
                }
            }
        }
        .navigationTitle(runner.spec.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private var statusRow: some View {
        switch runner.status {
        case .idle: EmptyView()
        case .running: Label("Running…", systemImage: "hourglass")
        case .finished(let verdict): Label("Finished: \(verdict)", systemImage: "checkmark.seal")
        case .stopped: Label("Stopped", systemImage: "stop.circle")
        }
    }
}
