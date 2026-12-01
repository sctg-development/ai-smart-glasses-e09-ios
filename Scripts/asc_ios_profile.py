#!/usr/bin/env python3
"""Prepares the ad-hoc provisioning profile of the E09 Lab app through the App Store Connect API.

WHY THIS SCRIPT EXISTS
    An ad-hoc IPA can only be installed on devices that are listed in the provisioning profile embedded in it.
    Profiles are immutable: to add a newly registered phone, the profile has to be re-created. Doing that by hand in
    the developer portal on every change is error-prone, so the CI calls this script before every build: it makes
    sure a profile exists that (a) targets the app's explicit App ID, (b) contains the distribution certificate
    whose private key the CI holds, and (c) lists EVERY device currently enabled in the developer account. If the
    existing profile already satisfies all three it is reused, otherwise it is replaced.

WHAT IT NEEDS (environment variables, normally GitHub secrets; never printed)
    APPLE_API_KEY_ID      App Store Connect API key identifier (10 characters)
    APPLE_API_ISSUER_ID   issuer identifier (a UUID)
    APPLE_API_KEY_P8      contents of the AuthKey_*.p8 file (PEM text, or just its base64 body)

USAGE
    asc_ios_profile.py --bundle-id ID --profile-name NAME --p12 FILE --p12-password-env VAR --output FILE.mobileprovision

    --p12 / --p12-password-env  the distribution certificate the CI will sign with; its SERIAL NUMBER identifies the
                                certificate in the developer account (the account may hold several certificates with
                                the same display name, so the name is not reliable).
    --output                    where the downloaded profile is written.

OUTPUT
    A summary on standard output (profile name, UUID, number of devices, expiry) - never a secret - and the profile
    file. On success the last line is "PROFILE_UUID=<uuid>" so the workflow can read it.

DEPENDENCIES
    Python 3 standard library and the `openssl` command line tool (both present on GitHub's macOS runners). ES256
    JSON Web Tokens are signed with `openssl dgst` so that no third-party package is needed.
"""
import argparse
import base64
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.appstoreconnect.apple.com"


# --------------------------------------------------------------------------------------------------------
# Authentication
# --------------------------------------------------------------------------------------------------------

def _b64url(data: bytes) -> str:
    """Base64url without padding, as JWT requires."""
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def _der_to_raw(der: bytes) -> bytes:
    """Converts an ASN.1 DER ECDSA signature (what openssl emits) to the raw r||s form that JWT ES256 requires."""
    assert der[0] == 0x30, "not a DER sequence"
    idx = 2 if der[1] < 0x80 else 2 + (der[1] & 0x7F)
    assert der[idx] == 0x02
    r_len = der[idx + 1]
    r = der[idx + 2: idx + 2 + r_len]
    idx = idx + 2 + r_len
    assert der[idx] == 0x02
    s_len = der[idx + 1]
    s = der[idx + 2: idx + 2 + s_len]
    return r.lstrip(b"\x00").rjust(32, b"\x00") + s.lstrip(b"\x00").rjust(32, b"\x00")


def _private_key_pem() -> str:
    """Reads the API key from the environment, accepting PEM text or just its base64 body."""
    key = os.environ["APPLE_API_KEY_P8"].replace("\r", "").strip()
    if not key.startswith("-----BEGIN"):
        body = re.sub(r"\s+", "", key)
        key = "-----BEGIN PRIVATE KEY-----\n" + "\n".join(body[i:i + 64] for i in range(0, len(body), 64)) + "\n-----END PRIVATE KEY-----\n"
    return key


def _token() -> str:
    """Builds a short-lived (15 minute) ES256 JWT for the App Store Connect API."""
    header = _b64url(json.dumps({"alg": "ES256", "kid": os.environ["APPLE_API_KEY_ID"], "typ": "JWT"}).encode())
    now = int(time.time())
    payload = _b64url(json.dumps({"iss": os.environ["APPLE_API_ISSUER_ID"], "iat": now, "exp": now + 900,
                                  "aud": "appstoreconnect-v1"}).encode())
    signing_input = f"{header}.{payload}".encode()
    with tempfile.NamedTemporaryFile("w", delete=False) as handle:
        handle.write(_private_key_pem())
        key_path = handle.name
    os.chmod(key_path, 0o600)
    try:
        der = subprocess.run(["/usr/bin/openssl", "dgst", "-sha256", "-sign", key_path],
                             input=signing_input, capture_output=True, check=True).stdout
    finally:
        os.unlink(key_path)                      # the private key never outlives the call
    return f"{header}.{payload}.{_b64url(_der_to_raw(der))}"


def call(method: str, path: str, body=None):
    """Calls the API. Returns (HTTP status, decoded JSON). Error bodies are returned, not raised."""
    request = urllib.request.Request(
        API + path, method=method,
        headers={"Authorization": "Bearer " + _token(), "Content-Type": "application/json"},
        data=json.dumps(body).encode() if body is not None else None)
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            raw = response.read()
            return response.status, (json.loads(raw) if raw else {})
    except urllib.error.HTTPError as error:
        raw = error.read()
        try:
            return error.code, json.loads(raw)
        except ValueError:
            return error.code, {"raw": raw[:300].decode(errors="replace")}


def must(status, data, what):
    """Exits with a readable message (never a secret) when an API call failed."""
    if status not in (200, 201, 204):
        errors = data.get("errors", data) if isinstance(data, dict) else data
        sys.exit(f"ERROR {what}: HTTP {status} {json.dumps(errors)[:500]}")
    return data


