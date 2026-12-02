# E09 Lab — iOS research app for the EYEVUE E09 glasses

E09 Lab is a **test bench**, not a product. It runs scripted experiments that answer questions about the
low-cost EYEVUE E09 AI glasses which cannot be answered from a Mac: how iOS behaves with the glasses' Bluetooth LE
protocol, Wi-Fi access point, Classic-Bluetooth audio and background execution. Every experiment writes a JSON report
that can be shared and compared.

* Target: **iOS 18.0+**, iPhone and iPad. Swift 5 language mode, SwiftUI, Swift Package Manager.
* Distribution: **signed ad-hoc IPA** produced by GitHub Actions, installable only on registered test devices.
* Protocol knowledge comes from the sibling repositories
  [`ai-smart-glasses-e09`](https://github.com/sctg-development/ai-smart-glasses-e09) (documentation) and
  [`ai-smart-glasses-e09-reverse`](https://github.com/sctg-development/ai-smart-glasses-e09-reverse) (macOS tool).

## Experiments

| Id | Question |
|----|----------|
| E1 Connection | What does iOS see of the glasses (advertisement, GATT layout, identity, latency)? |
| E2 Microphone | Does the BLE Opus microphone stream stay continuous, also with the phone locked? |
| E3 Photos | Preview timing, re-sent block repair, signature of a stored photo. |
| E4 Wi-Fi | iOS join prompt, join time, HTTP list/download, return to the normal network. |
| E5 Audio | A2DP playback while BLE photos and the microphone run; route behaviour. |
| E6 Assistant | Glasses mic → speech-to-text → chat → text-to-speech → playback timings. |

Details, parameters and how to read the reports: [`docs/EXPERIMENTS.md`](docs/EXPERIMENTS.md).

## Safety

The app never sends the destructive `FILE_DOWNLOAD_FINISH` variant that clears the glasses' storage, and never deletes
files on the glasses. Experiments that take photos store them on the glasses (like the physical button).

## Install a release build

1. Download `E09Lab-<version>.ipa.age` from the [Releases](../../releases) page (or the workflow artifact). The IPA is
   encrypted with [age](https://age-encryption.org) because it embeds the UDIDs of the test devices. Decrypt it with
   the private key matching one of the public keys in `recipients.txt`:
   `age --decrypt -i ~/.age/key.txt -o E09Lab.ipa E09Lab-<version>.ipa.age`
   To be added as a recipient, send your age public key to the maintainer: the next build will be encrypted for you.
2. Install the decrypted `E09Lab.ipa` on a **registered** device (see [`docs/SIGNING_AND_RELEASES.md`](docs/SIGNING_AND_RELEASES.md)):
   * Finder (Mac): select the iPhone, drag the `.ipa` onto it; or
   * `xcrun devicectl device install app --device <device-id> E09Lab-<version>.ipa`.
3. Open the app, allow Bluetooth, Local Network and Location when asked, then connect the glasses from the
   **Glasses** tab.

An ad-hoc profile only works on the devices embedded in it: an unregistered phone refuses the installation.

## Build from source

```sh
brew install xcodegen
xcodegen generate          # creates E09Lab.xcodeproj from project.yml (the project file is not committed)
open E09Lab.xcodeproj      # run on a device with your own team, or on a simulator (no Bluetooth there)
(cd Packages/E09Core && swift test)   # 67 unit tests, no hardware needed
```

For a signed IPA see `Scripts/ios_build_ipa.sh` and the signing guide.

## Repository layout

| Path | Content |
|------|---------|
| `Packages/E09Core` | Platform-independent logic: frame codec, decoders, photo reassembly/repair, WAV, Opus, AI providers. Fully unit-tested. |
| `E09Lab` | The iOS app: BLE, Wi-Fi, audio, experiments, UI. |
| `Scripts` | `ios_build_ipa.sh` (build+sign), `ios_verify_ipa.sh`, `asc_ios_profile.py` (provisioning profile via App Store Connect API). |
| `docs` | Architecture, experiments, signing and release procedure. |
| `.github/workflows/ios.yml` | CI. |

Architecture: [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md).

## Privacy

AI keys entered in Settings are stored in the iOS Keychain. Experiment E6 sends the recorded speech to the AI
providers you configured. Reports contain device model, iOS version and the glasses' Bluetooth identifier; review them
before sharing publicly.

## License

MIT, see [`LICENSE`](LICENSE).
