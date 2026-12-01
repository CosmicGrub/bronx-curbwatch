#!/usr/bin/env bash
# Team H gate runner. Usage: tools/verify_all.sh [--quick|--ci]
#   --quick  skips analyze/test/pytest, runs the static gates only (~2 s)
#   --ci     = --quick, for the `gates` job in .github/workflows/build.yml (analyze/test run in their own CI jobs); requires a
#            full clone (fetch-depth: 0) so the history secret scan sees every commit
# No network except `flutter pub get` when .dart_tool is missing. Exit non-zero on any FAIL.
# SDK locations are overridable so the same script runs on a CI runner: FLUTTER_HOME (default /opt/sdk/flutter, used only if
# the directory exists), PUB_CACHE (default /opt/sdk/pubcache if it exists), ANDROID_HOME (default /opt/android/sdk if it exists).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
[[ -d "${FLUTTER_HOME:-/opt/sdk/flutter}/bin" ]] && export PATH="${FLUTTER_HOME:-/opt/sdk/flutter}/bin:$PATH"
[[ -z "${PUB_CACHE:-}" && -d /opt/sdk/pubcache ]] && export PUB_CACHE=/opt/sdk/pubcache
[[ -z "${ANDROID_HOME:-}" && -d /opt/android/sdk ]] && export ANDROID_HOME=/opt/android/sdk
QUICK=0; CI_MODE=0
case "${1:-}" in
  "") ;;
  --quick) QUICK=1 ;;
  --ci) QUICK=1; CI_MODE=1 ;;
  *) echo "usage: $0 [--quick|--ci]" >&2; exit 2 ;;
esac
FAILS=0; SUMMARY=()
pass() { echo "PASS  $1${2:+  ($2)}"; SUMMARY+=("PASS $1 ${2:-}"); }
fail() { echo "FAIL  $1${2:+  ($2)}"; SUMMARY+=("FAIL $1 ${2:-}"); FAILS=$((FAILS+1)); }
show() { sed 's/^/        /' | head -"${1:-15}"; }

EXC_HOSTS="tools/audit/host_exceptions.txt"

# ---------------------------------------------------------------- 1. dart analyze
if [[ $QUICK -eq 0 ]]; then
  [[ -d mobile/.dart_tool ]] || (cd mobile && flutter pub get >/dev/null 2>&1) || true
  # Team L: l10n Dart is generated from the ARB files and git-ignored; regenerate so analyze/test see current text
  if [[ -f mobile/l10n.yaml ]]; then
    if gl=$(cd mobile && flutter gen-l10n 2>&1); then pass "flutter gen-l10n" "ARB -> AppLocalizations"; else fail "flutter gen-l10n" "ICU or ARB error"; echo "$gl" | grep -vE "root|strongly|^\s+/$" | show 12; fi
  fi
  if out=$(cd mobile && flutter analyze 2>&1); then
    if grep -q "No issues found" <<<"$out"; then pass "flutter analyze" "no issues"; else fail "flutter analyze" "unexpected output"; echo "$out" | show; fi
  else fail "flutter analyze" "issues found"; echo "$out" | grep -E "^\s+(error|warning|info)" | show 20; fi

  # ------------------------------------------------------------ 2. dart tests
  if out=$(cd mobile && flutter test --reporter expanded 2>&1); then
    n=$(grep -oE '\+[0-9]+' <<<"$out" | tail -1 | tr -d +)
    if grep -q "All tests passed" <<<"$out"; then pass "flutter test" "${n:-?} tests"; else fail "flutter test" "no 'All tests passed'"; fi
  else n=$(grep -oE '\+[0-9]+' <<<"$out" | tail -1); fail "flutter test" "failing (passed so far: ${n:-?})"; echo "$out" | grep -E "\[E\]|Some tests failed" | show 15; fi

  # ------------------------------------------------------------ 3. backend pytest
  if out=$(cd backend && python3 -m pytest -q tests 2>&1); then
    pass "backend pytest" "$(grep -oE '[0-9]+ passed' <<<"$out" | tail -1)"
  else fail "backend pytest" "$(grep -oE '[0-9]+ (failed|error)[a-z]*' <<<"$out" | tr '\n' ' ')"; echo "$out" | tail -15 | show 15; fi
else
  echo "SKIP  analyze / test / pytest (--quick)"
fi

