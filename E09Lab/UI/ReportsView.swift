import SwiftUI

/// JSON reports and logs written by the experiments, newest first. Share them to send results back.
struct ReportsView: View {
    @State private var files: [URL] = []

    var body: some View {
        List {
            if files.isEmpty { Text("No report yet.").foregroundStyle(.secondary) }
            ForEach(files, id: \.self) { url in
                HStack {
                    Image(systemName: url.pathExtension == "json" ? "doc.text" : "text.alignleft")
                    Text(url.lastPathComponent).font(.footnote)
                    Spacer()
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                }
            }
            .onDelete { offsets in
                for index in offsets { try? FileManager.default.removeItem(at: files[index]) }
                files = ReportStore.listReports()
            }
        }
        .navigationTitle("Reports")
        .toolbar { EditButton() }
        .onAppear { files = ReportStore.listReports() }
    }
}
