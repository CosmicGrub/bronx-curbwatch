#!/usr/bin/env bash
# Team R: verify one or more built APKs. Never modifies the APKs or the repo. Exit 1 if any FAIL.
# Usage: tools/release/verify_build.sh --version X.Y.Z --build N [--prev-apk P.apk | --prev-dir DIR] [--mapping-dir D] APK...
#   expected versionCode for a split APK = N + ABI offset (armeabi-v7a 1000, arm64-v8a 2000, x86 3000, x86_64 4000);
#   for a universal APK (several or no native ABIs) = N.   --allow-debugsigned downgrades the signer checks (never for releases).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export ANDROID_HOME="${ANDROID_HOME:-/opt/android/sdk}"
BT="${ANDROID_BUILD_TOOLS:-$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -1)}"
APKS=(); VERSION=""; BUILD=""; PREV_APK=""; PREV_DIR="/home/claude/out"; MAPDIR="$ROOT/mobile/build/app/outputs/mapping/release"
while [ $# -gt 0 ]; do case "$1" in
  --version) VERSION="$2"; shift 2;; --build) BUILD="$2"; shift 2;;
  --prev-apk) PREV_APK="$2"; shift 2;; --prev-dir) PREV_DIR="$2"; shift 2;;
  --mapping-dir) MAPDIR="$2"; shift 2;; -*) echo "unknown flag $1" >&2; exit 2;; *) APKS+=("$1"); shift;; esac; done
[ -n "$VERSION" ] && [ -n "$BUILD" ] && [ ${#APKS[@]} -gt 0 ] || { sed -n '2,6p' "$0"; exit 2; }
FAILS=0; WARNS=0
count() { FAILS=$((FAILS + $(grep -c '^FAIL' <<<"$1" || true))); WARNS=$((WARNS + $(grep -c '^WARN' <<<"$1" || true))); }
say() { local o; o="$(printf '%-4s  %s\n' "$1" "$2")"; echo "$o"; count "$o"; }
abi_offset() { case "$1" in armeabi-v7a) echo 1000;; arm64-v8a) echo 2000;; x86) echo 3000;; x86_64) echo 4000;; *) echo 0;; esac; }

# previous release = highest versionCode < the new one with the same ABI, among unsuffixed BronxCurbWatch-*.apk in PREV_DIR
find_prev() { # abi
  [ -n "$PREV_APK" ] && { echo "$PREV_APK"; return; }
  local best="" bestvc=0 f vc
  # accepts the legacy flat names (BronxCurbWatch-<v>-<abi>.apk) and the 0.6.0+ release folders (<dir>/v*/bronx-curbwatch-<v>-<abi>.apk)
  for f in "$PREV_DIR"/BronxCurbWatch-*.apk "$PREV_DIR"/v*/bronx-curbwatch-*.apk "$PREV_DIR"/bronx-curbwatch-*.apk; do
    [ -f "$f" ] || continue
    case "$f" in *PREFLIGHT*|*universal*|*fix*|*debugsigned*) continue;; esac
    [ "$(readlink -f "$f")" = "$(readlink -f "${APK_UNDER_TEST:-/nonexistent}")" ] && continue
    local nc; nc="$("$BT/aapt2" dump badging "$f" 2>/dev/null | grep -m1 "^native-code" || true)"
    [[ "$nc" == *"'$1'"* ]] || continue
    vc="$("$BT/aapt2" dump badging "$f" 2>/dev/null | grep -m1 -o "versionCode='[0-9]*'" | tr -dc 0-9)"
    local want=$(( BUILD + $(abi_offset "$1") ))
    [ -n "$vc" ] && [ "$vc" -lt "$want" ] && [ "$vc" -gt "$bestvc" ] && { best="$f"; bestvc="$vc"; }
  done
  echo "$best"
}