# ---------------------------------------------------------------- 4. secrets scan (tree incl. untracked, then all history)
SECRET_RE='-----BEGIN ([A-Z]+ )?PRIVATE KEY-----|ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|gh[ousr]_[A-Za-z0-9]{30,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{35}|xox[abp]-[0-9A-Za-z-]{10,}'
PW_RE='(password|passwd|secret|token)[A-Za-z_]*[[:space:]]*[=:][[:space:]]*["'"'"'][^"'"'"'$ {]{4,}["'"'"']'
TREE_EXCL=(--exclude-dir=.git --exclude-dir=.dart_tool --exclude-dir=build --exclude-dir=__pycache__ --exclude-dir=.pytest_cache --exclude-dir=pubspec.lock --exclude=*.pdf --exclude=*.png --exclude=*.jar --exclude=*.lock --exclude=*.sqlite --exclude=*.db)
hits=$(grep -rInE "$SECRET_RE" "${TREE_EXCL[@]}" . 2>/dev/null | grep -v 'tools/verify_all.sh' || true)
# literals: allow keystoreProperties lookups, docs prose, test fixtures named fake/dummy/example
pw=$(grep -rInE "$PW_RE" "${TREE_EXCL[@]}" --include=*.dart --include=*.kt --include=*.gradle --include=*.py --include=*.yml --include=*.yaml --include=*.toml --include=*.properties --include=*.json --include=*.sh . 2>/dev/null \
      | grep -vE 'keystoreProperties|tools/verify_all.sh|fake|dummy|example|placeholder|test_|_test\.dart|conftest|_secretKey|[A-Za-z]Key *=' || true)
files=$(find . \( -path ./.git -o -name .dart_tool -o -name build \) -prune -o -type f \( -name 'key.properties' -o -name '*.jks' -o -name '*.keystore' -o -name '*.p12' -o -name '*.pem' -o -name '.env' -o -name 'google-services.json' -o -name 'id_rsa*' \) -print 2>/dev/null || true)
# files present on disk are fine ONLY if git-ignored (the real signing key.properties lives here by design)
files=$(for f in $files; do git check-ignore -q "$f" || echo "$f (not git-ignored)"; done)
hist=""
if git rev-parse --git-dir >/dev/null 2>&1 && [[ -n "$(git rev-list --all 2>/dev/null | head -1)" ]]; then
  hist=$(git rev-list --all | xargs -r git grep -InE "$SECRET_RE" 2>/dev/null | grep -v 'tools/verify_all.sh' || true)
  histpw=$(git rev-list --all | xargs -r git grep -InE "$PW_RE" -- '*.dart' '*.kt' '*.gradle' '*.py' '*.yml' '*.properties' '*.json' 2>/dev/null | grep -vE 'keystoreProperties|fake|dummy|example|placeholder|test_|_test\.dart|_secretKey' || true)
  histfiles=$(git log --all --name-only --format= 2>/dev/null | grep -iE '(^|/)(key\.properties|.*\.jks|.*\.keystore|.*\.p12|\.env)$' | sort -u || true)
  hist="$hist$histpw$histfiles"
fi
if [[ -z "$hits$pw$files$hist" ]]; then pass "secrets scan" "tree + $(git rev-list --all 2>/dev/null | wc -l | tr -d ' ') commits clean"
else fail "secrets scan"; printf '%s\n%s\n%s\n%s\n' "$hits" "$pw" "$files" "$hist" | grep -v '^$' | cut -c1-200 | show 8; fi

# ---------------------------------------------------------------- 5. forbidden hosts (mobile/lib, backend)
ALLOW='data\.cityofnewyork\.us|geosearch\.planninglabs\.nyc|portal\.311\.nyc\.gov|spothero\.com|parkwhiz\.com|parknycapp\.com|play\.google\.com|apps\.apple\.com|github\.com|localhost|127\.0\.0\.1|10\.0\.2\.2|0\.0\.0\.0'
excl_re='^$'; [[ -f $EXC_HOSTS ]] && excl_re=$(grep -vE '^\s*(#|$)' "$EXC_HOSTS" | cut -d' ' -f1 | sed 's/\./\\./g' | paste -sd'|' -)
[[ -z "$excl_re" ]] && excl_re='^$'
# (a) full URLs  (b) Uri.https('host'...)  (c) host constants
urls=$(grep -rnoE "https?://[A-Za-z0-9._-]+" mobile/lib backend --include=*.dart --include=*.py --include=*.toml --include=*.yaml --include=*.yml --include=Dockerfile --include=*.sh --include=*.kt 2>/dev/null \
        | grep -vE '/tests/|example\.(com|org)|\.example|schemas?\.|www\.w3\.org|json-schema|pypi\.org|python\.org' || true)
