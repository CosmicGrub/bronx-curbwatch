#!/usr/bin/env bash
# Regenerates docs/MASTERFILE.pdf and docs/CHANGELOG.pdf from the .md files as presentation-style slides (pandoc + headless Chrome, tools/audit/pdf/) and stamps each PDF's
# last line (visible, extractable text) with src:<first 12 hex of sha256 of the .md>. tools/verify_all.sh compares that stamp
# (content, not mtime; this wkhtmltopdf has unpatched Qt: no footers, empty PDF Title, so the stamp lives in the body text) and also requires the pubspec version. Usage: tools/audit/build_docs_pdf.sh [outdir-to-copy-to]
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"; cd "$ROOT"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
for spec in "MASTERFILE|Product|Masterfile|The living blueprint: what exists, what is honest, what is next|Offline-first|Verdict-safe|Not device-tested" "CHANGELOG|Release|Changelog|Every change, newest first, in plain words|Honest|Offline-first|Information only"; do
  IFS='|' read -r d t1 t2 sub c1 c2 c3 <<< "$spec"
  h=$(sha256sum "docs/$d.md" | cut -c1-12)
  ver=$(sed -n 's/^version: *//p' mobile/pubspec.yaml | head -1)
  bash tools/audit/pdf/deck_pdf.sh "docs/$d.md" "docs/$d.pdf" "$t1" "$t2" "$sub" "$c1|$c2|$c3" "$ver" "$h" "$d" >/dev/null
  echo "built docs/$d.pdf (src:$h, $(pdfinfo docs/$d.pdf | sed -n 's/^Pages: *//p') pages)"
  [[ -n "${1:-}" ]] && cp "docs/$d.pdf" "$1/"
done
