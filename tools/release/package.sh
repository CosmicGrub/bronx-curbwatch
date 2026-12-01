#!/usr/bin/env bash
# Team R: package the artifacts of one build_release.sh run and write BUILD_REPORT-<label>.md (+ PDF).
# Usage: tools/release/package.sh --label L --version X.Y.Z --build N [--out DIR] [--preflight] [--universal] [--report-only]
# Reads the run state that build_release.sh left in <out>/logs/<label>/ (meta.env, steps.tsv, verify.log, gates.txt).
# Produces in <out>: project zip (no secrets), git bundle, SHA256SUMS, BUILD_REPORT. Existing plain-named files from an
# earlier release are moved to <out>/previous/ (never deleted). Never prints secrets.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="/home/claude/out"; LABEL=""; VERSION=""; BUILD=""; PREFLIGHT=0; UNIVERSAL=0; REPORT_ONLY=0
while [ $# -gt 0 ]; do case "$1" in
  --label) LABEL="$2"; shift 2;; --version) VERSION="$2"; shift 2;; --build) BUILD="$2"; shift 2;; --out) OUT="$2"; shift 2;;
  --preflight) PREFLIGHT=1; shift;; --universal) UNIVERSAL=1; shift;; --report-only) REPORT_ONLY=1; shift;;
  *) echo "unknown arg $1" >&2; exit 2;; esac; done
[ -n "$LABEL" ] && [ -n "$VERSION" ] && [ -n "$BUILD" ] || { sed -n '2,5p' "$0"; exit 2; }
LOGDIR="$OUT/logs/$LABEL"; [ -f "$LOGDIR/meta.env" ] || { echo "no run state in $LOGDIR (run build_release.sh first)"; exit 2; }
# shellcheck disable=SC1090
source "$LOGDIR/meta.env"
SFX=""; [ "$PREFLIGHT" = 1 ] && SFX="-PREFLIGHT"
ZIP="$OUT/bronx-curbwatch-project$SFX.zip"; BUNDLE="$OUT/bronx-curbwatch$SFX.bundle"; SUMS="$OUT/SHA256SUMS$SFX.txt"
REPORT="$OUT/BUILD_REPORT-$LABEL.md"
mkdir -p "$OUT/previous"
archive_old() { [ -f "$1" ] && [ "$PREFLIGHT" = 0 ] && mv -n "$1" "$OUT/previous/$(basename "$1").$(date -u -r "$1" +%Y%m%dT%H%M%S)" || true; }
ZIP_NOTE="not built (--report-only)"; BUNDLE_NOTE="not built (--report-only)"; SECRETS_NOTE="n/a"

if [ "$REPORT_ONLY" = 0 ]; then
  # ---------------------------------------------------------------- project zip
  archive_old "$ZIP"; archive_old "$BUNDLE"; archive_old "$SUMS"
  echo "--- project zip (working tree incl. uncommitted files; no secrets/build outputs)"
  KP="$ROOT/mobile/android/key.properties"
  python3 -I - "$ROOT" "$ZIP" "$KP" <<'PY'
import os, re, subprocess, sys, zipfile
root, dest, kp = sys.argv[1:4]
EXC_PATH = re.compile(r"(^|/)(key\.properties|local\.properties|\.dart_tool|\.gradle|build|__pycache__|\.pytest_cache|node_modules|\.venv|venv|out|\.idea)(/|$)"
                      r"|\.(jks|keystore|p12|pfx|pyc|iml)$|(^|/)\.env($|\.)|(^|/)\.git(/|$)")
files = subprocess.run(["git", "-C", root, "ls-files", "-co", "--exclude-standard", "-z"], capture_output=True, check=True).stdout.split(b"\0")
names = sorted(f.decode() for f in files if f)
# the Gradle wrapper jar is git-ignored but is a public build tool: ship it so ./gradlew works from the zip
extra = ["mobile/android/gradle/wrapper/gradle-wrapper.jar"]
for e in extra:
    if os.path.isfile(os.path.join(root, e)) and e not in names:
        names.append(e)
n = skipped = 0
with zipfile.ZipFile(dest, "w", zipfile.ZIP_DEFLATED, compresslevel=6) as z:
    for rel in names:
        p = os.path.join(root, rel)
        if EXC_PATH.search(rel) and not rel.endswith("gradle-wrapper.jar") or not os.path.isfile(p):
            skipped += 1; continue
        z.write(p, "bronx-curbwatch/" + rel); n += 1
