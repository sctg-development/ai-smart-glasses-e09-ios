import SwiftUI

/// The session log (also written to disk; see `LabLog`).
struct LogView: View {
    @Environment(LabEnvironment.self) private var env
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    var body: some View {
        List {
            Section {
                ShareLink(item: env.log.fileURL) { Label("Share this session's log file", systemImage: "square.and.arrow.up") }
                Button("Clear the list") { env.log.clearDisplay() }
            }
            Section("Entries (\(env.log.entries.count))") {
                ForEach(env.log.entries.reversed()) { entry in
                    VStack(alignment: .leading) {
                        Text("\(formatter.string(from: entry.date)) [\(entry.category)]")
                            .font(.caption2.monospaced()).foregroundStyle(.secondary)
                        Text(entry.message).font(.footnote)
                            .foregroundStyle(entry.level == .error ? .red : entry.level == .warning ? .orange : .primary)
                    }
                }
            }
        }
        .navigationTitle("Session log")
    }
}
