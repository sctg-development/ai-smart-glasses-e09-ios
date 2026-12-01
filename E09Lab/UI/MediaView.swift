import SwiftUI
import UIKit

/// Photos saved by the experiments (BLE previews, repaired previews, files downloaded over Wi-Fi).
///
/// A preview saved as `*_repaired.jpg` had a block re-sent by the firmware and was repaired: look at it, it should
/// have no band of noise and no displaced picture.
struct MediaView: View {
    @State private var files: [URL] = []

    var body: some View {
        List {
            if files.isEmpty { Text("No photo yet. Run the photo or Wi-Fi experiment.").foregroundStyle(.secondary) }
            ForEach(files, id: \.self) { url in
                HStack {
                    if let image = UIImage(contentsOfFile: url.path) {
                        Image(uiImage: image).resizable().scaledToFit().frame(width: 96, height: 72)
                    } else {
                        Image(systemName: "doc").frame(width: 96, height: 72)
                    }
                    VStack(alignment: .leading) {
                        Text(url.lastPathComponent).font(.footnote)
                        Text(size(url)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                }
            }
            .onDelete { offsets in
                for index in offsets { try? FileManager.default.removeItem(at: files[index]) }
                reload()
            }
        }
        .navigationTitle("Photos")
        .toolbar { EditButton() }
        .onAppear(perform: reload)
    }

    private func reload() {
        let urls = (try? FileManager.default.contentsOfDirectory(at: ReportStore.mediaDirectory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        files = urls.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return a > b
        }
    }

    private func size(_ url: URL) -> String {
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
