#!/usr/bin/env bash
# Team R: package one release. ONE command, version taken from mobile/pubspec.yaml:
#
#   tools/release/package.sh                       # packages the APKs currently in mobile/build/app/outputs/flutter-apk
#   tools/release/package.sh --version 0.7.0 --build 7 --out /home/claude/out [--preflight] [--allow-fail] [--dest DIR]
#
# Produces <out>/v<label>/ (never touches other versions):
#   bronx-curbwatch-<ver>-arm64-v8a.apk, -armeabi-v7a.apk, -x86_64.apk   (3 split APKs, renamed copies, bytes identical to the build)
#   bronx-curbwatch-<ver>-mapping.txt     R8 mapping for THIS build (pg_map_id proven equal to the dex by verify_build); needed to
#                                         de-obfuscate crash traces, so it ships with every release
#   bronx-curbwatch-<ver>-source.zip      `git archive` of the committed HEAD (+ the git-ignored, public gradle-wrapper.jar); no secrets
#   bronx-curbwatch-<ver>.bundle          `git bundle --all`, verified (committed history only)
#   MASTERFILE.pdf, CHANGELOG.pdf         copied from docs/ (regenerated into the release folder only if the .md is newer than its .pdf)
#   BUILD_REPORT-<ver>.md/.pdf, README.txt, SHA256SUMS.txt (self-checked with sha256sum -c)
# Called by build_release.sh (which passes --label/--version/--build and leaves run state in <out>/logs/<label>/); also runs standalone:
# it then verifies the APKs itself (verify_build.sh) and exits 1 if anything FAILS, unless --allow-fail. Never prints secrets.
# Existing release folders with APKs are never overwritten unless --preflight (preflight folders are regenerated).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export ANDROID_HOME="${ANDROID_HOME:-/opt/android/sdk}"
BT="${ANDROID_BUILD_TOOLS:-$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -1)}"
OUT="/home/claude/out"; LABEL=""; VERSION=""; BUILD=""; PREFLIGHT=0; UNIVERSAL=0; REPORT_ONLY=0; ALLOW_FAIL=0; DEST=""
while [ $# -gt 0 ]; do case "$1" in
  --label) LABEL="$2"; shift 2;; --version) VERSION="$2"; shift 2;; --build) BUILD="$2"; shift 2;; --out) OUT="$2"; shift 2;;
  --dest) DEST="$2"; shift 2;; --preflight) PREFLIGHT=1; shift;; --universal) UNIVERSAL=1; shift;; --report-only) REPORT_ONLY=1; shift;;
  --allow-fail) ALLOW_FAIL=1; shift;; -h|--help) sed -n '2,20p' "$0"; exit 0;; *) echo "unknown arg $1" >&2; exit 2;; esac; done
PUB_LINE="$(grep -m1 '^version:' "$ROOT/mobile/pubspec.yaml" | awk '{print $2}')"
VERSION="${VERSION:-${PUB_LINE%%+*}}"; BUILD="${BUILD:-${PUB_LINE##*+}}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] && [[ "$BUILD" =~ ^[0-9]+$ ]] || { echo "bad version/build '$VERSION+$BUILD' (pubspec says '$PUB_LINE')" >&2; exit 2; }
[ -n "$LABEL" ] || { LABEL="$VERSION"; [ "$PREFLIGHT" = 1 ] && LABEL="$VERSION-PREFLIGHT"; }
LOGDIR="$OUT/logs/$LABEL"; DEST="${DEST:-$OUT/v$LABEL}"
mkdir -p "$LOGDIR" "$DEST"
STANDALONE=0
if [ ! -f "$LOGDIR/meta.env" ]; then
  STANDALONE=1
  { printf 'VERSION=%q\nBUILD=%q\nLABEL=%q\nRESULT=%q\n' "$VERSION" "$BUILD" "$LABEL" "standalone-package (build not run by build_release.sh)"
    printf 'STARTED_UTC=%q\nGIT_BRANCH=%q\nGIT_HEAD=%q\nGIT_DIRTY_FILES=%q\n' "$(date -u +%FT%TZ)" "$(git -C "$ROOT" rev-parse --abbrev-ref HEAD)" "$(git -C "$ROOT" rev-parse --short=12 HEAD)" "$(git -C "$ROOT" status --porcelain | wc -l | tr -d ' ')"
    printf 'FLUTTER=%q\nBUILD_TOOLS=%q\n' "$(PATH=/opt/sdk/flutter/bin:$PATH flutter --version 2>/dev/null | head -1)" "$(basename "$BT")"; } >"$LOGDIR/meta.env"
  : >"$LOGDIR/steps.tsv"; : >"$LOGDIR/preconditions.txt"
