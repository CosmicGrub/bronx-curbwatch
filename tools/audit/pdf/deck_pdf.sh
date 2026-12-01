#!/usr/bin/env bash
# Presentation-style PDF (landscape 16:9 slides: cover, section dividers, dark theme) via pandoc + headless Chrome. usage: deck_pdf.sh <input.md> <out.pdf> "<Title Line 1>" "<Title accent>" "<subtitle>" "<chip1|chip2|chip3>" "<version>" "<stamp-hash>" "<doc-name>"
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
md="$1"; out="$2"; t1="$3"; t2="$4"; sub="$5"; chips="$6"; ver="$7"; h="$8"; doc="$9"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
chiphtml=""; i=0; IFS='|' read -ra C <<< "$chips"; for c in "${C[@]}"; do cls=""; [ $((i%2)) -eq 1 ] && cls=" o"; chiphtml+="<span class=\"chip$cls\">$c</span>"; i=$((i+1)); done
cat > "$tmp/before.html" <<HTML
<section class="cover"><div class="stripe"></div><div class="kicker">Bronx CurbWatch</div><h1>$t1 <span>$t2</span></h1><div class="sub">$sub</div><div class="chips">$chiphtml</div><div class="ver">Version<b>$ver</b>$(date -u +%Y-%m-%d)</div></section>
HTML
cat > "$tmp/after.html" <<HTML
<section class="endcard"><div class="big">Park <span>smarter.</span></div><p>Informational only: street signs always rule. Nothing in this document has been tested on a phone yet.</p></section>
<p class="stamp">PDF source stamp src:$h (sha256 prefix of docs/$doc.md; checked by tools/verify_all.sh) · version $ver</p>
HTML
# drop the first H1 (title) from body since the cover carries it; keep the rest
pandoc "$md" -f gfm -t html5 --standalone --lua-filter="$here/deck.lua" -c deck.css --metadata pagetitle="$t1 $t2" -B "$tmp/before.html" -A "$tmp/after.html" -o "$tmp/doc.html"
cp "$here/deck.css" "$tmp/deck.css"
google-chrome --headless=new --no-sandbox --disable-gpu --no-pdf-header-footer --virtual-time-budget=20000 --print-to-pdf="$out" "file://$tmp/doc.html" >/dev/null 2>&1
echo "built $out ($(pdfinfo "$out" | sed -n 's/^Pages: *//p') pages)"
