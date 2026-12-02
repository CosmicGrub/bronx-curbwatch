#!/usr/bin/env bash
# Team R: repeatable release pipeline for Bronx CurbWatch. Owns: tools/release/*. Never commits, pushes, or prints secrets.
#
#   tools/release/build_release.sh [--version X.Y.Z] [--build N] [--preflight] [--clean] [--universal] [--out DIR]
#
#   --version/--build  default: read from mobile/pubspec.yaml (version: X.Y.Z+N)
#   --preflight        non-release run: artifacts are labelled PREFLIGHT, gate/board/changelog/pubspec preconditions are
#                      reported as warnings instead of aborting, and analyze/test failures do not stop the build
#   --clean            run `flutter clean` first (slow; use for the real release)
#   --universal        also build one universal APK (extra ~3 min)
#   --out DIR          artifact directory (default /home/claude/out)
# Environment: CURBWATCH_API, CURBWATCH_MANIFEST_PUBKEY (passed as --dart-define; empty = feature off, reported).
# Exit 0 only if every step and every verification passed.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MOBILE="$ROOT/mobile"
export PATH="/opt/sdk/flutter/bin:$PATH" PUB_CACHE="${PUB_CACHE:-/opt/sdk/pubcache}" ANDROID_HOME="${ANDROID_HOME:-/opt/android/sdk}"
export CI="${CI:-true}"          # suppress interactive flutter prompts / root warning noise
OUT="/home/claude/out"; BOARD="${BOARD_FILE:-/home/claude/teamboard/BOARD.md}"
VERSION=""; BUILD=""; PREFLIGHT=0; CLEAN=0; UNIVERSAL=0
while [ $# -gt 0 ]; do case "$1" in
  --version) VERSION="${2:?}"; shift 2;; --build) BUILD="${2:?}"; shift 2;;
  --preflight) PREFLIGHT=1; shift;; --clean) CLEAN=1; shift;; --universal) UNIVERSAL=1; shift;;
  --out) OUT="${2:?}"; shift 2;; -h|--help) sed -n '2,16p' "$0"; exit 0;;
  *) echo "unknown argument: $1" >&2; exit 2;; esac; done

PUB_LINE="$(grep -m1 '^version:' "$MOBILE/pubspec.yaml" | awk '{print $2}')"
PUB_VER="${PUB_LINE%%+*}"; PUB_BUILD="${PUB_LINE##*+}"
VERSION="${VERSION:-$PUB_VER}"; BUILD="${BUILD:-$PUB_BUILD}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "bad --version '$VERSION' (want X.Y.Z)" >&2; exit 2; }
[[ "$BUILD" =~ ^[0-9]+$ ]] || { echo "bad --build '$BUILD' (want integer)" >&2; exit 2; }
LABEL="$VERSION"; [ "$PREFLIGHT" = 1 ] && LABEL="$VERSION-PREFLIGHT"
LOGDIR="$OUT/logs/$LABEL"; STEPS="$LOGDIR/steps.tsv"; META="$LOGDIR/meta.env"
mkdir -p "$OUT" "$LOGDIR"; : >"$STEPS"; : >"$META"; : >"$LOGDIR/preconditions.txt"
T_START=$SECONDS
meta() { printf '%s=%q\n' "$1" "$2" >>"$META"; }
note() { echo "$*" | tee -a "$LOGDIR/preconditions.txt"; }
PRE_FAIL=0
# precondition result: pass/fail (fatal unless preflight, where it becomes WARN)
pre() { # PASS|FAIL text
  if [ "$1" = FAIL ]; then if [ "$PREFLIGHT" = 1 ]; then note "WARN  (preflight) $2"; else note "FAIL  $2"; PRE_FAIL=$((PRE_FAIL+1)); fi
  else note "$1  $2"; fi; }
hardfail() { note "FAIL  $1"; PRE_FAIL=$((PRE_FAIL+1)); }

meta VERSION "$VERSION"; meta BUILD "$BUILD"; meta LABEL "$LABEL"; meta PREFLIGHT "$PREFLIGHT"; meta OUT "$OUT"
meta STARTED_UTC "$(date -u +%FT%TZ)"; meta UNIVERSAL "$UNIVERSAL"
echo "=== Team R build_release: version $VERSION build $BUILD label $LABEL (preflight=$PREFLIGHT clean=$CLEAN universal=$UNIVERSAL)"

