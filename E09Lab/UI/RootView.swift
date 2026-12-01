import SwiftUI

/// Home screen: the connection summary, the experiments, and the tools.
struct RootView: View {
    @Environment(LabEnvironment.self) private var env

    var body: some View {
        NavigationStack {
            List {
                Section("Glasses") {
                    NavigationLink {
                        GlassesView()
                    } label: {
                        ConnectionSummary()
                    }
                }
                Section("Experiments") {
                    ForEach(env.experiments) { runner in
                        NavigationLink {
                            ExperimentDetailView(runner: runner)
                        } label: {
                            ExperimentRow(runner: runner)
                        }
                    }
                }
                Section("Tools") {
                    NavigationLink("Live events (button, touch)") { EventsView() }
                    NavigationLink("Audio route & tones") { AudioRouteView() }
                    NavigationLink("Photos") { MediaView() }
                    NavigationLink("Reports") { ReportsView() }
                    NavigationLink("Session log") { LogView() }
                    NavigationLink("Settings") { SettingsView() }
                }
            }
            .navigationTitle("E09 Lab")
        }
        // Yes/no questions asked by experiments ("did you hear the tone on the glasses?").
        .alert("Question", isPresented: Binding(get: { env.questions.pending != nil }, set: { _ in })) {
            Button("Yes") { env.questions.answer(true) }
            Button("No") { env.questions.answer(false) }
            Button("Skip", role: .cancel) { env.questions.answer(nil) }
        } message: {
            Text(env.questions.pending ?? "")
        }
    }
}

/// One-line connection status used on the home screen.
private struct ConnectionSummary: View {
    @Environment(LabEnvironment.self) private var env

    var body: some View {
        HStack {
            Image(systemName: env.ble.isReady ? "eyeglasses" : "eyeglasses.slash")
                .foregroundStyle(env.ble.isReady ? .green : .secondary)
            VStack(alignment: .leading) {
                Text(env.ble.isReady ? (env.ble.connectedName ?? "E09") : env.ble.state.label)
                if env.ble.isReady, let battery = env.ble.batteryPercent {
                    Text("Battery \(battery) %\(env.ble.charging ? " (charging)" : "")")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// One experiment in the list, with its last status.
private struct ExperimentRow: View {
    let runner: ExperimentRunner

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(runner.spec.title)
            Text(runner.spec.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            switch runner.status {
            case .running: Label("Running…", systemImage: "hourglass").font(.caption)
            case .finished(let verdict): Label(verdict, systemImage: "checkmark.seal").font(.caption)
            case .stopped: Label("Stopped", systemImage: "stop.circle").font(.caption)
            case .idle: EmptyView()
            }
        }
    }
}
