#!/usr/bin/env bash
# Safe commit plan for Bronx CurbWatch. NEVER pushes. Refuses if secrets are staged or tracked.
#
# Usage: tools/release_git.sh            dry run (default): prints every commit, its files and the secret scan
#        tools/release_git.sh --dry-run  same
#        tools/release_git.sh --apply    create the commits locally (still never pushes)
#        tools/release_git.sh --apply --only docs,l10n   commit only those areas (small, per-area commits as work lands: run it
#                                 after each team is gated instead of once at the end). Other areas stay uncommitted.
#        tools/release_git.sh --groups   list the area names
#
# Environment: CURBWATCH_SESSION_URL (Claude-Session trailer; default = the 2026-12-01 session, set it for any other session),
#              CURBWATCH_COAUTHOR (Co-Authored-By trailer value). Commit times are the REAL clock: nothing is back-dated or forged;
#              between commits the script waits until the clock has moved on by 1 s, so no two commits share a timestamp.
#
# How it works: every changed, deleted or untracked (non-ignored) file is assigned to EXACTLY ONE commit group by the
# path rules in group_of() below (first matching rule wins, a catch-all is last), so no file can be left behind and no
# file can land in two commits. Groups are committed in the order of GROUP_ORDER.
# Caveat: intermediate commits are grouped by area and are not individually build-verified; only the final tree is
# (tools/verify_all.sh). Cross-area files (for example curbwatch_api.dart) land in the group of the team that owns them.
# Owned by X-F (docs/git custody). When a team adds files, add a path rule here; the catch-all keeps nothing out.
set -euo pipefail
cd "$(dirname "$0")/.."

MODE=dry; ONLY=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) MODE=dry ;;
    --apply) MODE=apply ;;
    --only) ONLY="${2:?--only needs a comma-separated area list}"; shift ;;
    --groups) MODE=groups ;;
    *) echo "usage: $0 [--dry-run|--apply] [--only area[,area...]] | --groups" >&2; exit 2 ;;
  esac
  shift
done

GIT=(git -c user.name='Claude' -c user.email='noreply@anthropic.com')
# Trailers come from the environment so a new session never silently reuses an old session id. The fallbacks are the values
# of the 2026-12-01 session that produced 0.6.0.
SESSION_URL="${CURBWATCH_SESSION_URL:-https://claude.ai/code/session_01DR4oXHWYpaurgY82VAqBBk}"
COAUTHOR="${CURBWATCH_COAUTHOR:-Claude Sonnet 5.5 <noreply@anthropic.com>}"
[[ -n "${CURBWATCH_SESSION_URL:-}" ]] || echo "note: CURBWATCH_SESSION_URL not set; using the 2026-12-01 session trailer" >&2
TRAILERS=$'Co-Authored-By: '"$COAUTHOR"$'\nClaude-Session: '"$SESSION_URL"

SECRET_PATHS='(^|/)(key\.properties|local\.properties|.*\.jks|.*\.keystore|.*\.pem|.*\.p12|\.env(\..*)?|google-services\.json|id_rsa.*)$'
SECRET_CONTENT='(BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY|AKIA[0-9A-Z]{16}|ghp_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{20,}|xox[bp]-[A-Za-z0-9-]{10,}|(store|key)Password[[:space:]]*=[[:space:]]*[^[:space:]]+)'
# Test fixtures may contain a deliberately invalid PEM header (for example backend/tests/test_manifest_signing.py). Under test
# directories a PEM header only counts as a secret when a real-looking base64 body (60+ chars) follows it.
SECRET_CONTENT_TESTS='(BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----(\\n|[[:space:]])*[A-Za-z0-9+/=]{60,}|AKIA[0-9A-Z]{16}|ghp_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{20,}|xox[bp]-[A-Za-z0-9-]{10,}|(store|key)Password[[:space:]]*=[[:space:]]*[^[:space:]]+)'
BUILD_PATHS='^(backend/data/packs/|mobile/(build|\.dart_tool)/|.*__pycache__/|.*\.apk$|.*\.aab$)'