# ------------------------------------------------------------------ preconditions
echo "--- preconditions"
cd "$ROOT"
BRANCH="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')"; HEAD_SHA="$(git rev-parse --short=12 HEAD 2>/dev/null || echo '?')"
DIRTY_N="$(git status --porcelain 2>/dev/null | wc -l | tr -d ' ')"
TREE_FP="$(git ls-files -co --exclude-standard -z | while IFS= read -r -d '' f; do [ -f "$f" ] && sha256sum "$f"; done | sha256sum | cut -c1-16)"
meta GIT_BRANCH "$BRANCH"; meta GIT_HEAD "$HEAD_SHA"; meta GIT_DIRTY_FILES "$DIRTY_N"; meta TREE_FINGERPRINT "$TREE_FP"
note "INFO  git: branch $BRANCH, HEAD $HEAD_SHA, $DIRTY_N changed/untracked paths, working-tree fingerprint $TREE_FP"
[ "$DIRTY_N" -eq 0 ] || { [ "$PREFLIGHT" = 1 ] && note "INFO  dirty tree is expected for a preflight" || note "WARN  release built from a DIRTY tree ($DIRTY_N paths): commit first (tools/release_git.sh) for a reproducible release"; }

# pubspec vs request
if [ "$PUB_VER" = "$VERSION" ] && [ "$PUB_BUILD" = "$BUILD" ]; then pre PASS "pubspec version $PUB_LINE matches the request"
else pre FAIL "pubspec says $PUB_LINE but the request is $VERSION+$BUILD (bump mobile/pubspec.yaml before the real release; --build-name/--build-number override it for this build only)"; fi
# changelog top entry
CL_TOP="$(grep -m1 '^## ' "$ROOT/docs/CHANGELOG.md" || true)"
if [[ "$CL_TOP" == *"$VERSION"* ]]; then pre PASS "CHANGELOG top entry mentions $VERSION: ${CL_TOP:0:90}"
else pre FAIL "CHANGELOG top entry is '${CL_TOP:0:90}', expected it to name $VERSION"; fi
[[ "$CL_TOP" == *nreleased* || "$CL_TOP" == *"in progress"* ]] && note "WARN  CHANGELOG top heading still says Unreleased/in progress: F should finalise it at release"
# board BLOCKED entries and H countersigns
if [ -f "$BOARD" ]; then
  BLK="$(python3 -I - "$BOARD" <<'PY'
import re, sys
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
blocked = {}
for i, l in enumerate(lines):
    m = re.search(r"\] BLOCKED ([A-Z]+(?:-[A-Z])?) \d{4}-\d{2}-\d{2}", l)
    if m: blocked[m.group(1)] = i
open_ = []
for t, i in blocked.items():
    if not any(re.search(rf"H-SIGNED {re.escape(t)}\b", l) for l in lines[i + 1:]):
        open_.append(t)
signed = sorted({m.group(1) for l in lines for m in [re.search(r"\[H\] H-SIGNED ([A-Z]+(?:-[A-Z])?) ", l)] if m})
print("OPEN=" + ",".join(open_)); print("SIGNED=" + ",".join(signed))
PY
)"
  OPEN_B="$(sed -n 's/^OPEN=//p' <<<"$BLK")"; SIGNED="$(sed -n 's/^SIGNED=//p' <<<"$BLK")"
  meta H_SIGNED_TEAMS "$SIGNED"; meta OPEN_BLOCKED "$OPEN_B"
  note "INFO  H countersigns on the board: ${SIGNED:-none}"
  if [ -z "$OPEN_B" ]; then pre PASS "no BLOCKED entry without a later H-SIGNED for the same team"
  else pre FAIL "BLOCKED entries with no later H-SIGNED: $OPEN_B (a team's fix is not accepted until H countersigns)"; fi