echo "== verify_build: version $VERSION build $BUILD; build-tools $(basename "$BT"); mapping dir $MAPDIR"
for APK in "${APKS[@]}"; do
  echo; echo "---- $(basename "$APK")  ($(stat -c %s "$APK") bytes)"
  [ -f "$APK" ] || { say FAIL "missing file $APK"; continue; }
  APK_UNDER_TEST="$APK"
  BADGE="$("$BT/aapt2" dump badging "$APK" 2>/dev/null)"
  NATIVE="$(grep -m1 '^native-code' <<<"$BADGE" | grep -o "'[^']*'" | tr -d "'" | tr '\n' ' ' | sed 's/ $//')"
  if [ "$(wc -w <<<"$NATIVE")" = "1" ]; then ABI="$NATIVE"; OFF="$(abi_offset "$ABI")"; else ABI="universal"; OFF=0; fi
  say INFO "abi=${ABI} native-code='${NATIVE:-none}'"
  # 1. apksigner (full verbose, scheme list)
  if SIG="$("$BT/apksigner" verify --verbose --print-certs "$APK" 2>&1 | grep -v '^Picked up')"; then
    say PASS "apksigner verify: $(grep -E '^Verified using v[0-9.]+ scheme' <<<"$SIG" | grep true | sed -E 's/^Verified using (v[0-9.]+) scheme \(([^)]*)\): true/\1 (\2)/' | tr '\n' ' ')"
  else say FAIL "apksigner verify rejected the APK: $(head -3 <<<"$SIG" | tr '\n' ' ')"; fi
  # 2. pinned certificate
  if V="$("$ROOT/tools/signing/verify_apk.sh" "$APK" 2>&1)"; then say PASS "pinned release certificate: $(grep -m1 '^PASS' <<<"$V")"
  else say FAIL "pinned certificate check: $(grep -E '^FAIL|expected|actual' <<<"$V" | tr '\n' ' ')"; fi
  # 3. badging
  badge_attr() { grep -m1 '^package:' <<<"$BADGE" | sed -nE "s/.*(^| )$1='([^']*)'.*/\2/p" || true; }
  PKG="$(badge_attr name)"; VC="$(badge_attr versionCode)"; VN="$(badge_attr versionName)"
  MINSDK="$( { grep -m1 '^minSdkVersion:' <<<"$BADGE" || true; } | tr -dc 0-9)"; TGT="$( { grep -m1 '^targetSdkVersion:' <<<"$BADGE" || true; } | tr -dc 0-9)"
  [ "$PKG" = "com.bronxcurbwatch" ] && say PASS "package id $PKG" || say FAIL "package id is '$PKG', expected com.bronxcurbwatch"
  WANT_VC=$((BUILD + OFF))
  [ "$VC" = "$WANT_VC" ] && say PASS "versionCode $VC (= build $BUILD + ABI offset $OFF)" || say FAIL "versionCode '$VC', expected $WANT_VC (build $BUILD + offset $OFF)"
  if [ "$VN" = "$VERSION" ]; then say PASS "versionName $VN"
  elif [[ "$VN" == "$VERSION-debugsigned" ]]; then say FAIL "versionName $VN: DEBUG-SIGNED build, not shippable"
  else say FAIL "versionName '$VN', expected $VERSION"; fi
  say INFO "minSdk=${MINSDK:-?} targetSdk=${TGT:-?} (project policy: 26 / 36)"
  [ "$MINSDK" = "26" ] || say WARN "minSdk is ${MINSDK:-?}, project value is 26"
  [ "$TGT" = "36" ] || say WARN "targetSdk is ${TGT:-?}, project value is 36"
  if [ -n "$NATIVE" ] && [ "$ABI" != universal ]; then say PASS "native-code ABI limited to $ABI"; else say INFO "universal/multi-ABI APK: $NATIVE"; fi
  # 4. 16 KB alignment (zipalign -P 16 supported by build-tools 35+; report honestly otherwise)
  ZHELP="$("$BT/zipalign" 2>&1 || true)"
  if [[ "$ZHELP" == *"-P <pagesize_kb>"* ]]; then
    if ZA="$("$BT/zipalign" -c -P 16 -v 4 "$APK" 2>&1)"; then say PASS "zipalign -c -P 16 (16 KB page-size zip alignment of stored .so files): ${ZA##*$'\n'}"
    else say FAIL "zipalign -c -P 16 failed: $(tail -3 <<<"$ZA" | tr '\n' ' ')"; fi
  else
    if ZA="$("$BT/zipalign" -c -p -v 4 "$APK" 2>&1)"; then say WARN "this zipalign has NO -P flag; only 4 KB alignment (-p) verified, 16 KB NOT verified by zipalign"
    else say FAIL "zipalign -c -p failed (and -P unsupported)"; fi
  fi
  # 5. python deep checks
  PREV="$(find_prev "$ABI")"
  [ -n "$PREV" ] && say INFO "previous release for diff: $(basename "$PREV") ($("$BT/aapt2" dump badging "$PREV" 2>/dev/null | grep -m1 -o "versionName='[^']*'"))"
  PMAN=""; [ -z "$PREV" ] && PMAN="$(find_prev arm64-v8a)"
  [ -z "$PREV" ] && [ -n "$PMAN" ] && say INFO "no previous $ABI split; permission/manifest diff uses $(basename "$PMAN") (manifest is identical across ABIs); size delta skipped"
  PYO="$(python3 -I "$ROOT/tools/release/apk_inspect.py" --apk "$APK" --abi "$ABI" --repo "$ROOT" --mapping-dir "$MAPDIR" ${PREV:+--prev-apk "$PREV"} ${PMAN:+--prev-manifest-apk "$PMAN"} 2>&1)" || PYO="$PYO"$'\n'"FAIL  apk_inspect.py crashed"
  echo "$PYO"; count "$PYO"
done
echo; echo "== verify_build SUMMARY: FAIL=$FAILS WARN=$WARNS"
[ "$FAILS" -eq 0 ] && { echo "RESULT: PASS"; exit 0; } || { echo "RESULT: FAIL"; exit 1; }