# ---------------------------------------------------------------------------------------------------------------------
# Path rules. Order matters: specific rules first, broad rules last. Output is a group id from GROUP_ORDER.
group_of() {
  case "$1" in
    # --- Team E: backend, deploy, ETL workflow
    backend/* | .github/workflows/etl-refresh.yml) echo backend ;;
    # --- release signing (X-E / lead): fail-closed gradle, pinned certificate, CI workflow
    tools/signing/* | mobile/android/app/build.gradle | .github/workflows/*) echo signing ;;
    # --- Team A: discovery
    mobile/lib/core/engine/spot_likelihood.dart | mobile/lib/core/engine/destination_ranker.dart | \
    mobile/lib/core/sync/geosearch.dart | mobile/lib/core/sync/reservation_links.dart | \
    mobile/lib/core/session/arrival_plan.dart | mobile/lib/core/session/discovery_controller.dart | \
    mobile/lib/features/map/likelihood_widgets.dart | mobile/lib/features/map/garage_fallback_card.dart | \
    mobile/lib/features/map/discovery_panel.dart | \
    mobile/test/spot_likelihood_test.dart | mobile/test/destination_ranker_test.dart | mobile/test/geosearch_test.dart | \
    mobile/test/reservation_links_test.dart | mobile/test/discovery_controller_test.dart | mobile/test/discovery_widgets_test.dart | \
    mobile/test/fixtures/geosearch_* | mobile/test/xa_*) echo discovery ;;
    # --- Team B: automation (Kotlin receivers, detector, notifications, plate watch)
    mobile/lib/core/location/parking_detector.dart | mobile/lib/core/location/activity_recognition_service.dart | \
    mobile/lib/core/notifications/* | mobile/lib/core/session/automation_service.dart | mobile/lib/core/sync/plate_watch.dart | \
    mobile/lib/features/settings/automation_settings_section.dart | \
    mobile/android/app/src/main/kotlin/* | mobile/android/app/proguard-rules.pro | \
    mobile/test/parking_detector_test.dart | mobile/test/automation_notifications_test.dart | mobile/test/xb_*) echo automation ;;
    # --- Team C: tickets, 311, ParkNYC hand-off, report kinds (client side)
    mobile/lib/core/sync/nyc_open_data.dart | mobile/lib/core/models/sr311.dart | mobile/lib/core/storage/sr311_store.dart | \
    mobile/lib/features/map/pay_for_parking.dart | mobile/lib/features/map/report_311_sheet.dart | \
    mobile/lib/features/vault/sr311_tracker_screen.dart | mobile/lib/core/ocr/ticket_defect_auditor.dart | \
    mobile/test/ticket_ecosystem_test.dart | mobile/test/open_data_test.dart | mobile/test/fixtures/sr311_* | mobile/test/xc_*) echo tickets ;;
    # --- Team D: privacy vault, log scrubbing, vault screens
    mobile/lib/core/privacy/* | mobile/lib/core/diagnostics/* | mobile/lib/features/settings/privacy_section.dart | \
    mobile/lib/features/vault/* | \
    mobile/test/privacy_test.dart | mobile/test/log_privacy_test.dart | mobile/test/crash_log_test.dart | mobile/test/xd_*) echo privacy ;;
    # --- Team G: client hardening (limits, signature verification, redraw, layout, speed feed)
    mobile/lib/core/sync/curbwatch_api.dart | mobile/lib/core/sync/manifest_signature.dart | \
    mobile/lib/core/util/* | mobile/lib/core/location/speed_feed.dart | mobile/lib/features/map/map_overlay_layout.dart | \
    mobile/test/curbwatch_api_limits_test.dart | mobile/test/manifest_signature_test.dart | \
    mobile/test/ranking_vault_reads_test.dart | mobile/test/coalescing_runner_test.dart | \
    mobile/test/map_overlay_layout_test.dart | mobile/test/speed_feed_test.dart | mobile/test/fixtures/manifest_* | mobile/test/xg_*) echo hardening ;;
    # --- Team L: localisation (path rules for files that exist now or appear later)
    mobile/l10n.yaml | mobile/l10n/* | mobile/lib/l10n/* | mobile/assets/l10n/* | mobile/*.arb | */l10n/*.arb | tools/i18n/* | \
    mobile/android/app/src/main/res/values-* | mobile/test/l10n* | mobile/test/*i18n* | mobile/test/*locali*) echo l10n ;;
    # --- Team S: settings hub (the automation and privacy sections were matched above)
    mobile/lib/core/settings/* | mobile/lib/features/settings/* | mobile/test/settings/*) echo settings ;;
    # --- Team D: quality pass (service split, bootstrap, verdict hero, accessibility, shared test fakes)
    mobile/lib/core/session/* | mobile/lib/core/app_bootstrap*.dart | mobile/lib/main.dart | mobile/lib/main_web.dart | \
    mobile/lib/features/map/verdict_hero.dart | mobile/lib/features/map/nearby_list_sheet.dart | \
    mobile/lib/features/map/bronx_map_screen.dart | mobile/lib/features/map/curb_inspector_sheet.dart | \
    mobile/lib/core/theme/* | \
    mobile/test/accessibility_test.dart | mobile/test/app_bootstrap_test.dart | mobile/test/verdict_hero_test.dart | \
    mobile/test/session_services_test.dart | mobile/test/no_silent_catch_test.dart | mobile/test/fake_session.dart) echo quality ;;
    # --- remaining app code and tests, pubspec, manifests, generated registrants, assets
    mobile/*) echo app ;;
    # --- Team F / X-F: canonical docs, README, repo hygiene, process tooling
    docs/* | README.md | .gitattributes | .gitignore | tools/*) echo docs ;;
    # --- catch-all (anything else): nothing is ever left out
    *) echo misc ;;
  esac
}

GROUP_ORDER=(backend signing discovery automation tickets privacy hardening l10n settings quality app docs misc)
declare -A MSG=(
  [backend]="feat(backend): harden API, manifest signing and deploy config (rate limits, /readyz, /metrics, Fly/Render, ETL workflow, rule_wrong reports)"
  [signing]="build(signing): fail-closed release signing, pinned certificate check and CI secrets handling"
  [discovery]="feat(discovery): spot-likelihood, destination search and garage fallback (R2, R5, R6)"
  [automation]="feat(automation): motion parking detection, Park-here prompt, plate watch and R8 keep rules (R3, R4, R10)"
  [tickets]="feat(tickets): ParkNYC hand-off, 311 article hand-off and status tracker (R7, R8, R17 client)"
  [privacy]="feat(privacy): encrypted vault photos, export and delete my data, scrubbed diagnostics log"
  [hardening]="feat(hardening): client 429 handling, Ed25519 manifest verification, serialised redraw, overlay layout, speed feed"
  [l10n]="feat(i18n): localisation resources and tooling"
  [settings]="feat(settings): settings hub"
  [quality]="refactor(app): split session controller, shared bootstrap, verdict hero, accessibility pass"
  [app]="feat(app): wire 0.6.0 into pubspec, Android manifest, generated registrants and remaining app files"
  [docs]="docs: Masterfile, Changelog, architecture diagram, README, repo hygiene and process tooling for 0.6.0"
  [misc]="chore: remaining files"
)

# ---------------------------------------------------------------------------------------------------------------------
if [[ "$MODE" = groups ]]; then printf '%s\n' "${GROUP_ORDER[@]}"; exit 0; fi
if [[ -n "$ONLY" ]]; then
  for g in ${ONLY//,/ }; do
    [[ " ${GROUP_ORDER[*]} " == *" $g "* ]] || { echo "unknown area '$g' (see --groups)" >&2; exit 2; }
  done
fi
selected() { [[ -z "$ONLY" ]] || [[ ",$ONLY," == *",$1,"* ]]; }

# Hard stop if a secret-like file is somehow TRACKED.
if git ls-files | grep -Eq "$SECRET_PATHS"; then echo "REFUSING: a secret-like file is TRACKED:"; git ls-files | grep -E "$SECRET_PATHS"; exit 1; fi

# Candidate files: modified, deleted, untracked (not ignored). One path per line.
mapfile -t FILES < <(git ls-files -m -d -o --exclude-standard | sort -u)
declare -A BY_GROUP=()
for g in "${GROUP_ORDER[@]}"; do BY_GROUP[$g]=""; done
for f in "${FILES[@]}"; do
  g=$(group_of "$f")
  [[ -n "${MSG[$g]:-}" ]] || { echo "internal error: group '$g' has no message" >&2; exit 1; }
  BY_GROUP[$g]+="$f"$'\n'
done

# Pre-flight scan on the working files (dry run and apply): secret-like names, secret-like content, build outputs.
scan_failed=0
for f in "${FILES[@]}"; do
  if grep -Eq "$SECRET_PATHS" <<<"$f"; then echo "REFUSING: secret-like file would be committed: $f"; scan_failed=1; fi
  if grep -Eq "$BUILD_PATHS" <<<"$f"; then echo "REFUSING: build or cache output would be committed: $f"; scan_failed=1; fi
  [[ -f "$f" ]] || continue
  case "$f" in *.pdf | *.db | *.lock | *.png | *.jar | *.apk | *.zip) continue ;; esac
  re="$SECRET_CONTENT"; case "$f" in backend/tests/* | mobile/test/*) re="$SECRET_CONTENT_TESTS" ;; esac
  if hit=$(grep -InE "$re" -- "$f" 2>/dev/null | cut -d: -f1 | head -3 | tr '\n' ' ') && [[ -n "$hit" ]]; then
    echo "REFUSING: secret-like content in $f (line(s) $hit; content not printed)"; scan_failed=1
  fi
done
[[ "$scan_failed" -eq 0 ]] || exit 1

check_staged() {
  local bad=0
  if git diff --cached --name-only | grep -Eq "$SECRET_PATHS"; then
    echo "REFUSING: secret-like file staged:"; git diff --cached --name-only | grep -E "$SECRET_PATHS"; bad=1; fi
  if git diff --cached -U0 -- . ':!*.pdf' ':!*.db' ':!*.lock' | grep -E '^\+[^+]' | grep -Eq "$SECRET_CONTENT"; then
    echo "REFUSING: secret-like content in staged additions (run: git diff --cached | grep -nE '<pattern>' to locate)"; bad=1; fi
  if git diff --cached --name-only | grep -Eq "$BUILD_PATHS"; then echo "REFUSING: build/cache output staged"; bad=1; fi
  [ "$bad" -eq 0 ] || { git reset -q; exit 1; }
}

commit_group() {
  local g="$1" list="${BY_GROUP[$1]}"
  [[ -n "$list" ]] || return 0
  selected "$g" || return 0
  local paths=(); mapfile -t paths <<<"${list%$'\n'}"
  if [ "$MODE" = dry ]; then
    echo "--- commit [$g] (${#paths[@]} files): ${MSG[$g]}"
    printf '      %s\n' "${paths[@]}"
    return 0
  fi
  git add -A -- "${paths[@]}"
  if git diff --cached --quiet; then echo "nothing to commit: ${MSG[$g]}"; return 0; fi
  check_staged
  local before; before=$(date +%s)
  "${GIT[@]}" commit -q -m "${MSG[$g]}" -m "$TRAILERS"
  echo "committed [$g]: ${MSG[$g]}"
  while [[ $(date +%s) -le $before ]]; do sleep 0.2; done   # real clock only: next commit gets a later second, nothing is forged
}

echo "Bronx CurbWatch release commit plan (${#FILES[@]} files, mode: $MODE)"
for g in "${GROUP_ORDER[@]}"; do commit_group "$g"; done

echo
echo "Summary (files per commit):"
total=0
for g in "${GROUP_ORDER[@]}"; do
  n=$(grep -c . <<<"${BY_GROUP[$g]}" || true); total=$((total+n))
  [[ "$n" -gt 0 ]] && printf '  %-10s %4d%s\n' "$g" "$n" "$(selected "$g" || echo '  (not selected)')"
done
printf '  %-10s %4d  (of %d candidate files)\n' "TOTAL" "$total" "${#FILES[@]}"
[[ "$total" -eq "${#FILES[@]}" ]] || { echo "internal error: assignment count mismatch" >&2; exit 1; }
echo "Secret scan: no secret-like file names, no secret-like content, no build outputs among the candidate files."

if [ "$MODE" = dry ]; then
  echo; echo "Dry run only: nothing was staged or committed. Re-run with --apply to create the commits locally."
else
  echo; echo "Left over after --apply (should be empty):"; git status --short | head -20
fi

cat <<'EOF'

NEXT STEPS FOR THE OWNER (this script never pushes, and no repository exists on GitHub yet):
  1. Create the repository (the sandbox token was invalid, so this was NOT done):
       gh auth login
       gh repo create CosmicGrub/bronx-curbwatch --public --description "Bronx curb-rule parking app (Flutter + FastAPI)"
  2. Commit locally, then publish:
       tools/release_git.sh --apply
       git remote add origin git@github.com:CosmicGrub/bronx-curbwatch.git     # or https://github.com/CosmicGrub/bronx-curbwatch.git
       git push -u origin main
  3. Before tagging a release: bump mobile/pubspec.yaml (version and versionCode), then
       git tag -a v0.6.0 -m "v0.6.0" && git push origin v0.6.0
  4. Protect against deletion (admins can still bypass or delete a repo; keep the bundle and a private mirror):
       Settings > Rules > Rulesets: default branch (restrict deletions, block force pushes) and tags v* (restrict deletions and updates);
       Settings > General: leave "Automatically delete head branches" off; enable secret scanning and push protection if your plan allows.
  5. Add the CI secrets and variables (tools/signing/README.md): ANDROID_KEYSTORE_BASE64, ANDROID_KEYSTORE_PASSWORD, ANDROID_KEY_ALIAS,
     ANDROID_KEY_PASSWORD; repo variables CURBWATCH_API and CURBWATCH_MANIFEST_PUBKEY. Generate your OWN release key first
     (the current keystore came from an automated sandbox) and update tools/signing/release-cert.sha256.
  6. Refresh the offline backup after committing:  git bundle create /home/claude/out/bronx-curbwatch.bundle --all
  7. Pushes to main fail in CI until the signing secrets exist (deliberate).
EOF
