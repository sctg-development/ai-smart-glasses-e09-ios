# Experiments

Each experiment shows its instructions in the app, saves a JSON report in `Documents/e09lab_reports` (open it from the
**Reports** tab or the Files app) and ends with a verdict: *confirmed*, *refuted* or *inconclusive*.
Connect the glasses from the **Glasses** tab first (except E4/E5 parts that say otherwise).

## E1 — Connection & identity (read-only)
Records the advertisement (company id `0x05D6`, name prefix `E09-`), the GATT services and characteristics found,
device identity, battery, and the latency of repeated queries. Question: is the protocol reachable from iOS exactly as
from macOS?

## E2 — Microphone stream
Starts the microphone (`0x57`), counts Opus packets (expected: 50/s, 40 bytes), measures gaps, then stops (`0x56`).
Parameters: duration, *Keep screen awake* (0 = let the phone lock). Partial reports are written every 10 s so that a
run interrupted by iOS still leaves data. Question: does `bluetooth-central` keep the stream alive in the background?

## E3 — BLE photos
Repeats preview captures (`0x31`, 320×180, stores nothing) and stored captures (`0x30`). Reports ack/first-chunk/total
times, whether the re-sent block repair was needed, and the thumbnail-count push signature of a stored photo.

## E4 — Wi-Fi join, list and download
Opens the glasses' access point over BLE (`0x39`), waits for the SSID, joins with `NEHotspotConfiguration` (iOS shows a
"Join" prompt), checks that the OS keeps the no-internet network, lists files over HTTP, finds the photo just stored
(stamped about +0.16 s from the trigger on the tested unit), downloads it and returns to the normal network.
Questions: how long does the join take, how intrusive is the prompt, does the phone fall back to cellular?

## E5 — A2DP with BLE traffic
Plays audio to the glasses over Classic Bluetooth while photos and microphone run, and asks the tester what was heard.
Reports the audio route (A2DP vs HFP) transitions. Pair the glasses in iOS Settings first.

## E6 — Assistant loop
Glasses microphone → speech-to-text → chat → text-to-speech → playback, with per-stage timings. Needs AI keys
(Settings). The recorded speech is sent to the configured providers.

## Reading a report
Top-level keys: `probe` (experiment id), `timestamp`, `durationSeconds`, `complete` (false for a partial report),
`overall`, `notes`, `verdicts` (list of `status` + `detail`), `device` (model, iOS version, `appVersion`, `appBuild`,
`buildCommit`), plus the experiment's own `parameters` and measurements. Files are named
`<experiment>_<timestamp>.json` in `Documents/e09lab_reports`, next to the session log `session-<date>.log`.
