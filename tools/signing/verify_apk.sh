#!/usr/bin/env bash
# Verify an APK: valid signature (v2 or v3 scheme), exactly ONE signer, that signer is the pinned release certificate
# (not the debug key), and print versionCode.
# Usage: tools/signing/verify_apk.sh path/to/app.apk
# Self-test (debug-signed copy must FAIL, tampered copy must FAIL): tools/signing/selftest.sh <good-release.apk>
set -euo pipefail
APK="${1:?usage: verify_apk.sh <apk>}"
[ -f "$APK" ] || { echo "FAIL: no such file: $APK"; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"
SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-/opt/android/sdk}}"
BT="${ANDROID_BUILD_TOOLS:-$(ls -d "$SDK"/build-tools/* 2>/dev/null | sort -V | tail -1)}"
[ -x "$BT/apksigner" ] || { echo "FAIL: apksigner not found (set ANDROID_HOME or ANDROID_BUILD_TOOLS)"; exit 1; }
EXPECTED="$(grep -v '^#' "$HERE/release-cert.sha256" | tr -d ': \n\r' | tr 'A-F' 'a-f')"
[[ "$EXPECTED" =~ ^[0-9a-f]{64}$ ]] || { echo "FAIL: release-cert.sha256 is not a SHA-256 fingerprint"; exit 1; }
# apksigner exits non-zero on any integrity or signature failure; under `set -e` that fails this script too.
OUT="$("$BT/apksigner" verify --verbose --print-certs "$APK" 2>&1 | grep -v '^Picked up ')" || { echo "$OUT" | head -5; echo "FAIL: apksigner rejected the APK"; exit 1; }
echo "$OUT" | grep -E '^Signer #|^Number of signers' | sed -n '1,6p'
SIGNERS="$(echo "$OUT" | grep -m1 '^Number of signers' | awk '{print $NF}')"
[ "$SIGNERS" = "1" ] || { echo "FAIL: expected exactly 1 signer, found '${SIGNERS:-none}'"; exit 1; }
echo "$OUT" | grep -Eq '^Verified using v[23](\.1)? scheme .*: true' || { echo "FAIL: not verified with APK Signature Scheme v2/v3 (v1-only signatures are not accepted)"; exit 1; }
ACTUAL="$(echo "$OUT" | grep -m1 'certificate SHA-256 digest' | awk '{print $NF}' | tr 'A-F' 'a-f')"
[ -n "$ACTUAL" ] || { echo "FAIL: no certificate found"; exit 1; }
if [ "$ACTUAL" != "$EXPECTED" ]; then
  echo "FAIL: APK is NOT signed with the pinned release certificate"; echo "  expected $EXPECTED"; echo "  actual   $ACTUAL"; exit 1
fi
echo "PASS: signature valid and matches pinned release certificate"
"$BT/aapt2" dump badging "$APK" 2>/dev/null | grep -m1 -o "versionCode='[0-9]*' versionName='[^']*'" || true