else pre FAIL "board file $BOARD not found"; fi
# signing material (always required: even a preflight builds with the real key so signing is exercised)
KP="$MOBILE/android/key.properties"
if [ ! -f "$KP" ]; then hardfail "mobile/android/key.properties missing: release builds fail closed"
else
  kpget() { sed -n "s/^$1=//p" "$KP" | head -1 | sed 's/[[:space:]]*$//'; }
  KSF="$(kpget storeFile)"; KSA="$(kpget keyAlias)"
  if [ -z "$KSF" ] || [ -z "$KSA" ] || [ -z "$(kpget storePassword)" ] || [ -z "$(kpget keyPassword)" ]; then hardfail "key.properties lacks one of storeFile/storePassword/keyAlias/keyPassword"
  elif [ ! -f "$KSF" ]; then hardfail "keystore file named in key.properties does not exist"
  else
    # password is handed to keytool through the environment of this one command only (never argv, never echoed)
    KFP="$(KS_PW="$(kpget storePassword)" keytool -list -v -keystore "$KSF" -alias "$KSA" -storepass:env KS_PW 2>/dev/null | sed -n 's/^[[:space:]]*SHA256: //p' | head -1 | tr -d ': ' | tr 'A-F' 'a-f' || true)"
    PIN="$(grep -v '^#' "$ROOT/tools/signing/release-cert.sha256" | tr -d ': \n\r' | tr 'A-F' 'a-f')"
    if [ -z "$KFP" ]; then hardfail "could not read the keystore certificate fingerprint (wrong password/alias?)"
    elif [ "$KFP" = "$PIN" ]; then note "PASS  keystore certificate SHA-256 equals tools/signing/release-cert.sha256 (${KFP:0:8}...${KFP: -8})"; meta SIGNING_FP "$KFP"
    else hardfail "keystore fingerprint ${KFP:0:8}... differs from pinned ${PIN:0:8}...: wrong key or rotation not recorded in release-cert.sha256"; fi
  fi
fi
# gates
GATE_SUMMARY=""
if [ "$PREFLIGHT" = 1 ]; then
  if G="$("$ROOT/tools/verify_all.sh" --quick 2>&1)"; then note "PASS  verify_all.sh --quick (static gates; full gates run as the analyze/test steps below)"; else note "WARN  (preflight) verify_all.sh --quick has failing gates:"; echo "$G" | grep '^FAIL' | sed 's/^/        /' | tee -a "$LOGDIR/preconditions.txt"; fi
  GATE_SUMMARY="$(echo "$G" | grep -E '^(PASS|FAIL)' || true)"
else
  if G="$("$ROOT/tools/verify_all.sh" 2>&1)"; then note "PASS  verify_all.sh (full) green"; else hardfail "verify_all.sh (full) FAILED:"; echo "$G" | grep '^FAIL' | sed 's/^/        /' | tee -a "$LOGDIR/preconditions.txt"; fi
  GATE_SUMMARY="$(echo "$G" | grep -E '^(PASS|FAIL)' || true)"
fi
printf '%s\n' "$GATE_SUMMARY" >"$LOGDIR/gates.txt"
# defines
API_SET=no; PUB_SET=no
[ -n "${CURBWATCH_API:-}" ] && API_SET=yes; [ -n "${CURBWATCH_MANIFEST_PUBKEY:-}" ] && PUB_SET=yes
meta DEFINE_API_SET "$API_SET"; meta DEFINE_PUBKEY_SET "$PUB_SET"
[ "$API_SET" = yes ] || note "WARN  CURBWATCH_API is empty: the APK has no backend URL baked in (offline-only behaviour)"
[ "$PUB_SET" = yes ] || note "WARN  CURBWATCH_MANIFEST_PUBKEY is empty: manifest signature verification is DISABLED in this APK"
if [ "$PRE_FAIL" -gt 0 ]; then echo "=== ABORT: $PRE_FAIL precondition(s) failed (see above). Use --preflight for a non-release run."; meta RESULT "ABORTED_PRECONDITIONS"; exit 1; fi

