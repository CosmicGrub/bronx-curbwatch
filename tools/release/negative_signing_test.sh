#!/usr/bin/env bash
# Team R: prove the release-signing guard fails CLOSED, using the REAL tasks of mobile/android/app/build.gradle in a
# scratch COPY of the android project. The real key.properties is never moved, renamed, edited or read for its values: the
# copy is made without it, and a checksum before/after proves the original is untouched (a trap re-verifies on any exit).
#
#   tools/release/negative_signing_test.sh [--full]
#
# Fast mode (about 1 min): an init script disables every task except (package|assemble|bundle|sign)Release*, so the guard in
# build.gradle (a doFirst on those tasks) is reached immediately instead of after a 5-minute compile.
#   1. no key.properties, no env creds          -> assembleRelease ABORTS with the GradleException text, signingConfig=none
#   2. same + ALLOW_DEBUG_SIGNING=0             -> still aborts
#   3. env creds but keystore file missing      -> aborts
#   4. -PallowDebugSigning=true                 -> guard passes; effective config: signingConfig=debug, versionNameSuffix=-debugsigned
#   5. env creds + an existing file             -> guard passes; signingConfig=release, NO suffix
#   6. tools/signing/selftest.sh: a debug-signed re-sign of a real release APK is REJECTED by verify_apk.sh, tampering rejected
# --full adds (about 6 min): a real `flutter build apk --release` of the copy with ALLOW_DEBUG_SIGNING=1 (arm64 only); the APK must
#   carry versionName ...-debugsigned and tools/signing/verify_apk.sh must FAIL on it.
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export PATH="/opt/sdk/flutter/bin:$PATH" PUB_CACHE="${PUB_CACHE:-/opt/sdk/pubcache}" ANDROID_HOME="${ANDROID_HOME:-/opt/android/sdk}" CI=true
FULL=0; [ "${1:-}" = "--full" ] && FULL=1
KP="$ROOT/mobile/android/key.properties"
sum_kp() { if [ -f "$KP" ]; then sha256sum "$KP" | cut -d' ' -f1; else echo ABSENT; fi; }
KP_BEFORE="$(sum_kp)"; KP_MTIME="$(stat -c %Y "$KP" 2>/dev/null || echo 0)"
T="$(mktemp -d /tmp/curbwatch-negsign.XXXXXX)"
fail=0
cleanup() { rm -rf "$T"
  local after; after="$(sum_kp)"
  if [ "$after" != "$KP_BEFORE" ] || [ "$(stat -c %Y "$KP" 2>/dev/null || echo 0)" != "$KP_MTIME" ]; then echo "BAD  real key.properties CHANGED (checksum/mtime)"; exit 3; fi; }
trap cleanup EXIT
ok()  { echo "ok   $1"; }
bad() { echo "BAD  $1"; fail=1; }

# ---- scratch copy of the android project WITHOUT key.properties (and without build outputs)
mkdir -p "$T/m"
(cd "$ROOT/mobile" && tar --exclude=build --exclude=.gradle --exclude=key.properties --exclude='*.jks' -cf - android) | tar -xf - -C "$T/m"
cp "$ROOT/mobile/pubspec.yaml" "$T/m/"
[ ! -e "$T/m/android/key.properties" ] && ok "scratch copy has no key.properties (real file untouched, sha256 recorded)" || bad "copy still has key.properties"
cat > "$T/probe.init.gradle" <<'G'
gradle.taskGraph.whenReady { g -> g.allTasks.each { t -> if (!(t.name ==~ /(package|assemble|bundle|sign)Release.*/)) { t.enabled = false } } }
allprojects { p -> p.afterEvaluate { if (p.name == "app") {
  def r = p.android.buildTypes.getByName("release")
  println "SIGNING_PROBE signingConfig=" + (r.signingConfig == null ? "none" : r.signingConfig.name) + " versionNameSuffix=" + (r.versionNameSuffix ?: "")
} } }
G
touch "$T/fake.jks"
MSG="Release signing is not configured"
run() { # name want(abort|pass) expect_probe_regex [ENV=VAL ...] -- [gradle args]
  local name="$1" want="$2" probe="$3"; shift 3
  local envs=(); while [ "${1:-}" != "--" ] && [ $# -gt 0 ]; do envs+=("$1"); shift; done; shift
  local o rc; o="$(cd "$T/m/android" && env -u CURBWATCH_KEYSTORE_FILE -u CURBWATCH_KEYSTORE_PASSWORD -u CURBWATCH_KEY_ALIAS -u CURBWATCH_KEY_PASSWORD -u ALLOW_DEBUG_SIGNING \
      "${envs[@]}" timeout 420 ./gradlew -I "$T/probe.init.gradle" :app:assembleRelease --offline --console=plain "$@" 2>&1)"; rc=$?
  local has_msg=0; grep -q "$MSG" <<<"$o" && has_msg=1
  local pl; pl="$(grep -m1 SIGNING_PROBE <<<"$o" || true)"
  if [ "$want" = abort ]; then
    if [ "$has_msg" = 1 ] && [ "$rc" -ne 0 ]; then ok "$name -> aborted (rc=$rc) with GradleException \"$MSG...\"; ${pl:-no probe line}"
    else bad "$name: wanted abort with guard message, got rc=$rc msg=$has_msg"; echo "$o" | tail -8 | cut -c1-200; fi
  else
    if [ "$has_msg" = 0 ]; then ok "$name -> guard did NOT fire (rc=$rc from the stubbed-out build is irrelevant); ${pl:-no probe line}"
    else bad "$name: guard fired but should have passed"; echo "$o" | tail -6 | cut -c1-200; fi
  fi
  if [ -n "$probe" ]; then grep -Eq "$probe" <<<"$pl" && ok "   effective release config matches /$probe/" || bad "   effective config '$pl' does not match /$probe/"; fi
}
run "1 no credentials"                         abort 'signingConfig=none'                         --
run "2 ALLOW_DEBUG_SIGNING=0"                   abort 'signingConfig=none'                         ALLOW_DEBUG_SIGNING=0 --
run "3 env creds, keystore file missing"        abort 'signingConfig=none'                         CURBWATCH_KEYSTORE_FILE=/nonexistent.jks CURBWATCH_KEYSTORE_PASSWORD=x CURBWATCH_KEY_ALIAS=a CURBWATCH_KEY_PASSWORD=y --
run "4 -PallowDebugSigning=true"                pass  'signingConfig=debug versionNameSuffix=-debugsigned' -- -PallowDebugSigning=true
run "5 env creds + existing keystore file"      pass  'signingConfig=release versionNameSuffix=$'  CURBWATCH_KEYSTORE_FILE="$T/fake.jks" CURBWATCH_KEYSTORE_PASSWORD=x CURBWATCH_KEY_ALIAS=a CURBWATCH_KEY_PASSWORD=y --

# ---- 6. verify_apk.sh must reject debug-signed and tampered APKs (needs a real release-signed APK and the debug keystore)
GOOD=""; for f in $(ls -t /home/claude/out/BronxCurbWatch-*.apk 2>/dev/null); do case "$f" in *PREFLIGHT*|*universal*|*debugsigned*) continue;; esac
  "$ROOT/tools/signing/verify_apk.sh" "$f" >/dev/null 2>&1 && { GOOD="$f"; break; }; done
