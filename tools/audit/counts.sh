#!/usr/bin/env bash
# Prints the test counts that docs may quote, measured now, never typed by hand.
#   tools/audit/counts.sh             pytest (collect-only, ~1 s) + Dart tests (runs `flutter test`, minutes)
#   tools/audit/counts.sh --pytest    pytest only
#   tools/audit/counts.sh --dart      Dart only
#   tools/audit/counts.sh --dart-log FILE   take the Dart count from an existing `flutter test --reporter expanded` log
# Output (stdout, one line each):  pytest=70   dart_tests=578
# Exit non-zero if a count cannot be measured (never prints a guess).
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
[[ -d "${FLUTTER_HOME:-/opt/sdk/flutter}/bin" ]] && export PATH="${FLUTTER_HOME:-/opt/sdk/flutter}/bin:$PATH"
[[ -z "${PUB_CACHE:-}" && -d /opt/sdk/pubcache ]] && export PUB_CACHE=/opt/sdk/pubcache
want_py=1; want_dart=1; dlog=""
case "${1:-}" in
  --pytest) want_dart=0 ;;
  --dart) want_py=0 ;;
  --dart-log) want_py=0; dlog="${2:?--dart-log needs a file}" ;;
  "") ;;
  *) echo "usage: $0 [--pytest|--dart|--dart-log FILE]" >&2; exit 2 ;;
esac
if [[ $want_py -eq 1 ]]; then
  out=$(cd "$ROOT/backend" && python3 -m pytest --collect-only -q tests 2>&1) || { echo "pytest collection failed" >&2; echo "$out" | tail -5 >&2; exit 1; }
  n=$(grep -oE '^[0-9]+ tests? collected' <<<"$out" | grep -oE '^[0-9]+' || true)
  [[ -n "$n" ]] || { echo "could not read pytest count" >&2; exit 1; }
  echo "pytest=$n"
fi
if [[ $want_dart -eq 1 ]]; then
  if [[ -z "$dlog" ]]; then
    dlog=$(mktemp); trap 'rm -f "$dlog"' EXIT
    (cd "$ROOT/mobile" && flutter test --reporter expanded >"$dlog" 2>&1) || { echo "flutter test failed; count is only valid for a green run" >&2; tail -5 "$dlog" >&2; exit 1; }
  fi
  grep -q "All tests passed" "$dlog" || { echo "log has no 'All tests passed'; refusing to report a count" >&2; exit 1; }
  n=$(grep -oE '\+[0-9]+' "$dlog" | tail -1 | tr -d +)
  [[ -n "$n" ]] || { echo "could not read Dart count" >&2; exit 1; }
  echo "dart_tests=$n"
fi