print(f"zip: {n} files written, {skipped} excluded/missing -> {os.path.getsize(dest)} bytes")
PY
  # ---- verify the zip holds no secrets: names, then contents (password never printed)
  SECRETS_OUT="$(python3 -I - "$ZIP" "$KP" <<'PY'
import re, sys, zipfile
zp, kp = sys.argv[1:3]
z = zipfile.ZipFile(zp)
bad_names = [n for n in z.namelist() if re.search(r"(^|/)(key\.properties|local\.properties)$|\.(jks|keystore|p12|pfx)$|/(build|\.dart_tool|\.gradle|out)/|__pycache__|\.pyc$|(^|/)\.env", n)]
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
    if d[:4] == b"\xfe\xed\xfe\xed" or d[:4] == b"\xce\xce\xce\xce":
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
  if [ "$SEC_RC" -ne 0 ]; then echo "FAIL: project zip contains secrets or forbidden paths; removing it"; rm -f "$ZIP"; echo "FAIL secrets in zip" >>"$LOGDIR/package.problems"; SECRETS_NOTE="FAIL: $(echo "$SECRETS_OUT" | head -3 | tr '\n' ' ')"; ZIP_NOTE="REMOVED (secret scan failed)"
  else SECRETS_NOTE="PASS ($(echo "$SECRETS_OUT" | head -1))"; ZIP_NOTE="$(basename "$ZIP"), $(stat -c %s "$ZIP") bytes"; fi
  # ---------------------------------------------------------------- git bundle
  if git -C "$ROOT" bundle create "$BUNDLE" --all >"$LOGDIR/bundle.log" 2>&1 && git -C "$ROOT" bundle verify "$BUNDLE" >>"$LOGDIR/bundle.log" 2>&1; then
    BUNDLE_NOTE="$(basename "$BUNDLE"), $(stat -c %s "$BUNDLE") bytes, verified; contains COMMITTED history only"
  else BUNDLE_NOTE="FAILED (see $LOGDIR/bundle.log)"; echo "FAIL bundle" >>"$LOGDIR/package.problems"; fi
fi

# ------------------------------------------------------------------ report
md_esc() { sed 's/|/\\|/g'; }
APK_LIST=(); [ -f "$LOGDIR/apks.txt" ] && mapfile -t APK_LIST <"$LOGDIR/apks.txt"
ART_TABLE=""
for a in "${APK_LIST[@]:-}"; do [ -f "$a" ] || continue
  ART_TABLE+="| $(basename "$a") | $(stat -c %s "$a") | $(sha256sum "$a" | cut -d' ' -f1) |"$'\n'; done
for f in "$OUT/BronxCurbWatch-$LABEL-mapping.txt" "$ZIP" "$BUNDLE"; do [ -f "$f" ] && ART_TABLE+="| $(basename "$f") | $(stat -c %s "$f") | $(sha256sum "$f" | cut -d' ' -f1) |"$'\n'; done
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
if pandoc "$REPORT" -o "$LOGDIR/report.html" --standalone --metadata title="Bronx CurbWatch build report $LABEL" >/dev/null 2>&1 && \
   wkhtmltopdf -q --enable-local-file-access "$LOGDIR/report.html" "$OUT/BUILD_REPORT-$LABEL.pdf" >/dev/null 2>&1; then echo "report: $REPORT (+ .pdf)"; else echo "report: $REPORT (PDF generation failed: pandoc/wkhtmltopdf)"; fi

# ------------------------------------------------------------------ checksums
if [ "$REPORT_ONLY" = 0 ]; then
  ( cd "$OUT"
    FILES=()
    for a in "${APK_LIST[@]:-}"; do [ -f "$a" ] && FILES+=("$(basename "$a")"); done
    for f in "BronxCurbWatch-$LABEL-mapping.txt" "$(basename "$ZIP")" "$(basename "$BUNDLE")" "BUILD_REPORT-$LABEL.md" "BUILD_REPORT-$LABEL.pdf" MASTERFILE.pdf CHANGELOG.pdf; do [ -f "$f" ] && FILES+=("$f"); done
    sha256sum "${FILES[@]}" >"$(basename "$SUMS")" && sha256sum -c "$(basename "$SUMS")" >/dev/null && echo "checksums: $SUMS (${#FILES[@]} files, self-check ok)" )
fi
[ ! -f "$LOGDIR/package.problems" ]