fi
# shellcheck disable=SC1090
source "$LOGDIR/meta.env"
[ -n "${GIT_DIRTY_FILES:-}" ] || GIT_DIRTY_FILES=0
SFX=""; [ "$PREFLIGHT" = 1 ] && SFX="-PREFLIGHT"
ZIP="$DEST/bronx-curbwatch-$LABEL-source.zip"; BUNDLE="$DEST/bronx-curbwatch-$LABEL.bundle"; SUMS="$DEST/SHA256SUMS.txt"
MAPPING="$DEST/bronx-curbwatch-$LABEL-mapping.txt"; REPORT="$DEST/BUILD_REPORT-$LABEL.md"
MAPDIR="$ROOT/mobile/build/app/outputs/mapping/release"; FD="$ROOT/mobile/build/app/outputs/flutter-apk"
ZIP_NOTE="not built (--report-only)"; BUNDLE_NOTE="not built (--report-only)"; SECRETS_NOTE="n/a"
rm -f "$LOGDIR/package.problems" "$LOGDIR/package.warnings"
problem() { echo "$1" >>"$LOGDIR/package.problems"; echo "PROBLEM: $1"; }

if [ "$REPORT_ONLY" = 0 ]; then
  # an already released version is never overwritten
  if [ "$PREFLIGHT" = 0 ]; then
    shopt -s nullglob; OLD=("$DEST"/SHA256S*.txt "$DEST"/*-source.zip "$DEST"/*.bundle); shopt -u nullglob
    [ ${#OLD[@]} -eq 0 ] || { echo "ABORT: $DEST already holds a packaged release (${OLD[0]##*/}); refusing to overwrite. Bump the version or move the folder."; exit 1; }
  fi
  # ---------------------------------------------------------------- APKs (renamed copies)
  APK_LIST=(); [ -f "$LOGDIR/apks.txt" ] && mapfile -t APK_LIST <"$LOGDIR/apks.txt"
  if [ ${#APK_LIST[@]} -eq 0 ]; then
    echo "--- collecting split APKs from $FD (standalone)"
    : >"$LOGDIR/apks.txt"
    for abi in arm64-v8a armeabi-v7a x86_64; do
      src="$FD/app-$abi-release.apk"; dst="$DEST/bronx-curbwatch-$LABEL-$abi.apk"
      [ -f "$src" ] || { problem "expected split APK missing: $src (run flutter build apk --release --split-per-abi first)"; continue; }
      vn="$("$BT/aapt2" dump badging "$src" 2>/dev/null | grep -m1 -o "versionName='[^']*'" | sed "s/versionName='//; s/'\$//" || true)"
      [ "$vn" = "$VERSION" ] || { problem "$src has versionName '$vn', expected $VERSION: stale or debug-signed APK, not packaged"; continue; }
      cp -f "$src" "$dst"; echo "$dst" >>"$LOGDIR/apks.txt"
    done
    mapfile -t APK_LIST <"$LOGDIR/apks.txt"
    if [ ${#APK_LIST[@]} -eq 3 ] && [ ! -f "$LOGDIR/verify.log" ]; then
      echo "--- verifying (standalone)"
      VRC=0; "$ROOT/tools/release/verify_build.sh" --version "$VERSION" --build "$BUILD" --mapping-dir "$MAPDIR" --prev-dir "$OUT" "${APK_LIST[@]}" >"$LOGDIR/verify.log" 2>&1 || VRC=$?
      grep -E '^(FAIL|WARN)|SUMMARY|RESULT' "$LOGDIR/verify.log" | cut -c1-240
      [ "$VRC" -eq 0 ] || problem "verify_build.sh reported FAIL (see $LOGDIR/verify.log)"
    fi
  fi
  [ ${#APK_LIST[@]} -ge 3 ] || problem "fewer than 3 split APKs packaged"
  # ---------------------------------------------------------------- R8 mapping
  if [ -f "$MAPPING" ]; then :
  elif [ -s "$MAPDIR/mapping.txt" ]; then cp -f "$MAPDIR/mapping.txt" "$MAPPING"
  else problem "no R8 mapping.txt in $MAPDIR: crash traces of this release could not be de-obfuscated"; fi
  # ---------------------------------------------------------------- source zip via git archive (committed HEAD only)
  echo "--- source zip (git archive HEAD; committed files only)"
  DIRTY_NOW="$(git -C "$ROOT" status --porcelain | wc -l | tr -d ' ')"
  rm -f "$ZIP"
  git -C "$ROOT" archive --format=zip --prefix="bronx-curbwatch-$LABEL/" -o "$ZIP" HEAD
  # the Gradle wrapper jar is git-ignored but is a public build tool: add it so ./gradlew works from the zip (hash recorded in the README)
  python3 -I - "$ROOT" "$ZIP" "$LABEL" <<'PY'
import os, sys, zipfile
root, zp, label = sys.argv[1:4]
rel = "mobile/android/gradle/wrapper/gradle-wrapper.jar"
p = os.path.join(root, rel)
with zipfile.ZipFile(zp, "a", zipfile.ZIP_DEFLATED) as z:
    if os.path.isfile(p) and f"bronx-curbwatch-{label}/{rel}" not in z.namelist():
        z.write(p, f"bronx-curbwatch-{label}/{rel}"); print("added", rel)
PY
  # ---- verify the zip holds no secrets: names, then contents (password values never printed)
  KP="$ROOT/mobile/android/key.properties"
  SECRETS_OUT="$(python3 -I - "$ZIP" "$KP" <<'PY'
import re, sys, zipfile
zp, kp = sys.argv[1:3]
z = zipfile.ZipFile(zp)
bad_names = [n for n in z.namelist() if re.search(r"(^|/)(key\.properties|local\.properties)$|\.(jks|keystore|p12|pfx)$|/(build|\.dart_tool|\.gradle)/|__pycache__|\.pyc$|(^|/)\.env($|\.)|(^|/)\.git/", n)]
secrets = []
try:
    for line in open(kp):
        k, _, v = line.strip().partition("=")
        if k in ("storePassword", "keyPassword") and len(v) >= 6:
            secrets.append(v.encode())
except OSError:
    pass
markers = [re.compile(rb"-----BEGIN (?:RSA |EC |OPENSSH |ENCRYPTED |)PRIVATE KEY-----[A-Za-z0-9+/=\s]{80,}-----END"), re.compile(rb"(?m)^\s*(store|key)Password\s*=\s*\S+")]
hits = []
for info in z.infolist():
    if info.is_dir():
        continue
    d = z.read(info.filename)
    if d[:4] in (b"\xfe\xed\xfe\xed", b"\xce\xce\xce\xce"):
        hits.append((info.filename, "JKS/JCEKS magic"))
    if any(s in d for s in secrets):
        hits.append((info.filename, "contains a keystore password"))
    if any(m.search(d) for m in markers):
        hits.append((info.filename, "private key / password assignment pattern"))
print(f"entries={len(z.namelist())} bad_names={len(bad_names)} content_hits={len(hits)} password_values_checked={len(secrets)}")
for n in bad_names: print("BADNAME", n)
for n, why in hits: print("HIT", n, "->", why)
sys.exit(1 if bad_names or hits else 0)
PY
  )" && SEC_RC=0 || SEC_RC=$?
  echo "$SECRETS_OUT"
  if [ "$SEC_RC" -ne 0 ]; then problem "source zip contains secrets or forbidden paths; removed"; rm -f "$ZIP"; SECRETS_NOTE="FAIL: $(echo "$SECRETS_OUT" | head -3 | tr '\n' ' ')"; ZIP_NOTE="REMOVED (secret scan failed)"
  else SECRETS_NOTE="PASS ($(echo "$SECRETS_OUT" | head -1))"; ZIP_NOTE="$(basename "$ZIP"), $(stat -c %s "$ZIP") bytes, git archive of $(git -C "$ROOT" rev-parse --short=12 HEAD)$( if [ "$DIRTY_NOW" != 0 ]; then echo "; $DIRTY_NOW uncommitted paths are NOT in it"; fi)"; fi
  # ---------------------------------------------------------------- git bundle
  rm -f "$BUNDLE"
  if git -C "$ROOT" bundle create "$BUNDLE" --all >"$LOGDIR/bundle.log" 2>&1 && git -C "$ROOT" bundle verify "$BUNDLE" >>"$LOGDIR/bundle.log" 2>&1; then
    BUNDLE_NOTE="$(basename "$BUNDLE"), $(stat -c %s "$BUNDLE") bytes, verified; contains COMMITTED history only"
  else BUNDLE_NOTE="FAILED (see $LOGDIR/bundle.log)"; problem "git bundle failed"; fi
  # ---------------------------------------------------------------- PDFs of the canonical docs (docs/ is owned by other teams: copy, never edit)
  for d in MASTERFILE CHANGELOG; do
    md="$ROOT/docs/$d.md"; pdf="$ROOT/docs/$d.pdf"
    if [ -f "$pdf" ] && [ ! "$md" -nt "$pdf" ]; then cp -f "$pdf" "$DEST/$d.pdf"
    elif [ -f "$md" ] && pandoc "$md" -o "$LOGDIR/$d.html" --standalone --metadata title="$d" >/dev/null 2>&1 && wkhtmltopdf -q --enable-local-file-access "$LOGDIR/$d.html" "$DEST/$d.pdf" >/dev/null 2>&1; then
      echo "WARN: docs/$d.pdf is older than docs/$d.md; regenerated $d.pdf into the release folder only (ask Team F to refresh docs/)"; echo "WARN docs/$d.pdf stale" >>"$LOGDIR/package.warnings"
    else problem "docs/$d.pdf missing or stale and could not be regenerated"; fi
  done
fi

# ------------------------------------------------------------------ report
md_esc() { sed 's/|/\\|/g'; }
APK_LIST=(); [ -f "$LOGDIR/apks.txt" ] && mapfile -t APK_LIST <"$LOGDIR/apks.txt"
ART_TABLE=""
for a in "${APK_LIST[@]:-}"; do [ -f "$a" ] || continue
  ART_TABLE+="| $(basename "$a") | $(stat -c %s "$a") | $(sha256sum "$a" | cut -d' ' -f1) |"$'\n'; done
for f in "$MAPPING" "$ZIP" "$BUNDLE"; do [ -f "$f" ] && ART_TABLE+="| $(basename "$f") | $(stat -c %s "$f") | $(sha256sum "$f" | cut -d' ' -f1) |"$'\n'; done
STEP_TABLE="$(awk -F'\t' '{printf "| %s | %s | %ss | `%s` |\n",$1,($2==0?"ok":"FAIL rc="$2),$3,$4}' "$LOGDIR/steps.tsv")"
GATES="$( [ -s "$LOGDIR/gates.txt" ] && sed 's/^/    /' "$LOGDIR/gates.txt" || echo "    (none recorded)")"
PRE="$(sed 's/^/    /' "$LOGDIR/preconditions.txt")"
VSUM=""; [ -f "$LOGDIR/verify.log" ] && VSUM="$(grep -E '^(PASS|FAIL|WARN|INFO) +\[|^(PASS|FAIL|WARN|INFO) ' "$LOGDIR/verify.log" | cut -c1-400 | sed 's/^/    /')"
VFW="$( [ -f "$LOGDIR/verify.log" ] && grep -E '^(FAIL|WARN)' "$LOGDIR/verify.log" | cut -c1-400 | sed 's/^/- /' || echo '- verification did not run')"
NEWP="$( [ -f "$LOGDIR/verify.log" ] && grep -E 'NEW PERMISSION' "$LOGDIR/verify.log" | cut -c1-300 | sed 's/^[A-Z]* *//; s/^/- /' | sort -u || true)"
SIZES="$( [ -f "$LOGDIR/verify.log" ] && grep -E '\] size ' "$LOGDIR/verify.log" | cut -c1-300 | sed 's/^[A-Z]* *//; s/^/- /' || true)"
ALIGN="$( [ -f "$LOGDIR/verify.log" ] && grep -E 'zipalign|PT_LOAD|ELF' "$LOGDIR/verify.log" | cut -c1-300 | sed 's/^[A-Z]* *//; s/^/- /' || true)"
SIGN="$( [ -f "$LOGDIR/verify.log" ] && grep -E 'apksigner verify|pinned release' "$LOGDIR/verify.log" | cut -c1-300 | sed 's/^[A-Z]* *//; s/^/- /' || true)"
SIGN_FP_LINE="NOT CONFIRMED"; [ -n "${SIGNING_FP:-}" ] && SIGN_FP_LINE="match (${SIGNING_FP:0:8}...${SIGNING_FP: -8})"
COMMIT_LINE="commit \`${GIT_HEAD:-?}\` on ${GIT_BRANCH:-?}"; [ "${GIT_DIRTY_FILES:-0}" != 0 ] && COMMIT_LINE="DIRTY TREE: ${GIT_DIRTY_FILES} changed/untracked paths on top of commit \`${GIT_HEAD:-?}\` (${GIT_BRANCH:-?}); working-tree fingerprint \`${TREE_FINGERPRINT:-?}\`"
{
cat <<MD
# Bronx CurbWatch build report: ${LABEL}

$( [ "$PREFLIGHT" = 1 ] && echo "**PRE-FLIGHT build. Not a release. Artifacts are labelled PREFLIGHT and must not be distributed.**" )

- Result: **${RESULT:-unknown}**
- Requested: version \`${VERSION}\`, build number \`${BUILD}\` (split APK versionCode = build + ABI offset: armeabi-v7a 1000, arm64-v8a 2000, x86_64 4000)
- Started (UTC): ${STARTED_UTC:-?}; total duration ${DURATION_S:-?} s
- Source: ${COMMIT_LINE}
- Build host: $(uname -srm); machine-built in the sandbox, not on the owner's computer
$( [ "${STANDALONE:-0}" = 1 ] && echo '- Packaged standalone (package.sh without a build_release.sh run): the build commands, test counts and gate results were NOT recorded for this label; verification below was run on the final APK files.' )

## Tool versions
| Tool | Version |
|---|---|
| Flutter | ${FLUTTER:-?} |
| Dart | ${DART:-?} |
| Gradle (wrapper) | ${GRADLE:-?} |
| Android Gradle Plugin | ${AGP:-?} |
| Kotlin Gradle plugin | ${KOTLIN:-?} |
| JDK | ${JDK:-?} |
| Android build-tools (apksigner, aapt2, zipalign) | ${BUILD_TOOLS:-?} |
| Python (backend tests, inspection) | ${PYTHON:-?} |

## Commands run (in order; secrets never appear)
| Step | Result | Time | Command |
|---|---|---|---|
${STEP_TABLE}

Dart defines: CURBWATCH_API set = **${DEFINE_API_SET:-?}**; CURBWATCH_MANIFEST_PUBKEY set = **${DEFINE_PUBKEY_SET:-?}** (when not set, manifest signature verification is OFF in this APK).

## Preconditions
\`\`\`
${PRE}
\`\`\`

## Gates and tests
- Flutter tests passed: **${FLUTTER_TESTS_PASSED:-?}** (failed: ${FLUTTER_TESTS_FAILED:-0}); backend pytest: **${PYTEST_RESULT:-?}**
- H countersigns on the board when this ran: ${H_SIGNED_TEAMS:-none}; BLOCKED without countersign: ${OPEN_BLOCKED:-none}
- tools/verify_all.sh result lines ($( [ "$PREFLIGHT" = 1 ] && echo "--quick only, because this is a preflight" || echo full )):
\`\`\`
${GATES}
\`\`\`

## Signing
- Pinned release certificate SHA-256 (tools/signing/release-cert.sha256) vs keystore: ${SIGN_FP_LINE}
${SIGN}

## Artifacts
| File | Bytes | SHA-256 |
|---|---|---|
${ART_TABLE}
- Project zip: ${ZIP_NOTE}. Secret scan of the zip: ${SECRETS_NOTE}
- Git bundle: ${BUNDLE_NOTE}

## Size per ABI (vs previous release)
${SIZES:-- none}

## New permissions vs previous release
${NEWP:-- none}

## 16 KB page-size alignment
${ALIGN:-- not run}

## Verification findings (FAIL and WARN lines)
${VFW}

<details><summary>All verification lines</summary>

\`\`\`
${VSUM}
\`\`\`
</details>

## Verified vs NOT verified
Verified by tooling in this run (see lines above): signature validity and pinned certificate, versionCode/versionName/package id, minSdk/targetSdk, ABI contents, permission set and diff, exported-component audit, debuggable/allowBackup/cleartext/testOnly flags, R8 mapping presence and kept classes in dex, Dart entry-point strings in libapp.so, bundled seed DB (identity with repo asset, tables, row counts, integrity), kept resources, zip and ELF 16 KB alignment, size deltas, secret scan of the project zip.

**NOT verified (cannot be from this sandbox):** installation or launch on any device or emulator; runtime behaviour of motion detection, plate-watch WorkManager jobs, notifications, Android Auto, TalkBack, haptics, TTS; that the app can reach any backend (none is deployed); Play Protect or OEM install prompts; behaviour on Android 15+ 16 KB-page devices (only alignment is checked, not execution); iOS (never built). Unit tests and static checks are not device tests.
MD
} >"$REPORT"
# PDF companion (project rule: every document deliverable ships with a PDF)
if bash "$ROOT/tools/audit/pdf/deck_pdf.sh" "$REPORT" "$DEST/BUILD_REPORT-$LABEL.pdf" "Build" "Report" "What was built, how it was checked, and what is still unproven" "Signed|Reproducible|Honest" "$LABEL" "$(sha256sum "$REPORT" | cut -c1-12)" "BUILD_REPORT" >/dev/null 2>&1; then echo "report: $REPORT (+ .pdf)"; else echo "report: $REPORT (PDF generation failed: pandoc/wkhtmltopdf)"; fi


# ------------------------------------------------------------------ README.txt, checksums
if [ "$REPORT_ONLY" = 0 ]; then
  CL_TOP="$(grep -m1 '^## ' "$ROOT/docs/CHANGELOG.md" | cut -c1-220 || true)"
  LANGS="$(sed -n 's/.*resourceConfigurations += \[\(.*\)\].*/\1/p' "$ROOT/mobile/android/app/build.gradle" | tr -d '" ' )"
  PIN="$(grep -v '^#' "$ROOT/tools/signing/release-cert.sha256" | tr -d ': \n\r' | tr 'a-f' 'A-F')"
  PINSHORT="$(echo "$PIN" | sed -E 's/(..)/\1:/g; s/:$//' | awk -F: '{print $1":"$2":"$3":"$4":...:"$(NF-2)":"$(NF-1)":"$NF}')"
  VRES="$( [ -f "$LOGDIR/verify.log" ] && grep -m1 '^RESULT' "$LOGDIR/verify.log" || echo 'RESULT: not run')"
  WJ="$(sha256sum "$ROOT/mobile/android/gradle/wrapper/gradle-wrapper.jar" 2>/dev/null | cut -c1-16 || true)"
  {
    echo "Bronx CurbWatch $LABEL (build $BUILD) - install guide"
    [ "$PREFLIGHT" = 1 ] && echo "*** PRE-FLIGHT BUILD: not a release, do not distribute ***"
    echo "Phone (most Android): bronx-curbwatch-$LABEL-arm64-v8a.apk. Older 32-bit: armeabi-v7a. Emulator: x86_64."
    echo "Install: open the APK, allow \"install unknown apps\" for your browser/files app when asked."
    echo "Signed with the release key pinned in tools/signing/release-cert.sha256 (cert SHA-256 $PINSHORT). A sandbox-generated key: not a Play upload key."
    echo "Verification of the APKs (tools/release/verify_build.sh): ${VRES#RESULT: }. Not device-tested (see BUILD_REPORT-$LABEL.pdf, 'NOT verified')."
    echo "Languages packaged: ${LANGS:-unknown}. Changelog top entry: ${CL_TOP#\#\# }. Read CHANGELOG.pdf (Not verified section) before relying on any alert."
    echo
    echo "Check your download:  sha256sum -c SHA256SUMS.txt"
    echo "Crash traces: de-obfuscate with bronx-curbwatch-$LABEL-mapping.txt (R8 mapping of exactly these APKs). Keep it for as long as the release is in use."
    echo "Source: bronx-curbwatch-$LABEL-source.zip = git archive of commit ${GIT_HEAD:-?}; bronx-curbwatch-$LABEL.bundle = full git history (git clone <bundle>)."
    echo "Rebuild: unzip the source, add mobile/android/key.properties (never shipped), run tools/release/build_release.sh. gradle-wrapper.jar (sha256 ${WJ:-n/a}...) is the public Gradle wrapper."
  } >"$DEST/README.txt"
fi
# ------------------------------------------------------------------ checksums
if [ "$REPORT_ONLY" = 0 ]; then
  ( cd "$DEST"
    FILES=(); for f in *.apk "$(basename "$MAPPING")" "$(basename "$ZIP")" "$(basename "$BUNDLE")" "BUILD_REPORT-$LABEL.md" "BUILD_REPORT-$LABEL.pdf" MASTERFILE.pdf CHANGELOG.pdf README.txt; do [ -f "$f" ] && FILES+=("$f"); done
    sha256sum "${FILES[@]}" >SHA256SUMS.txt && sha256sum -c SHA256SUMS.txt >/dev/null && echo "checksums: $DEST/SHA256SUMS.txt (${#FILES[@]} files, self-check ok)" )
fi
[ -f "$LOGDIR/package.warnings" ] && echo "package warnings: $(tr '\n' ';' <"$LOGDIR/package.warnings")"
if [ -f "$LOGDIR/package.problems" ]; then
  echo "PACKAGE RESULT: PROBLEMS: $(tr '\n' ';' <"$LOGDIR/package.problems")"
  [ "$ALLOW_FAIL" = 1 ] && exit 0 || exit 1
fi
echo "PACKAGE RESULT: OK -> $DEST"
