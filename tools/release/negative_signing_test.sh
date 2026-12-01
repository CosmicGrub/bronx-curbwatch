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
BT="${ANDROID_BUILD_TOOLS:-$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -1)}"
FULL=0; FULLONLY=0; [ "${1:-}" = "--full" ] && FULL=1; [ "${1:-}" = "--full-only" ] && { FULL=1; FULLONLY=1; }   # --full-only: skip the fast probes (1-6)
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
  [ "$FULLONLY" = 1 ] && return 0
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
if [ "$FULLONLY" = 1 ]; then :
elif [ -z "$GOOD" ]; then echo "SKIP 6 no release-signed APK available in /home/claude/out"
elif [ ! -f "$HOME/.android/debug.keystore" ]; then echo "SKIP 6 ~/.android/debug.keystore absent (debug re-sign impossible)"
else
  if S="$("$ROOT/tools/signing/selftest.sh" "$GOOD" 2>&1)"; then ok "6 selftest.sh with $(basename "$GOOD"): $(echo "$S" | grep -c '^ok') checks behaved (debug-signed copy FAILS verify_apk.sh)"; else bad "6 selftest.sh"; echo "$S" | tail -6; fi
fi

# ---- optional end-to-end (--full): REAL, unstubbed Gradle builds of a key-less scratch copy of the whole Flutter project.
#   A. no credentials, real tasks            -> must ABORT with the guard's GradleException (no APK produced)
#   B. -PallowDebugSigning=true (arm64 only) -> real APK, versionName ...-debugsigned, and tools/signing/verify_apk.sh must FAIL on it
# Slow (a few minutes each; run it with nohup in the background: shell tool calls time out around 4 minutes).
# The copy gets org.gradle.vfs.watch=false (a second concurrent daemon crashed with "Already watching path" in an earlier run)
# and a small heap with in-process Kotlin compilation, because the sandbox cgroup (about 8 GB) is shared: a 2.5-3.4 GB Gradle JVM was OOM-killed twice while other teams ran flutter test/analyze.
if [ "$FULL" = 1 ]; then
  echo "--- full: real builds of a key-less copy (A: no credentials must abort; B: -PallowDebugSigning=true arm64)"
  rm -rf "$T/m"; mkdir -p "$T/m"
  (cd "$ROOT" && tar --exclude=mobile/build --exclude=mobile/.dart_tool --exclude=mobile/android/.gradle --exclude=mobile/android/build --exclude=mobile/android/app/build \
      --exclude=key.properties --exclude='*.jks' --exclude=.git -cf - mobile) | tar -xf - -C "$T/m"
  [ ! -e "$T/m/mobile/android/key.properties" ] && ok "full: copy has no key.properties" || bad "full copy contains key.properties"
  printf '\norg.gradle.vfs.watch=false\norg.gradle.jvmargs=-Xmx1536m -XX:MaxMetaspaceSize=512m\nkotlin.compiler.execution.strategy=in-process\n' >>"$T/m/mobile/android/gradle.properties"
  # lintVital* of every plugin is the heaviest step; the sandbox cgroup (about 8 GB, shared) OOM-killed the Gradle JVM in it. It checks nothing this test needs.
  printf 'gradle.taskGraph.whenReady { g -> g.allTasks.each { t -> if (t.name.startsWith("lintVital")) t.enabled = false } }\n' >"$T/nolint.init.gradle"
  GENV=(env -u CURBWATCH_KEYSTORE_FILE -u CURBWATCH_KEYSTORE_PASSWORD -u CURBWATCH_KEY_ALIAS -u CURBWATCH_KEY_PASSWORD -u ALLOW_DEBUG_SIGNING)
  if ! (cd "$T/m/mobile" && flutter pub get >"$T/pub.log" 2>&1); then bad "full: flutter pub get failed in the copy"; tail -5 "$T/pub.log" | cut -c1-200
  else
    # A. real tasks, no credentials
    (cd "$T/m/mobile/android" && "${GENV[@]}" timeout 1500 ./gradlew -I "$T/nolint.init.gradle" :app:assembleRelease -Ptarget-platform=android-arm64 --offline --console=plain >"$T/fullA.log" 2>&1); rcA=$?
    if [ "$rcA" -ne 0 ] && grep -q "$MSG" "$T/fullA.log" && ! ls "$T"/m/mobile/build/app/outputs/flutter-apk/*.apk >/dev/null 2>&1; then
      ok "full A: real assembleRelease without credentials ABORTED (rc=$rcA) with the guard GradleException, no APK was produced"
      grep -m1 -B1 -A3 "What went wrong" "$T/fullA.log" | cut -c1-220 | sed 's/^/        | /'
    else bad "full A: expected guard abort, got rc=$rcA"; tail -12 "$T/fullA.log" | cut -c1-200; fi
    # B. explicit debug-signing opt-in
    (cd "$T/m/mobile/android" && "${GENV[@]}" timeout 2400 ./gradlew -I "$T/nolint.init.gradle" :app:assembleRelease -PallowDebugSigning=true -Ptarget-platform=android-arm64 --offline --console=plain >"$T/fullB.log" 2>&1); rcB=$?
    A="$(ls "$T"/m/mobile/build/app/outputs/flutter-apk/*release*.apk "$T"/m/mobile/android/app/build/outputs/apk/release/*.apk 2>/dev/null | head -1)"
    if [ "$rcB" -ne 0 ] || [ -z "$A" ]; then bad "full B: -PallowDebugSigning=true build failed rc=$rcB"; { grep -m1 -A8 "What went wrong" "$T/fullB.log"; grep -E "^e: |Exception" "$T/fullB.log" | head -5; } | cut -c1-240 | sed "s/^/        | /"; cp "$T/fullB.log" /tmp/negsign-fullB.last.log 2>/dev/null
    else
      VN="$("$BT"/aapt2 dump badging "$A" 2>/dev/null | grep -m1 -o "versionName='[^']*'" | sed "s/versionName='//; s/'\$//")"
      [[ "$VN" == *-debugsigned* ]] && ok "full B: real APK carries versionName $VN" || bad "full B: versionName is $VN (no -debugsigned suffix)"
      if V="$("$ROOT/tools/signing/verify_apk.sh" "$A" 2>&1)"; then bad "full B: verify_apk.sh PASSED a debug-signed APK"
      else ok "full B: verify_apk.sh REJECTS the debug-signed APK ($(grep -m1 '^FAIL' <<<"$V"))"; fi
      VB="$("$ROOT/tools/release/verify_build.sh" --version "${VN%-debugsigned}" --build 0 --prev-dir /nonexistent "$A" 2>&1)"; VBRC=$?
      if [ "$VBRC" -ne 0 ] && grep -q '^FAIL  pinned certificate' <<<"$VB" && grep -q 'DEBUG-SIGNED' <<<"$VB"; then ok "full B: verify_build.sh FAILS it on the pinned-certificate check and flags DEBUG-SIGNED"
      else bad "full B: verify_build.sh rc=$VBRC did not fail on pinned certificate + DEBUG-SIGNED"; grep -E '^FAIL' <<<"$VB" | head -5 | cut -c1-200; fi
    fi
  fi
  (cd "$T/m/mobile/android" 2>/dev/null && ./gradlew --stop >/dev/null 2>&1 || true)
fi
echo "---"; [ "$(sum_kp)" = "$KP_BEFORE" ] && ok "real key.properties checksum unchanged (sha256 starts ${KP_BEFORE:0:8}...)" || bad "real key.properties changed"
[ "$fail" -eq 0 ] && echo "NEGATIVE SIGNING TEST: PASS" || echo "NEGATIVE SIGNING TEST: FAIL"
exit "$fail"