urihosts=$(grep -rnoE "Uri\.https?\(\s*'[^']+'" mobile/lib | sed -E "s/.*'([^']+)'/\1/" || true)
hostconst=$(grep -rnE "(host|Host|HOST)[A-Za-z]* *= *'[a-z0-9.-]+\.[a-z]{2,}'" mobile/lib | grep -oE "'[a-z0-9.-]+\.[a-z]{2,}'" | tr -d "'" || true)
bad=""
while IFS= read -r l; do [[ -z "$l" ]] && continue
  h=$(sed -E 's#^.*://##' <<<"$l"); h="${h##*:}"
  [[ "$l" == *"://"* ]] || h="$l"
  [[ "$h" =~ [A-Za-z0-9] ]] || continue
  grep -qE "^($ALLOW)$|(^|\.)($ALLOW)$" <<<"$h" && continue
  grep -qE "(^|\.)($excl_re)$" <<<"$h" && continue
  bad+="$l"$'\n'
done <<<"$urls"$'\n'"$urihosts"$'\n'"$hostconst"
if [[ -z "${bad//$'\n'/}" ]]; then pass "forbidden hosts" "only allowlist$( [[ -f $EXC_HOSTS ]] && echo " + $(grep -vcE '^\s*(#|$)' $EXC_HOSTS) documented exception(s)")"
else fail "forbidden hosts"; echo "$bad" | sort -u | show 15; fi

# ---------------------------------------------------------------- 6. privacy greps
priv=""
# plate must not appear in any body/query sent to the CurbWatch API (curbwatch_api.dart)
p1=$(grep -niE "plate|licen[sc]e" mobile/lib/core/sync/curbwatch_api.dart | grep -vE '^\s*[0-9]+:\s*(//|\*)' | grep -vE '^[0-9]+:\s*///' || true)
[[ -n "$p1" ]] && priv+="plate in curbwatch_api.dart:"$'\n'"$p1"$'\n'
# plate never in CrashLog / debugPrint / print / developer.log lines (also catches multi-line via -A2)
p2=$(grep -rnE -A2 "CrashLog\.record|debugPrint|[^a-zA-Z]print\(|developer\.log" mobile/lib | grep -iE "plate[A-Za-z]*\b" | grep -vE "_snack\(|recordError|plate lookup|plate watch|plate_watch|plateWatch|'plate watch'|PlateWatch|lookup \\$\{?o\.name|plate watch notification" || true)
[[ -n "$p2" ]] && priv+="plate near log call:"$'\n'"$p2"$'\n'
# raw GPS in log calls
p3=$(grep -rnE "(CrashLog\.record|debugPrint)\(.*(\blat\b|\blng\b|latitude|longitude|position)" mobile/lib || true)
[[ -n "$p3" ]] && priv+="coordinates in log call:"$'\n'"$p3"$'\n'
# plate sent only by nyc_open_data.dart: any other file doing an http call that mentions plate
p4=""
for f in $(grep -rlE "http\.|_http\.|Client\(\)" mobile/lib --include=*.dart); do
  case "$f" in */nyc_open_data.dart|*/curbwatch_api.dart|*/geosearch.dart|*/main_web.dart) continue;; esac
  grep -qiE "plate" "$f" && p4+="$f makes http calls and mentions plate"$'\n'
done
[[ -n "$p4" ]] && priv+="$p4"
# geosearch query must carry only the typed text, never plate/profile/session
p5=$(grep -niE "plate|profile|session|vault" mobile/lib/core/sync/geosearch.dart | grep -vE '^[0-9]+:\s*//' || true)
[[ -n "$p5" ]] && priv+="geosearch.dart mentions plate/profile/session:"$'\n'"$p5"$'\n'
# plate_watch must not write raw exception text to CrashLog: http ClientException.toString() embeds the request URI, which contains plate=...
p7=$(grep -nE "CrashLog\.record\([^)]*\\\$\{?e\b" mobile/lib/core/sync/plate_watch.dart | grep -vE "scrub|redact|runtimeType|enable failed|disable failed" || true)
[[ -n "$p7" ]] && priv+="plate_watch.dart logs raw exception text (ClientException embeds the plate URL):"$'\n'"$p7"$'\n'
# backend must not persist/accept plates
p6=$(grep -nE "plate" backend/api/main.py | grep -viE "^\s*[0-9]+:\s*#|\"\"\"" || true)
[[ -n "$p6" ]] && priv+="backend/api/main.py mentions plate (review):"$'\n'"$p6"$'\n'
if [[ -z "$priv" ]]; then pass "privacy greps" "plate/coords never in API bodies or logs"; else fail "privacy greps"; echo "$priv" | cut -c1-160 | show 12; fi

