#!/usr/bin/env bash
# Builds the signed ad-hoc IPA of the E09 Lab app.
#
# Used by the GitHub workflow AND runnable on a Mac by hand, so that a signing problem can be reproduced locally.
#
# WHAT IT DOES, IN ORDER
#   1. Generates the Xcode project from project.yml (XcodeGen).
#   2. Imports the distribution certificate (.p12) into a THROW-AWAY keychain (never the login keychain).
#   3. Asks the App Store Connect API for an ad-hoc provisioning profile that covers every registered test device
#      (Scripts/asc_ios_profile.py) and installs it.
#   4. Archives the app (Release configuration = manual signing, see project.yml).
#   5. Exports an ad-hoc IPA.
#   6. Verifies the result: signature, team, embedded profile, devices, Wi-Fi entitlements.
#
# REQUIRED ENVIRONMENT (secrets; never printed)
#   IOS_DIST_P12_BASE64    base64 of the Apple Distribution certificate + private key (.p12), a single copy
#   IOS_DIST_P12_PASSWORD  its password
#   APPLE_API_KEY_ID, APPLE_API_ISSUER_ID, APPLE_API_KEY_P8   App Store Connect API key (see asc_ios_profile.py)
#
# OPTIONAL ENVIRONMENT
#   APP_VERSION    marketing version (CFBundleShortVersionString), default 0.1.0
#   BUILD_NUMBER   build number (CFBundleVersion), default 1
#   BUILD_COMMIT   commit hash embedded in every report, default "dev"
#
# OUTPUT: build/E09Lab.ipa
set -euo pipefail
cd "$(dirname "$0")/.."

BUNDLE_ID="org.eu.sctg-development.e09lab"
PROFILE_NAME="E09Lab AdHoc"          # must match PROVISIONING_PROFILE_SPECIFIER in project.yml
TEAM_ID="6G4W4D2F29"
APP_VERSION="${APP_VERSION:-0.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
BUILD_COMMIT="${BUILD_COMMIT:-dev}"

for name in IOS_DIST_P12_BASE64 IOS_DIST_P12_PASSWORD APPLE_API_KEY_ID APPLE_API_ISSUER_ID APPLE_API_KEY_P8; do
  [[ -n "${!name:-}" ]] || { echo "::error::missing environment variable $name" >&2; exit 1; }
done

WORK="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/e09lab-sign.XXXXXX")"
KEYCHAIN="$WORK/signing.keychain-db"
KEYCHAIN_PASSWORD="$(uuidgen)"
ORIGINAL_KEYCHAINS="$(security list-keychains -d user | tr -d '"' | tr -s ' \n' ' ')"
PROFILE_PATH=""

cleanup() {
  # Restore the keychain search list, then remove the temporary keychain, the key material and the profile.
  # shellcheck disable=SC2086
  security list-keychains -d user -s $ORIGINAL_KEYCHAINS >/dev/null 2>&1 || true
  security delete-keychain "$KEYCHAIN" >/dev/null 2>&1 || true
  [[ -n "$PROFILE_PATH" ]] && rm -f "$PROFILE_PATH"
  rm -rf "$WORK"
}
trap cleanup EXIT

echo "== 1/6 Generating the Xcode project"
xcodegen generate

echo "== 2/6 Importing the distribution certificate into a temporary keychain"
# whitespace is stripped first: a secret saved from a wrapped base64 dump is still the same certificate
printf '%s' "$IOS_DIST_P12_BASE64" | tr -d ' \t\r\n' | base64 --decode > "$WORK/dist.p12"
security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security set-keychain-settings -lut 3600 "$KEYCHAIN"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN"
security import "$WORK/dist.p12" -k "$KEYCHAIN" -P "$IOS_DIST_P12_PASSWORD" -T /usr/bin/codesign -T /usr/bin/security >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN" >/dev/null
# shellcheck disable=SC2086
security list-keychains -d user -s "$KEYCHAIN" $ORIGINAL_KEYCHAINS >/dev/null
security find-identity -v -p codesigning "$KEYCHAIN" | sed -E 's/[0-9A-F]{40}/<sha1>/'

echo "== 3/6 Preparing the ad-hoc provisioning profile"
export P12_PASSWORD_ENV_FOR_PROFILE="$IOS_DIST_P12_PASSWORD"
python3 Scripts/asc_ios_profile.py --bundle-id "$BUNDLE_ID" --profile-name "$PROFILE_NAME" \
  --p12 "$WORK/dist.p12" --p12-password-env P12_PASSWORD_ENV_FOR_PROFILE --output "$WORK/profile.mobileprovision" \
  | tee "$WORK/profile.log"
PROFILE_UUID="$(grep '^PROFILE_UUID=' "$WORK/profile.log" | cut -d= -f2)"
mkdir -p "$HOME/Library/MobileDevice/Provisioning Profiles"
PROFILE_PATH="$HOME/Library/MobileDevice/Provisioning Profiles/$PROFILE_UUID.mobileprovision"
cp "$WORK/profile.mobileprovision" "$PROFILE_PATH"

echo "== 4/6 Archiving"
rm -rf build/E09Lab.xcarchive build/export build/E09Lab.ipa
xcodebuild archive \
  -project E09Lab.xcodeproj -scheme E09Lab -configuration Release \
  -destination 'generic/platform=iOS' -archivePath build/E09Lab.xcarchive \
  MARKETING_VERSION="$APP_VERSION" CURRENT_PROJECT_VERSION="$BUILD_NUMBER" E09_BUILD_COMMIT="$BUILD_COMMIT" \
  OTHER_CODE_SIGN_FLAGS="--keychain $KEYCHAIN" \
  | cat

echo "== 5/6 Exporting the ad-hoc IPA"
cat > "$WORK/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>ad-hoc</string>
  <key>teamID</key><string>$TEAM_ID</string>
  <key>signingStyle</key><string>manual</string>
  <key>signingCertificate</key><string>Apple Distribution</string>
  <key>provisioningProfiles</key>
  <dict><key>$BUNDLE_ID</key><string>$PROFILE_NAME</string></dict>
  <key>stripSwiftSymbols</key><true/>
  <key>thinning</key><string>&lt;none&gt;</string>
</dict>
</plist>
PLIST
xcodebuild -exportArchive -archivePath build/E09Lab.xcarchive -exportPath build/export \
  -exportOptionsPlist "$WORK/ExportOptions.plist" OTHER_CODE_SIGN_FLAGS="--keychain $KEYCHAIN" \
  | cat
cp build/export/E09Lab.ipa build/E09Lab.ipa

echo "== 6/6 Verifying the IPA"
Scripts/ios_verify_ipa.sh build/E09Lab.ipa
echo "IPA ready: build/E09Lab.ipa"
