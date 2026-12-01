#!/usr/bin/env bash
# Regenerates docs/MASTERFILE.pdf and docs/CHANGELOG.pdf from the .md files with pandoc + wkhtmltopdf and stamps each PDF's
# last line (visible, extractable text) with src:<first 12 hex of sha256 of the .md>. tools/verify_all.sh compares that stamp
# (content, not mtime; this wkhtmltopdf has unpatched Qt: no footers, empty PDF Title, so the stamp lives in the body text) and also requires the pubspec version. Usage: tools/audit/build_docs_pdf.sh [outdir-to-copy-to]
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"; cd "$ROOT"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
for pair in "MASTERFILE:Bronx CurbWatch Masterfile" "CHANGELOG:Bronx CurbWatch Changelog"; do
  d=${pair%%:*}; t=${pair#*:}; h=$(sha256sum "docs/$d.md" | cut -c1-12)
  printf '<hr/><p style="font-size:8pt;color:#666">PDF source stamp src:%s (sha256 prefix of docs/%s.md; checked by tools/verify_all.sh)</p>\n' "$h" "$d" > "$tmp/stamp.html"
  pandoc "docs/$d.md" -o "$tmp/$d.html" --standalone --include-after-body="$tmp/stamp.html" --metadata title="$t" --metadata pagetitle="$t"
  wkhtmltopdf -q --enable-local-file-access "$tmp/$d.html" "docs/$d.pdf" 2>/dev/null
  echo "built docs/$d.pdf (src:$h, $(pdfinfo docs/$d.pdf | sed -n 's/^Pages: *//p') pages)"
  [[ -n "${1:-}" ]] && cp "docs/$d.pdf" "$1/"
done