# real releases never overwrite an existing release folder / legacy flat artifact
DEST="$OUT/v$LABEL"
if [ "$PREFLIGHT" = 0 ]; then
  shopt -s nullglob; EX=("$OUT"/BronxCurbWatch-"$VERSION"-*.apk "$DEST"/*.apk "$DEST"/SHA256S*.txt); shopt -u nullglob
  [ ${#EX[@]} -eq 0 ] || { echo "ABORT: ${EX[0]} already exists; refusing to overwrite a released version (bump the version or move the files)"; exit 1; }
fi

# ------------------------------------------------------------------ build steps
FAILED=()
excerpt() { grep -nE "^e: |error:|Error:|FAILURE|What went wrong|Execution failed|R8:|Manifest merger|Could not (resolve|find|get)|ERROR:|Exception|\[E\]|Some tests failed|FAILED|AAPT|lint" "$1" | head -40 | cut -c1-300 | sed 's/^/    | /' || true; }
step() { # name soft|hard "display command" cmd...
  local name="$1" mode="$2" disp="$3"; shift 3
  local log="$LOGDIR/$name.log" t0=$SECONDS rc=0
  echo ">>> [$name] $disp"
  ( cd "$MOBILE" && "$@" ) >"$log" 2>&1 || rc=$?
  printf '%s\t%s\t%s\t%s\n' "$name" "$rc" "$((SECONDS-t0))" "$disp" >>"$STEPS"
  if [ "$rc" -eq 0 ]; then echo "    ok (${SECONDS}s total, step $((SECONDS-t0))s)"; return 0; fi
  echo "    FAILED rc=$rc after $((SECONDS-t0))s; log $log"; excerpt "$log"; FAILED+=("$name")
  if [ "$mode" = hard ] || [ "$PREFLIGHT" = 0 ]; then return 1; fi
  return 0
}
finish_fail() { meta RESULT "FAILED:${FAILED[*]}"; meta DURATION_S "$((SECONDS-T_START))"
  "$ROOT/tools/release/package.sh" --label "$LABEL" --version "$VERSION" --build "$BUILD" --out "$OUT" --report-only $( [ "$PREFLIGHT" = 1 ] && echo --preflight ) || true
  echo "=== FAILED steps: ${FAILED[*]}   report: $DEST/BUILD_REPORT-$LABEL.md"; exit 1; }

# tool versions for the report
{ meta FLUTTER "$(flutter --version 2>/dev/null | head -1)"; meta DART "$(flutter --version 2>/dev/null | sed -n 's/.*Dart \([0-9.]*\).*/\1/p' | head -1)"; } || true
meta JDK "$(java -version 2>&1 | grep -v 'Picked up' | head -1)"
meta GRADLE "$(sed -n 's/.*gradle-\(.*\)-\(all\|bin\)\.zip.*/\1/p' "$MOBILE/android/gradle/wrapper/gradle-wrapper.properties")"
meta AGP "$(sed -n 's/.*com.android.application" version "\([^"]*\)".*/\1/p' "$MOBILE/android/settings.gradle")"
meta KOTLIN "$(sed -n 's/.*org.jetbrains.kotlin.android" version "\([^"]*\)".*/\1/p' "$MOBILE/android/settings.gradle")"
meta BUILD_TOOLS "$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -1 | xargs basename)"
meta PYTHON "$(python3 --version 2>&1)"

[ "$CLEAN" = 1 ] && { step flutter_clean hard "flutter clean" flutter clean || finish_fail; }
step pub_get hard "flutter pub get" flutter pub get || finish_fail
if [ -f "$MOBILE/l10n.yaml" ]; then step gen_l10n soft "flutter gen-l10n" flutter gen-l10n || finish_fail; fi
step analyze soft "flutter analyze" flutter analyze || finish_fail
step flutter_test soft "flutter test (20 min cap)" timeout 1200 flutter test --reporter expanded || finish_fail
step pytest soft "cd backend && python3 -m pytest -q tests" bash -c "cd '$ROOT/backend' && python3 -m pytest -q tests" || finish_fail
FT="$(grep -oE '\+[0-9]+' "$LOGDIR/flutter_test.log" 2>/dev/null | tail -1 | tr -d + || true)"; FTF="$(grep -oE '\-[0-9]+' "$LOGDIR/flutter_test.log" 2>/dev/null | tail -1 | tr -d - || true)"
PT="$(grep -oE '[0-9]+ passed' "$LOGDIR/pytest.log" 2>/dev/null | tail -1 || true)"
meta FLUTTER_TESTS_PASSED "${FT:-?}"; meta FLUTTER_TESTS_FAILED "${FTF:-0}"; meta PYTEST_RESULT "${PT:-unknown}"
echo "    tests: flutter ${FT:-?} passed, backend ${PT:-?}"