# --------------------------------------------------------------------------------------------------------
# Certificate identification
# --------------------------------------------------------------------------------------------------------

def p12_serial(p12_path: str, password: str) -> str:
    """Serial number (uppercase hex, no leading zeros) of the certificate inside the PKCS#12 file.

    The API reports `serialNumber` in the same form, which makes it a reliable key to find "our" certificate
    among several that share the same display name.
    """
    env = dict(os.environ, P12_PASSWORD_FOR_OPENSSL=password)
    cert = subprocess.run(
        ["/usr/bin/openssl", "pkcs12", "-in", p12_path, "-clcerts", "-nokeys", "-passin", "env:P12_PASSWORD_FOR_OPENSSL"],
        capture_output=True, check=True, env=env).stdout
    out = subprocess.run(["/usr/bin/openssl", "x509", "-noout", "-serial"], input=cert, capture_output=True, check=True).stdout
    return out.decode().strip().split("=", 1)[1].lstrip("0").upper()


# --------------------------------------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------------------------------------

def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--bundle-id", required=True)
    parser.add_argument("--profile-name", required=True)
    parser.add_argument("--p12", required=True)
    parser.add_argument("--p12-password-env", required=True, help="name of the environment variable holding the .p12 password")
    parser.add_argument("--output", required=True)
    args = parser.parse_args()

    # 1. The App ID.
    status, data = call("GET", f"/v1/bundleIds?filter[identifier]={urllib.parse.quote(args.bundle_id)}&filter[platform]=IOS&limit=200")
    bundles = [b for b in must(status, data, "listing App IDs")["data"] if b["attributes"]["identifier"] == args.bundle_id]
    if not bundles:
        sys.exit(f"ERROR: App ID {args.bundle_id} does not exist in the developer account (see docs/SIGNING_AND_RELEASES.md)")
    bundle_pk = bundles[0]["id"]

    # 2. Our certificate, identified by serial number.
    serial = p12_serial(args.p12, os.environ[args.p12_password_env])
    status, data = call("GET", "/v1/certificates?limit=200")
    certificates = [c for c in must(status, data, "listing certificates")["data"] if c["attributes"]["serialNumber"].lstrip("0").upper() == serial]
    if not certificates:
        sys.exit("ERROR: the certificate inside the .p12 is not known to the developer account (revoked or deleted?)")
    certificate_id = certificates[0]["id"]
    print(f"certificate: {certificates[0]['attributes']['name']} (serial ends ...{serial[-6:]}), expires {certificates[0]['attributes']['expirationDate'][:10]}")

    # 3. Every enabled iOS device must be in the profile, otherwise the IPA would not install on it.
    status, data = call("GET", "/v1/devices?filter[platform]=IOS&filter[status]=ENABLED&limit=200")
    devices = must(status, data, "listing devices")["data"]
    if not devices:
        sys.exit("ERROR: no enabled iOS device is registered; register the test devices first (see docs/SIGNING_AND_RELEASES.md)")
    device_ids = sorted(d["id"] for d in devices)

    # 4. Reuse the existing profile only if it still covers the App ID, the certificate and every device.
    # Query values must be percent-encoded: the profile name contains a space.
    name_filter = urllib.parse.quote(args.profile_name)
    status, data = call("GET", f"/v1/profiles?filter[name]={name_filter}&filter[profileType]=IOS_APP_ADHOC&limit=50")
    existing = must(status, data, "listing profiles")["data"]
    reusable = None
    for profile in existing:
        pid = profile["id"]
        if profile["attributes"]["profileState"] != "ACTIVE":
            continue
        _, rel_devices = call("GET", f"/v1/profiles/{pid}/devices?limit=200")
        _, rel_certs = call("GET", f"/v1/profiles/{pid}/certificates?limit=200")
        _, rel_bundle = call("GET", f"/v1/profiles/{pid}/bundleId")
        covered = sorted(d["id"] for d in rel_devices.get("data", []))
        if (covered == device_ids and certificate_id in [c["id"] for c in rel_certs.get("data", [])]
                and rel_bundle.get("data", {}).get("id") == bundle_pk):
            reusable = profile
            break
    if reusable:
        print(f"reusing profile '{args.profile_name}' ({len(device_ids)} device(s))")
        profile = reusable
    else:
        for old in existing:                                     # a profile cannot be edited: replace it
            call("DELETE", f"/v1/profiles/{old['id']}")
        status, data = call("POST", "/v1/profiles", {"data": {
            "type": "profiles",
            "attributes": {"name": args.profile_name, "profileType": "IOS_APP_ADHOC"},
            "relationships": {
                "bundleId": {"data": {"type": "bundleIds", "id": bundle_pk}},
                "certificates": {"data": [{"type": "certificates", "id": certificate_id}]},
                "devices": {"data": [{"type": "devices", "id": d} for d in device_ids]},
            }}})
        profile = must(status, data, "creating the profile")["data"]
        print(f"created profile '{args.profile_name}' with {len(device_ids)} device(s)")

    # 5. Download it.
    content = base64.b64decode(profile["attributes"]["profileContent"])
    with open(args.output, "wb") as handle:
        handle.write(content)
    print(f"expires {profile['attributes']['expirationDate'][:10]}; written {len(content)} bytes")
    print(f"PROFILE_UUID={profile['attributes']['uuid']}")


if __name__ == "__main__":
    main()
