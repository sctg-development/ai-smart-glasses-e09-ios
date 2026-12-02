# Signing, IPA and releases

## Why ad-hoc, and why the IPA is encrypted
The app uses the Hotspot Configuration capability and is meant for a handful of known testers, not the App Store. An
**ad-hoc** IPA is signed with an *Apple Distribution* certificate and a provisioning profile that lists the allowed
device UDIDs. The repository is public, but the IPA embeds that profile (hence the UDIDs), so CI publishes it only
encrypted with [age](https://age-encryption.org) for the public keys in `recipients.txt`. Nothing secret is in the
repository: signing material lives in CI secrets only.

## Recipients
`recipients.txt` holds one age public key per line. To add a tester, append their key and publish a new release (older
files cannot be re-encrypted for new recipients). Decrypt with
`age --decrypt -i key.txt -o E09Lab.ipa E09Lab-<version>.ipa.age`.

## Apple developer account objects
* App ID `org.eu.sctg-development.e09lab` (team `6G4W4D2F29`) with the capabilities *Hotspot Configuration* and
  *Access WiFi Information*.
* One *Apple Distribution* certificate (a dedicated one, because the account limits how many exist). Its private key
  lives only in the CI secrets.
* Profile `E09Lab AdHoc` (type iOS ad-hoc), **re-created automatically** by CI when the device list or certificate
  changes. A profile cannot be edited, so the script deletes and recreates it.

## CI secrets
| Secret | Content |
|--------|---------|
| `IOS_DIST_P12_BASE64` | base64 of the distribution certificate + private key (.p12), one copy only |
| `IOS_DIST_P12_PASSWORD` | password of that .p12 |
| `APPLE_API_KEY_ID`, `APPLE_API_ISSUER_ID`, `APPLE_API_KEY_P8` | App Store Connect API key (needs the Developer role or higher) |

## Registering a new test device
1. Get its UDID (Finder → iPhone → click the serial number line; or Xcode → Devices).
2. Register it in the developer portal (Certificates, Identifiers & Profiles → Devices) or through the API.
3. Re-run the workflow: `asc_ios_profile.py` notices the new device, recreates the profile and the new IPA installs on it.
Existing IPAs do not gain the device: install a freshly built one.

## Build pipeline (`Scripts/ios_build_ipa.sh`)
1. `xcodegen generate`.
2. Import the .p12 into a throw-away keychain (whitespace in the base64 secret is tolerated).
3. `asc_ios_profile.py` ensures the profile, then it is installed under `~/Library/MobileDevice/Provisioning Profiles`.
4. `xcodebuild archive` — the *Release* configuration is manual signing (set in `project.yml`, scoped to the app
   target; a global profile specifier would break the Swift package targets).
5. `xcodebuild -exportArchive` with an ad-hoc `ExportOptions.plist` generated on the fly.
6. `Scripts/ios_verify_ipa.sh`: valid signature, team, ad-hoc profile, number of devices, Wi-Fi entitlements in the
   profile *and* in the signed binary.

The same script runs locally if the five variables are exported.

## Releasing
1. Make sure `main` is green in the *iOS* workflow.
2. Create a GitHub release whose tag is the version (`0.1.0`). Publishing it triggers the workflow, which builds the IPA
   with that version and uploads the age-encrypted `E09Lab-<version>.ipa.age` to the release.
3. Write exhaustive release notes: features, experiments, install steps, known limits.

## Installing
After decryption: Finder drag-and-drop, Apple Configurator, or `xcrun devicectl device install app --device <id> E09Lab.ipa`.
On iOS 16+ also enable *Developer Mode* (Settings → Privacy & Security) for ad-hoc apps if the system asks.

## Certificate and profile lifetime
Distribution certificates and profiles last one year. When they expire, create a new certificate, update the two
`IOS_DIST_*` secrets; the profile is recreated automatically.