# stale outputs must never be mistaken for this build
rm -f "$MOBILE"/build/app/outputs/flutter-apk/app-*release*.apk* 2>/dev/null || true
rm -rf "$MOBILE/build/app/outputs/mapping/release" 2>/dev/null || true
DEFS=(--dart-define="CURBWATCH_API=${CURBWATCH_API:-}" --dart-define="CURBWATCH_MANIFEST_PUBKEY=${CURBWATCH_MANIFEST_PUBKEY:-}")
BDISP="flutter build apk --release --split-per-abi --build-name $VERSION --build-number $BUILD --dart-define=CURBWATCH_API=<${API_SET}> --dart-define=CURBWATCH_MANIFEST_PUBKEY=<${PUB_SET}>"
step build_apk hard "$BDISP" flutter build apk --release --obfuscate --split-debug-info=build/symbols --split-per-abi --build-name "$VERSION" --build-number "$BUILD" "${DEFS[@]}" || finish_fail
if [ "$UNIVERSAL" = 1 ]; then
  step build_universal hard "flutter build apk --release (universal) --build-name $VERSION --build-number $BUILD" flutter build apk --release --obfuscate --split-debug-info=build/symbols --build-name "$VERSION" --build-number "$BUILD" "${DEFS[@]}" || finish_fail
fi

# ------------------------------------------------------------------ collect artifacts
FD="$MOBILE/build/app/outputs/flutter-apk"; APKS=(); : >"$LOGDIR/apks.txt"; mkdir -p "$DEST"
for abi in arm64-v8a armeabi-v7a x86_64; do
  src="$FD/app-$abi-release.apk"
  if [ ! -f "$src" ]; then echo "FAIL: expected split APK missing: $src"; FAILED+=("missing-$abi"); continue; fi
  dst="$DEST/bronx-curbwatch-$LABEL-$abi.apk"
  cp -f "$src" "$dst"; APKS+=("$dst"); echo "$dst" >>"$LOGDIR/apks.txt"
done
if [ "$UNIVERSAL" = 1 ] && [ -f "$FD/app-release.apk" ]; then dst="$DEST/bronx-curbwatch-$LABEL-universal.apk"; cp -f "$FD/app-release.apk" "$dst"; echo "$dst" >>"$LOGDIR/apks.txt"; APKS+=("$dst"); fi
[ ${#APKS[@]} -gt 0 ] || finish_fail
MAPDIR="$MOBILE/build/app/outputs/mapping/release"
[ -f "$MAPDIR/mapping.txt" ] && cp -f "$MAPDIR/mapping.txt" "$DEST/bronx-curbwatch-$LABEL-mapping.txt"

# ------------------------------------------------------------------ verification
echo "--- verification"
V0=$SECONDS; VRC=0
"$ROOT/tools/release/verify_build.sh" --version "$VERSION" --build "$BUILD" --mapping-dir "$MAPDIR" --prev-dir "$OUT" "${APKS[@]}" >"$LOGDIR/verify.log" 2>&1 || VRC=$?
printf '%s\t%s\t%s\t%s\n' verify_build "$VRC" "$((SECONDS-V0))" "tools/release/verify_build.sh --version $VERSION --build $BUILD <apks>" >>"$STEPS"
grep -E '^(FAIL|WARN)|SUMMARY|RESULT' "$LOGDIR/verify.log" | cut -c1-260 || true
[ "$VRC" -eq 0 ] || FAILED+=("verify_build")

# ------------------------------------------------------------------ packaging + report
meta DURATION_S "$((SECONDS-T_START))"
meta RESULT "$([ ${#FAILED[@]} -eq 0 ] && echo PASS || echo "FAILED:${FAILED[*]}")"
"$ROOT/tools/release/package.sh" --label "$LABEL" --version "$VERSION" --build "$BUILD" --out "$OUT" $( [ "$PREFLIGHT" = 1 ] && echo --preflight ) $( [ "$UNIVERSAL" = 1 ] && echo --universal ) || FAILED+=("package")
meta DURATION_S "$((SECONDS-T_START))"
echo "=== DONE in $((SECONDS-T_START))s: $([ ${#FAILED[@]} -eq 0 ] && echo PASS || echo "FAILED (${FAILED[*]})")   report: $DEST/BUILD_REPORT-$LABEL.md"
[ ${#FAILED[@]} -eq 0 ]
