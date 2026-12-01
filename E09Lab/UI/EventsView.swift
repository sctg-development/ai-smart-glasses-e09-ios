import SwiftUI

/// Live list of what the glasses report on their own: use it to test the physical button and the touch surface.
///
/// What to look for (verified on a Mac): one button press → `ACTION_SYNC{isTakePhoto}`, `TAKE_PHOTO_ACK`,
/// `THUMBNAIL_COUNT_PUSH`; two presses → `isTakeVideo` + `RECORD_VIDEO_EVENT`; three → `isTakeAudio` +
/// `RECORD_AUDIO_EVENT`; the stop of a recording shows only a later `THUMBNAIL_COUNT_PUSH`. The touch surface gives
/// `isVolumeUp`/`isVolumeDown` for swipes (direction opposite to the configured assignment) and `isPlayMusic` for a tap.
struct EventsView: View {
    @Environment(LabEnvironment.self) private var env

    var body: some View {
        @Bindable var events = env.events
        List {
            Section {
                Toggle("Pause", isOn: $events.paused)
                Toggle("Hide periodic battery pushes", isOn: $events.hideBatteryPushes)
                Button("Clear (restart the clock at 0)") { events.clear() }
                Button("Save as a report") { _ = events.save(log: env.log) }
            } footer: {
                Text("Times are seconds since the last clear. Press the button or touch the temple and watch.")
            }
            Section("Events (\(events.lines.count))") {
                ForEach(events.lines.reversed()) { line in
                    HStack(alignment: .firstTextBaseline) {
                        Text(String(format: "%7.2f", line.t)).font(.footnote.monospaced()).foregroundStyle(.secondary)
                        Text(line.text).font(.footnote.monospaced())
                    }
                }
            }
        }
        .navigationTitle("Live events")
    }
}