# ---------------------------------------------------------------- 7. Localisation gate (Team L; replaces the old English-only gate)
# English stays the source of truth (mobile/lib/l10n/app_en.arb). Non-Latin text is allowed ONLY in:
#   mobile/lib/l10n/*.arb                                   (translations)
#   mobile/lib/l10n/app_localizations*.dart                 (generated by `flutter gen-l10n`, git-ignored, never committed)
#   mobile/android/app/src/main/res/values-*/strings.xml    (Android Auto, widget and manifest strings)
# Everywhere else (Dart, Kotlin, layouts, manifest, default values/) any non-Latin letter still fails.
nl=$(python3 -I - <<'PY'
import pathlib, unicodedata, re
roots = ["mobile/lib", "mobile/android/app/src/main", "mobile/ios/Runner"]
allowed = [re.compile(r"^mobile/lib/l10n/app_[A-Za-z_]+\.arb$"),
           re.compile(r"^mobile/lib/l10n/app_localizations[A-Za-z_]*\.dart$"),
           re.compile(r"^mobile/android/app/src/main/res/values-(?!night)[A-Za-z0-9+\-]+/strings\.xml$")]
bad = []
for r in roots:
    for p in pathlib.Path(r).rglob("*"):
        if not p.is_file() or p.suffix not in {".dart", ".kt", ".xml", ".plist", ".strings", ".arb", ".java", ".json"}: continue
        if p.name in {"GeneratedPluginRegistrant.java"}: continue
        if any(a.match(p.as_posix()) for a in allowed): continue
        for n, line in enumerate(p.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            for ch in line:
                if ord(ch) < 128: continue
                name = unicodedata.name(ch, "?")
                cat = unicodedata.category(ch)
                if cat.startswith("L") and not (name.startswith("LATIN")):
                    bad.append(f"{p}:{n}: non-Latin letter U+{ord(ch):04X} {name} (allowed only in l10n/*.arb and res/values-*/strings.xml)"); break
                if cat.startswith("L") and ord(ch) > 0x24F:
                    bad.append(f"{p}:{n}: letter outside Latin ranges U+{ord(ch):04X}"); break
print("\n".join(bad[:30]))
PY
)
# Locale literals belong in the locale registry and app bootstrap only; UI code must use AppLocalizations / Localizations.
loc=$(grep -rnE "Locale(\.fromSubtags)?\(" mobile/lib --include=*.dart 2>/dev/null | grep -vE "^mobile/lib/(l10n/|core/l10n/|core/app_bootstrap\.dart)" | grep -vE "Locale\('en'" || true)
# translations only where the tooling expects them; generated Dart must not be tracked
locfiles=$(find mobile -name '*.arb' -not -path 'mobile/lib/l10n/*' -not -path '*/build/*' -not -path '*/.dart_tool/*' 2>/dev/null || true)
gen_tracked=$(git ls-files 2>/dev/null | grep -E '^mobile/lib/l10n/app_localizations.*\.dart$' || true)
[[ -n "$gen_tracked" ]] && locfiles+=$'\n'"generated l10n Dart is tracked (git-ignore mobile/lib/l10n/app_localizations*.dart): $gen_tracked"
# every shipped Android locale folder must be allowed by resourceConfigurations (else the translation is silently stripped)
rc=$(python3 -I - <<'PY'
import pathlib, re
g = pathlib.Path("mobile/android/app/build.gradle").read_text()
m = re.search(r'resourceConfigurations\s*\+?=\s*\[([^\]]*)\]', g)
cfg = set(re.findall(r'"([^"]+)"', m.group(1))) if m else set()
miss = []
for d in sorted(pathlib.Path("mobile/android/app/src/main/res").glob("values-*")):
    q = d.name[len("values-"):]
    if q.startswith("night") or not (d / "strings.xml").exists(): continue
    tag = q
    if cfg and tag not in cfg: miss.append(f"{d.name} is not in resourceConfigurations {sorted(cfg)}")
print("\n".join(miss))
PY
)
# ARB parity (same keys as app_en.arb), ICU syntax, placeholder parity, no empty values, valid JSON, digits, do-not-translate, RTL flagged
i18n_out=$(python3 -I tools/i18n/check_arb.py --quiet 2>&1) && i18n_ok=1 || i18n_ok=0
if [[ -z "$nl$loc$locfiles$rc" && $i18n_ok -eq 1 ]]; then pass "localisation" "$(tail -1 <<<"$i18n_out"); non-Latin text only in l10n/*.arb and res/values-*/strings.xml"
else fail "localisation"; printf '%s\n%s\n%s\n%s\n' "$nl" "$loc" "$locfiles" "$rc" | grep -v '^$' | show 12; [[ $i18n_ok -eq 0 ]] && echo "$i18n_out" | grep -E '^ERROR|^i18n' | show 15; fi

# ---------------------------------------------------------------- 8. canonical docs
docs_bad=""
shopt -s nullglob
for f in docs/*; do
  case "$(basename "$f")" in MASTERFILE.md|MASTERFILE.pdf|CHANGELOG.md|CHANGELOG.pdf|curbwatch-architecture.svg|curbwatch-architecture.pdf|PRIVACY_POLICY.md) ;; *) docs_bad+="unexpected docs file: $f"$'\n';; esac
done
for need in MASTERFILE.md CHANGELOG.md curbwatch-architecture.svg; do [[ -f docs/$need ]] || docs_bad+="missing docs/$need"$'\n'; done
dups=$(find . \( -path ./.git -o -name .dart_tool -o -name build -o -name node_modules \) -prune -o -type f \( -iname 'masterfile*' -o -iname 'changelog*' -o -iname 'curbwatch-architecture*' \) -print | grep -vE '^\./docs/' || true)
[[ -n "$dups" ]] && docs_bad+="duplicate canonical doc outside docs/: $dups"$'\n'
# PDF freshness is checked by CONTENT, not mtime (git checkout resets mtimes): every PDF ends with a visible stamp line carrying src:<sha256 prefix of the
# exact .md> (tools/audit/build_docs_pdf.sh stamps it), and its text must contain the pubspec version.
pubv=$(grep -E '^version:' mobile/pubspec.yaml | head -1 | sed -E 's/version:\s*//; s/\+.*//' | tr -d ' ')
if ! command -v pdfinfo >/dev/null || ! command -v pdftotext >/dev/null; then docs_bad+="pdfinfo/pdftotext missing (apt install poppler-utils): cannot verify PDF content"$'\n'
else
  for pair in MASTERFILE CHANGELOG; do
    pdf=docs/$pair.pdf; md=docs/$pair.md
    [[ -f $pdf ]] || { docs_bad+="missing $pdf"$'\n'; continue; }
    want=$(sha256sum "$md" | cut -c1-12)
    txt=$(pdftotext "$pdf" - 2>/dev/null | sed 's/ﬀ/ff/g' | tr -s '[:space:]' ' ' || true) # PDF fonts may render the hex pair "ff" as one ligature glyph
    got=$(grep -oE 'src:[0-9a-f]{12}' <<<"$txt" | head -1 | cut -d: -f2 || true)
    [[ "$got" == "$want" ]] || docs_bad+="$pdf was not built from the current $pair.md (pdf src:${got:-none}, md src:$want): run tools/audit/build_docs_pdf.sh"$'\n'
    grep -qF "$pubv" <<<"$txt" || docs_bad+="$pdf text does not contain pubspec version $pubv"$'\n'
  done
fi
# no unfinished-text markers in the canonical docs (BOARD gate "no placeholders" was prose until now)
ph=$(grep -nEi '_placeholder|lead to fill|\bTBD\b|\bTODO\b|\bFIXME\b|XXX' docs/MASTERFILE.md docs/CHANGELOG.md README.md 2>/dev/null | grep -viE 'grep|gate' | head -5 || true)
[[ -n "$ph" ]] && docs_bad+="placeholder text in docs:"$'\n'"$ph"$'\n'
shopt -u nullglob
if [[ -z "$docs_bad" ]]; then pass "canonical docs" "MASTERFILE, CHANGELOG, architecture svg; PDFs built from current .md (content hash) and carry version $pubv; no placeholders"; else fail "canonical docs"; echo "$docs_bad" | show 8; fi

# ---------------------------------------------------------------- 9. nothing sensitive staged / tracked / build outputs
trk=$(git ls-files | grep -E '(^|/)(key\.properties|local\.properties|\.env)$|\.jks$|\.keystore$|(^|/)build/|\.dart_tool/|gradle-wrapper\.jar$|\.apk$|\.aab$|__pycache__|\.sqlite$' | grep -v '^mobile/assets/db/' || true)
stg=$(git diff --cached --name-only | grep -E '(^|/)(key\.properties|local\.properties|\.env)$|\.jks$|\.keystore$|(^|/)build/|\.apk$|\.aab$' || true)
unt=$(git status --porcelain --untracked-files=all | grep -E '^\?\? ' | grep -E '(^|/)(key\.properties|\.env)$|\.jks$|\.keystore$|(^|/)build/|\.apk$|\.aab$' || true)
ign=""; for p in mobile/android/key.properties x.jks x.keystore mobile/build/x mobile/android/local.properties .env; do git check-ignore -q "$p" || ign+="$p not git-ignored; "; done
if [[ -z "$trk$stg$unt$ign" ]]; then pass "no secrets/build outputs tracked or staged" "ignore rules cover key.properties, jks, keystore, build/, local.properties, .env"; else fail "tracked/staged sensitive files"; printf '%s\n%s\n%s\n%s\n' "$trk" "$stg" "$unt" "$ign" | grep -v '^$' | show 8; fi

# ---------------------------------------------------------------- 9b. release signing fails closed
sg=""
g=mobile/android/app/build.gradle
grep -q 'allowDebugSigning' "$g" || sg+="build.gradle lacks the allowDebugSigning opt-in guard; "
grep -qE 'exists\(\) *\? *signingConfigs\.release *: *signingConfigs\.debug' "$g" && sg+="silent debug-key fallback present; "
grep -q 'GradleException' "$g" || sg+="no abort when release signing is missing; "
[[ -x tools/signing/verify_apk.sh && -s tools/signing/release-cert.sha256 ]] || sg+="verify_apk.sh or pinned fingerprint missing; "
grep -q 'verify_apk.sh' .github/workflows/build.yml || sg+="CI does not verify the pinned certificate; "
if [[ -z "$sg" ]]; then pass "release signing fails closed" "no silent debug fallback; pinned cert verified in CI"; else fail "release signing guard" "$sg"; fi

# ---------------------------------------------------------------- 10. version agreement: pubspec == CHANGELOG top == kAppVersionName == Masterfile header
# (v0.6.0 shipped with About saying 0.5.0 because only pubspec was bumped; there is no "unreleased" exemption any more)
pv=$(grep -E '^version:' mobile/pubspec.yaml | head -1 | sed -E 's/version:\s*//; s/\+.*//' | tr -d ' ')
ct=$(grep -m1 -E '^## ' docs/CHANGELOG.md || true)
cv=$(grep -oE '[0-9]+\.[0-9]+\.[0-9]+' <<<"$ct" | head -1)
kv=$(grep -E "^const String kAppVersionName *=" mobile/lib/features/settings/settings_registry.dart | grep -oE "'[0-9]+\.[0-9]+\.[0-9]+'" | tr -d "'" || true)
mv=$(grep -m1 -oE '^Version [0-9]+\.[0-9]+\.[0-9]+' docs/MASTERFILE.md | grep -oE '[0-9.]+$' || true)
bn=$(grep -E '^version:' mobile/pubspec.yaml | head -1 | grep -oE '\+[0-9]+' | tr -d + || true)
kb=$(grep -E "^const (int|String) kAppBuildNumber *=" mobile/lib/features/settings/settings_registry.dart | grep -oE "[0-9]+" | tail -1 || true)
vbad=""
[[ -n "$pv" && "$pv" == "$cv" && "$pv" == "$kv" && "$pv" == "$mv" ]] || vbad+="pubspec=$pv CHANGELOG_top=$cv kAppVersionName=$kv Masterfile_header=$mv; "
[[ -z "$kb" || "$bn" == "$kb" ]] || vbad+="pubspec build +$bn vs kAppBuildNumber $kb; "
# What's new standing rule: the newest in-app release note must be this version and build
rn=mobile/lib/core/release/release_notes.dart
rnv=$(grep -m1 -E "^\s*version: '" "$rn" 2>/dev/null | grep -oE "[0-9]+\.[0-9]+\.[0-9]+" || true)
rnb=$(grep -m1 -E "^\s*build: [0-9]+" "$rn" 2>/dev/null | grep -oE "[0-9]+" || true)
[[ "$rnv" == "$pv" && "$rnb" == "$bn" ]] || vbad+="in-app What's new newest entry is $rnv+$rnb, expected $pv+$bn (add a ReleaseNote in $rn); "
if [[ -z "$vbad" ]]; then pass "version agreement" "$pv+$bn in pubspec, CHANGELOG, settings_registry, Masterfile"; else fail "version agreement" "$vbad"; fi

# ---------------------------------------------------------------- 11. cross-team consistency (cheap static)
cons=""
# flutter floor in pubspec vs CI: CI must use a flutter channel/version satisfying >= floor (stable channel acceptable; pinned versions are compared)
floor=$(grep -E '^\s*flutter:\s*"?>=' mobile/pubspec.yaml | grep -oE '[0-9]+\.[0-9]+' | head -1 || true)
pins=$(grep -hE 'flutter-version:' .github/workflows/*.yml | grep -oE '[0-9]+\.[0-9]+' || true)
for v in $pins; do python3 -c "import sys; a=tuple(map(int,'$v'.split('.'))); b=tuple(map(int,'$floor'.split('.'))); sys.exit(0 if a>=b else 1)" || cons+="CI pins flutter $v below pubspec floor $floor"$'\n'; done
# report kinds: backend vs dart
# (report-kind comparison is done in the audit notes; kept out of the gate to avoid brittle parsing)
bk=$(grep -oE 'REPORT_KINDS *= *[^)]*' backend/api/main.py | grep -oE '"[a-z_]+"' | tr -d '"' | sort | tr '\n' ' ' || true)
dk=$(grep -rhoE "kind *== *'[a-z_]+'|'(rule_wrong|[a-z_]+)' *=>" mobile/lib/features/map/curb_inspector_sheet.dart 2>/dev/null | grep -oE "'[a-z_]+'" | tr -d "'" | sort -u | tr '\n' ' ' || true)
# channel id duplicates
dupch=$(grep -rhoE "AndroidNotificationChannel\(\s*'[a-z_]+'|channelId: *'[a-z_]+'" mobile/lib | grep -oE "'[a-z_]+'" | sort | uniq -d || true)
[[ -n "$dupch" ]] && cons+="notification channel id declared twice: $dupch"$'\n'
# MethodChannel names: every Dart channel must exist in Kotlin
for ch in $(grep -rhoE "MethodChannel\('[^']+'" mobile/lib | grep -oE "'[^']+'" | tr -d "'" | sort -u); do
  grep -rqF "$ch" mobile/android/app/src/main/kotlin || cons+="Dart MethodChannel '$ch' has no Kotlin counterpart"$'\n'; done
# manifest components -> Kotlin classes exist
for cls in $(grep -oE 'android:name="\.[A-Za-z0-9_.]+"' mobile/android/app/src/main/AndroidManifest.xml | sed -E 's/.*"\.(.*)"/\1/'); do
  [[ -f mobile/android/app/src/main/kotlin/com/bronxcurbwatch/${cls##*.}.kt ]] || grep -rqE "class ${cls##*.}\b" mobile/android/app/src/main/kotlin || cons+="manifest references .$cls but no Kotlin class"$'\n'; done
# proguard keeps reference existing classes
for cls in $(grep -oE 'com\.bronxcurbwatch\.[A-Za-z0-9_]+' mobile/android/app/proguard-rules.pro | sort -u); do
  [[ -d mobile/android/app/src/main/kotlin/com/bronxcurbwatch/${cls##*.} ]] && continue
  grep -rqE "class ${cls##*.}\b" mobile/android/app/src/main/kotlin || cons+="proguard keeps $cls but class is missing"$'\n'; done
# settings keys defined twice (string literal keys assigned in more than one const)
dupkeys=$(grep -rhoE "(static const|const) +(String )?_?[A-Za-z]*[Kk]ey[A-Za-z]* *= *'[a-z_0-9]+'" mobile/lib | grep -oE "'[a-z_0-9]+'" | sort | uniq -d || true)
[[ -n "$dupkeys" ]] && cons+="settings key literal declared more than once: $dupkeys"$'\n'
# rule engine purity: behaviour (no clock/IO/storage calls) AND imports (nothing from l10n / Flutter UI / features / storage / sync)
pure=$(grep -nE "DateTime\.now|dart:io|package:http|sqlite|sqflite|SharedPreferences|vault|Vault|File\(" mobile/lib/core/engine/*.dart 2>/dev/null | grep -vE '^[^:]+:[0-9]+:\s*//' || true)
[[ -n "$pure" ]] && cons+="engine impure:"$'\n'"$pure"$'\n'
ENG_EXC="tools/audit/engine_import_exceptions.txt"; eng_exc_used=0
for f in mobile/lib/core/engine/*.dart; do
  while IFS= read -r imp; do
    [[ -z "$imp" ]] && continue
    case "$imp" in
      dart:math|dart:core|dart:collection|dart:convert|dart:typed_data) continue ;;
      ../models/*|../util/*|package:meta/*|package:collection/*) continue ;;
      */*|package:*|dart:*) ;;            # anything else with a path or scheme is checked against the exception list
      *.dart) continue ;;                 # sibling file in core/engine
    esac
    if [[ -f $ENG_EXC ]] && grep -vE '^\s*(#|$)' "$ENG_EXC" | sed 's/[[:space:]]*#.*//' | grep -qxF "$(basename "$f") $imp"; then eng_exc_used=$((eng_exc_used+1)); continue; fi
    cons+="engine purity: $(basename "$f") imports '$imp' (allowed: dart:math/core/collection/convert, ../models, ../util, siblings)"$'\n'
  done < <(grep -E "^(import|export) " "$f" | sed -E "s/^(import|export) +['\"]([^'\"]+)['\"].*/\2/")
