# Architecture

## Two layers

**`Packages/E09Core`** (Swift package, iOS 18 / macOS 14) has no dependency on UIKit, CoreBluetooth or the network
stack, so it is testable with `swift test` on any Mac:

* `Protocol/` — constants (`E09.GATT/Command/Param/Framing/Wifi`), `FrameCodec` (frames `AB 55`/`AC 55` and file
  frames `52 58`, byte-sum checksum), decoders (battery, action flags, thumbnail count, identity, Wi-Fi info, clock,
  advertisement), command names for logs.
* `Photo/` — `PhotoReassembler` (state machine for `0x97/0x98/0x99`), `PhotoRepair` (removes a block the firmware
  re-sent in about 19 % of BLE photos), `JPEG` helpers.
* `Media/` — `GlassesFileList` (JSON/XML listing parser), `WAV`, `OpusMicDecoder` (40-byte packets, 16 kHz, via the
  `swift-opus` package pinned to a commit).
* `AI/` — speech-to-text, chat and text-to-speech providers (Cohere, Gemini, OpenRouter) with key pools and failover.
* `Support/Stats` — min/median/percentile helpers used by reports.

**`E09Lab`** (the app) is `@MainActor` + `@Observable` SwiftUI code:

* `App/LabEnvironment` owns every service and is injected into the views. `BackgroundTracker` records foreground /
  background transitions for the endurance test.
* `BLE/BLEManager` — scanning (without service filter: the glasses do not advertise service `AA12`), connection,
  reconnection by identifier, CoreBluetooth state restoration, serialized writes at least 50 ms apart,
  `request(_:payload:expect:timeout:)` for command/answer pairs, observers for raw notifications, and the connect
  handshake (including the `TIME` command, which the firmware needs after every connection).
  `PhotoService` implements preview (`0x31`) and stored (`0x30`) captures; `EventRecorder` timestamps button events.
* `Wifi/GlassesWifi` — `NEHotspotConfiguration` join, HTTP through a `URLSession` with cellular disabled so traffic is
  forced onto the glasses' Wi-Fi. `LocationAuthorizer` (needed for SSID reads) and `NetworkWatcher` (path changes).
* `Audio/` — route monitoring (A2DP vs HFP) and the system route picker.
* `Experiments/` — `ExperimentSpec` (id, text, parameters, async body), `ExperimentContext`, `ExperimentRunner`,
  `QuestionBroker` (yes/no questions to the tester). One file per experiment.
* `Support/` — persistent session log, JSON `ReportStore` (`Verdict`, `ExperimentReport`), Keychain wrapper, settings.
* `UI/` — SwiftUI screens (Glasses, Experiments, Events, Audio route, Media, Reports, Log, Settings).

## Data flow of an experiment

`ExperimentRunner.start` creates an `ExperimentReport`, runs the spec's `body` in a `Task`, collects progress lines,
then writes `Documents/e09lab_reports/<id>_<timestamp>.json`. Documents are exposed in the Files app
(`UIFileSharingEnabled`). A report holds parameters, measurements, notes, verdicts and the device info.

## Concurrency rules

Everything touching UI state is `@MainActor`. CoreBluetooth callbacks are delivered on the main queue to keep the
model simple; timing uses `ProcessInfo.systemUptime`, never wall-clock time, except to match stored photo names.

## Background behaviour

`UIBackgroundModes`: `bluetooth-central` (notifications continue while locked) and `audio` (needed by experiments that
play sound). Scanning without a service filter works only in the foreground, so reconnection uses the stored peripheral
identifier.
