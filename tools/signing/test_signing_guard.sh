#!/usr/bin/env bash
# Exercises the REAL release-signing guard in mobile/android/app/build.gradle without building an APK.
# It copies android/ to a temp dir WITHOUT key.properties, registers a no-op task named packageReleaseProbe (the guard hooks
# every task matching (package|assemble|bundle|sign)Release.*, so the probe triggers exactly the same doFirst check), and
# runs it under different credential setups. Needs a warm/offline-capable Gradle (about 5 s per scenario after the first).
# Usage: PATH=/opt/sdk/flutter/bin:$PATH ANDROID_HOME=/opt/android/sdk tools/signing/test_signing_guard.sh [keystore.jks]
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
KS="${1:-/home/claude/keys/curbwatch.jks}"          # any file works; it is only checked for existence, never opened
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/m"; (cd "$ROOT/mobile" && tar --exclude=build --exclude=.gradle --exclude=key.properties -cf - android) | tar -xf - -C "$T/m"
cp "$ROOT/mobile/pubspec.yaml" "$T/m/"
cat > "$T/probe.init.gradle" <<'G'
allprojects { p -> p.afterEvaluate { if (p.name == "app") { p.tasks.register("packageReleaseProbe") { doLast { println "GUARD_PASSED" } } } } }
G
touch "$T/fake.jks"
fail=0
run() { # name expect(pass|abort) [ENV=VAL ...] -- [gradle args]
  local name="$1" want="$2"; shift 2
  local envs=(); while [ "${1:-}" != "--" ] && [ $# -gt 0 ]; do envs+=("$1"); shift; done; shift
  local out; out="$(cd "$T/m/android" && env -u CURBWATCH_KEYSTORE_FILE -u CURBWATCH_KEYSTORE_PASSWORD -u CURBWATCH_KEY_ALIAS \
      -u CURBWATCH_KEY_PASSWORD -u ALLOW_DEBUG_SIGNING "${envs[@]}" timeout 300 ./gradlew -I "$T/probe.init.gradle" :app:packageReleaseProbe --offline -q "$@" 2>&1)"
  local got=abort; echo "$out" | grep -q GUARD_PASSED && got=pass
  if [ "$got" = "$want" ]; then echo "ok   $name -> $got"; else echo "BAD  $name: wanted $want got $got"; echo "$out" | tail -5; fail=1; fi
}
run "no credentials aborts"                         abort --
run "-PallowDebugSigning=true passes"               pass  -- -PallowDebugSigning=true
run "ALLOW_DEBUG_SIGNING=1 passes"                  pass  ALLOW_DEBUG_SIGNING=1 --
run "ALLOW_DEBUG_SIGNING=0 aborts"                  abort ALLOW_DEBUG_SIGNING=0 --
run "all env creds but keystore file missing aborts" abort CURBWATCH_KEYSTORE_FILE=/nonexistent.jks CURBWATCH_KEYSTORE_PASSWORD=x CURBWATCH_KEY_ALIAS=a CURBWATCH_KEY_PASSWORD=y --
run "all env creds + existing file passes"          pass  CURBWATCH_KEYSTORE_FILE="$T/fake.jks" CURBWATCH_KEYSTORE_PASSWORD=x CURBWATCH_KEY_ALIAS=a CURBWATCH_KEY_PASSWORD=y --
run "missing key alias aborts"                      abort CURBWATCH_KEYSTORE_FILE="$T/fake.jks" CURBWATCH_KEYSTORE_PASSWORD=x CURBWATCH_KEY_PASSWORD=y --
run "blank password aborts"                         abort CURBWATCH_KEYSTORE_FILE="$T/fake.jks" CURBWATCH_KEYSTORE_PASSWORD=" " CURBWATCH_KEY_ALIAS=a CURBWATCH_KEY_PASSWORD=y --
exit $fail