done
# CI Flutter pin must be an exact x.y.z on every flutter-action use, and equal the local SDK when one is on PATH
for wf in .github/workflows/*.yml; do
  grep -q 'subosito/flutter-action' "$wf" || continue
  grep -qE 'FLUTTER_VERSION: *"[0-9]+\.[0-9]+\.[0-9]+"' "$wf" || cons+="$wf uses flutter-action without an exact FLUTTER_VERSION x.y.z pin"$'\n'
  grep -E 'flutter-version:' "$wf" | grep -vqE 'FLUTTER_VERSION|[0-9]+\.[0-9]+\.[0-9]+' && cons+="$wf has a flutter-version that is not the pinned FLUTTER_VERSION"$'\n'
done
pin=$(grep -hoE 'FLUTTER_VERSION: *"[0-9]+\.[0-9]+\.[0-9]+"' .github/workflows/build.yml | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
if command -v flutter >/dev/null 2>&1; then
  localv=$( (flutter --version 2>/dev/null || true) | grep -m1 -oE '^Flutter [0-9]+\.[0-9]+\.[0-9]+' | grep -oE '[0-9.]+$' || true)
  [[ -n "$localv" && "$localv" != "$pin" ]] && cons+="local flutter $localv != CI FLUTTER_VERSION $pin"$'\n'
fi
# iOS: Podfile platform, project deployment target and the plugin floor (google_mlkit_commons needs 15.5) must agree
ipod=$(grep -E "^platform :ios" mobile/ios/Podfile 2>/dev/null | grep -oE "[0-9]+(\.[0-9]+)?" | head -1 || true)
itg=$(grep -oE "IPHONEOS_DEPLOYMENT_TARGET = [0-9.]+" mobile/ios/Runner.xcodeproj/project.pbxproj | grep -oE "[0-9.]+$" | sort -u | tr '\n' ' ' | sed 's/ $//')
[[ "$ipod" == "15.5" && "$itg" == "15.5" ]] || cons+="iOS target mismatch: Podfile platform='${ipod:-none}' project IPHONEOS_DEPLOYMENT_TARGET='$itg' (google_mlkit_commons needs 15.5)"$'\n'
if [[ -z "$cons" ]]; then pass "cross-team consistency" "channels, manifest/Kotlin/proguard names, setting keys, engine purity+imports ($eng_exc_used documented exception(s)), flutter floor $floor, CI pin $pin == local, iOS 15.5"; else fail "cross-team consistency"; echo "$cons" | show 12; fi

# ---------------------------------------------------------------- 12. reported counts are generated, not typed (README markers)
# README quotes counts as <!--count:pytest-->N<!--/count--> and <!--count:dart-->N<!--/count-->. pytest is always compared (collect-only,
# ~1 s); the Dart count is compared in full mode against the count of the run above (quick/ci modes skip it: needs a 4 min test run).
cb=""
rd() { grep -oE "<!--count:$1-->[0-9]+<!--/count-->" README.md | grep -oE '[0-9]+' | head -1; }
rp=$(rd pytest); rdv=$(rd dart)
[[ -n "$rp" && -n "$rdv" ]] || cb+="README.md lacks <!--count:pytest--> / <!--count:dart--> markers; "
if ap=$(tools/audit/counts.sh --pytest 2>/dev/null | sed -n 's/^pytest=//p') && [[ -n "$ap" ]]; then
  [[ "$rp" == "$ap" ]] || cb+="README pytest=$rp, measured $ap (run tools/audit/counts.sh); "
else cb+="could not measure pytest count; "; fi
if [[ $QUICK -eq 0 && -n "${n:-}" ]]; then [[ "$rdv" == "$n" ]] || cb+="README dart tests=$rdv, measured $n; "; fi
if [[ -z "$cb" ]]; then pass "reported counts" "README pytest=$rp$( [[ $QUICK -eq 0 ]] && echo ", dart=$rdv matches this run" || echo ", dart=$rdv (not re-measured in quick mode)")"; else fail "reported counts" "$cb"; fi

echo "------------------------------------------------------------"
if [[ $FAILS -eq 0 ]]; then echo "RESULT: ALL GATES PASS"; else echo "RESULT: $FAILS GATE(S) FAILED"; exit 1; fi
