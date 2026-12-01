#!/usr/bin/env bash
# Verifies a signed E09 Lab IPA and prints the facts a tester needs: who signed it, which devices it installs on,
# and whether the Wi-Fi entitlements survived. Exits non-zero if anything essential is wrong.
#
# Usage: Scripts/ios_verify_ipa.sh build/E09Lab.ipa
set -euo pipefail
IPA="${1:?usage: ios_verify_ipa.sh <file.ipa>}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
unzip -q "$IPA" -d "$WORK"
APP="$(ls -d "$WORK"/Payload/*.app | head -1)"

# 1. The code signature must be valid for the whole bundle.
codesign --verify --strict --deep "$APP"
echo "signature: valid"
codesign -dvv "$APP" 2>&1 | grep -E "^(Identifier|Authority|TeamIdentifier|Signed Time)" | sed -E 's/^/  /'

# 2. The embedded provisioning profile: type, devices, expiry.
security cms -D -i "$APP/embedded.mobileprovision" > "$WORK/profile.plist"
python3 - "$WORK/profile.plist" <<'PY'
import plistlib, sys
p = plistlib.load(open(sys.argv[1], "rb"))
e = p["Entitlements"]
devices = p.get("ProvisionedDevices", [])
print(f"profile: {p['Name']} | team {p['TeamIdentifier'][0]} | app id {e['application-identifier']}")
print(f"  ad-hoc: {bool(devices) and not e.get('get-task-allow')} | devices: {len(devices)} | expires {p['ExpirationDate'].date()}")
needed = ["com.apple.developer.networking.HotspotConfiguration", "com.apple.developer.networking.wifi-info"]
missing = [k for k in needed if not e.get(k)]
print("  Wi-Fi entitlements in the profile:", "ok" if not missing else f"MISSING {missing}")
sys.exit(1 if missing or not devices else 0)
PY

# 3. The entitlements actually signed into the binary must include the Wi-Fi ones too.
codesign -d --entitlements :- "$APP" 2>/dev/null > "$WORK/entitlements.plist" || true
for key in com.apple.developer.networking.HotspotConfiguration com.apple.developer.networking.wifi-info; do
  grep -q "$key" "$WORK/entitlements.plist" && echo "  signed entitlement: $key" || { echo "  MISSING signed entitlement: $key"; exit 1; }
done
echo "  app version: $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Info.plist") ($(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Info.plist")), commit $(/usr/libexec/PlistBuddy -c 'Print :E09BuildCommit' "$APP/Info.plist" 2>/dev/null || echo '?')"
