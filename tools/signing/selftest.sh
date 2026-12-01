#!/usr/bin/env bash
# Proves verify_apk.sh can FAIL. Needs a known-good release-signed APK and the Android debug keystore.
# Usage: tools/signing/selftest.sh <release-signed.apk>      (exit 0 = all four checks behaved)
set -uo pipefail
GOOD="${1:?usage: selftest.sh <release-signed.apk>}"
HERE="$(cd "$(dirname "$0")" && pwd)"
SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-/opt/android/sdk}}"
BT="$(ls -d "$SDK"/build-tools/* | sort -V | tail -1)"
DBG="${DEBUG_KEYSTORE:-$HOME/.android/debug.keystore}"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
fail=0
check() { # name expected_exit cmd...
  local name="$1" want="$2"; shift 2
  "$@" >"$T/out" 2>&1; local got=$?
  if { [ "$want" = 0 ] && [ "$got" = 0 ]; } || { [ "$want" != 0 ] && [ "$got" != 0 ]; }; then echo "ok   $name (exit $got)"; else echo "BAD  $name: wanted exit $want got $got"; tail -3 "$T/out"; fail=1; fi
}
check "release-signed APK passes" 0 bash "$HERE/verify_apk.sh" "$GOOD"
if [ -f "$DBG" ]; then
  "$BT/apksigner" sign --ks "$DBG" --ks-pass pass:android --key-pass pass:android --out "$T/dbg.apk" "$GOOD" 2>/dev/null
  check "debug-signed copy fails" 1 bash "$HERE/verify_apk.sh" "$T/dbg.apk"
else echo "skip debug-signed check (no $DBG)"; fi
cp "$GOOD" "$T/tamper.apk"; python3 -I - "$T/tamper.apk" <<'PY'
import sys; p = sys.argv[1]; b = bytearray(open(p, 'rb').read()); b[5000] ^= 0xFF; open(p, 'wb').write(b)
PY
check "tampered copy fails" 1 bash "$HERE/verify_apk.sh" "$T/tamper.apk"
check "missing file fails" 1 bash "$HERE/verify_apk.sh" "$T/nope.apk"
exit $fail