if [ -z "$GOOD" ]; then echo "SKIP 6 no release-signed APK available in /home/claude/out"
elif [ ! -f "$HOME/.android/debug.keystore" ]; then echo "SKIP 6 ~/.android/debug.keystore absent (debug re-sign impossible)"
else
  if S="$("$ROOT/tools/signing/selftest.sh" "$GOOD" 2>&1)"; then ok "6 selftest.sh with $(basename "$GOOD"): $(echo "$S" | grep -c '^ok') checks behaved (debug-signed copy FAILS verify_apk.sh)"; else bad "6 selftest.sh"; echo "$S" | tail -6; fi
fi

# ---- optional end-to-end: a real debug-signed build must carry the suffix and fail the pinned-certificate check
if [ "$FULL" = 1 ]; then
  echo "--- full: real build of a key-less copy with ALLOW_DEBUG_SIGNING=1 (arm64 only)"
  rm -rf "$T/m"; mkdir -p "$T/m"
  (cd "$ROOT" && tar --exclude=mobile/build --exclude=mobile/.dart_tool --exclude=mobile/android/.gradle --exclude=key.properties --exclude='*.jks' --exclude=.git -cf - mobile) | tar -xf - -C "$T/m"
  [ ! -e "$T/m/mobile/android/key.properties" ] || bad "full copy contains key.properties"
  if (cd "$T/m/mobile" && ALLOW_DEBUG_SIGNING=1 timeout 900 flutter build apk --release --target-platform android-arm64 --build-name 0.0.0 --build-number 1 >"$T/full.log" 2>&1); then
    A="$T/m/mobile/build/app/outputs/flutter-apk/app-release.apk"; [ -f "$A" ] || A="$(ls "$T"/m/mobile/build/app/outputs/flutter-apk/*.apk | head -1)"
    VN="$("$ANDROID_HOME"/build-tools/*/aapt2 dump badging "$A" 2>/dev/null | grep -m1 -o "versionName='[^']*'")"
    [[ "$VN" == *-debugsigned* ]] && ok "full: real APK $VN carries the -debugsigned suffix" || bad "full: versionName is $VN (no -debugsigned suffix)"
    if "$ROOT/tools/signing/verify_apk.sh" "$A" >/dev/null 2>&1; then bad "full: verify_apk.sh PASSED a debug-signed APK"; else ok "full: verify_apk.sh FAILS the debug-signed APK (pinned certificate mismatch)"; fi
  else bad "full: build of the key-less copy failed unexpectedly"; tail -15 "$T/full.log" | cut -c1-200; fi
fi
echo "---"; [ "$(sum_kp)" = "$KP_BEFORE" ] && ok "real key.properties checksum unchanged (sha256 starts ${KP_BEFORE:0:8}...)" || bad "real key.properties changed"
[ "$fail" -eq 0 ] && echo "NEGATIVE SIGNING TEST: PASS" || echo "NEGATIVE SIGNING TEST: FAIL"
exit "$fail"
