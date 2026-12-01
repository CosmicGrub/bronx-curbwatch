#!/usr/bin/env python3
"""Generate the pseudo-locale ARB (en_XA) from app_en.arb: accents every letter and pads text to about 1.6x length.

Usage: python3 -I tools/i18n/pseudo.py [--check]      (--check: exit 1 if mobile/lib/l10n/app_en_XA.arb is stale)

ICU syntax, placeholders, plural and select selectors are left untouched; only literal text is transformed. The result is
Latin script only (accented), so the localisation gate accepts it. en_XA is hidden from the language picker and used by the
pseudo-locale widget test (1.6x text must not overflow) and for eyeballing hard-coded strings that were missed.
"""
import json
import os
import pathlib
import sys

ROOT = pathlib.Path(os.environ.get("CURB_ROOT") or pathlib.Path(__file__).resolve().parents[2])
ARB = ROOT / "mobile" / "lib" / "l10n"
MAP = str.maketrans("AEIOUYaeiouycnsdlgtzCNSDLGTZ", "ÅÉÎÕÛÝåéîõûýçñšðłğţžÇÑŠÐŁĞŢŽ")
PAD = "éóûîå"
KEEP = ["Bronx CurbWatch", "ParkNYC", "NYC311", "311", "NYC DOT", "OATH", "ParkWhiz", "SpotHero", "OpenFreeMap", "MapLibre", "RCNY", "ASP"]   # never translated, so never accented


def accent(t):
    return t.translate(MAP)


def transform(s):
    """Return s with literal text accented; ICU constructs are copied through. Handles nesting."""
    out = []
    i, n = 0, len(s)

    def msg(i, depth):
        buf = []
        while i < n:
            c = s[i]
            if c == "}" and depth:
                return i, "".join(buf)
            if c == "{":
                i, piece = arg(i + 1, depth)
                buf.append(piece)
                continue
            if c == "'" :                       # ICU quote: copy through untouched
                j = i + 1
                buf.append(c)
                if j < n and s[j] in "{}'":
                    buf.append(s[j]); i = j + 1; continue
                i += 1; continue
            kept = next((t for t in KEEP if s.startswith(t, i)), None)
            if kept:
                buf.append(kept); i += len(kept); continue
            buf.append(accent(c)); i += 1
        return i, "".join(buf)

    def arg(i, depth):
        j = i
        while j < n and s[j] not in ",}": j += 1
        head = s[i:j]
        if j >= n or s[j] == "}": return j + 1, "{" + head + "}"
        k = s.index(",", j + 1) + 1 if "," in s[j + 1:] else j + 1
        kind_end = s.find(",", j + 1)
        kind = s[j + 1:kind_end].strip() if kind_end > 0 else ""
        if kind not in ("plural", "select", "selectordinal"):
            e = s.find("}", j)
            return e + 1, "{" + s[i:e] + "}"
        buf = ["{" + head + "," + s[j + 1:kind_end] + ","]
        k = kind_end + 1
        while k < n:
            if s[k] == "}":
                buf.append("}"); return k + 1, "".join(buf)
            b = s.index("{", k)
            buf.append(s[k:b] + "{")
            k, inner = msg(b + 1, depth + 1)
            buf.append(inner + "}")
            k += 1
        return k, "".join(buf)

    _, res = msg(0, 0)
    return res


def pad(text_src, text_out):
    """Pad about 60% extra of the *visible* length, after the last literal character, before nothing else."""
    if "{" in text_src and "plural" in text_src or "select" in text_src:
        return text_out                          # keep ICU branches intact; the expansion is applied inside simple messages only
    extra = int(len(text_src) * 0.6 + 0.9)
    return "[" + text_out + " " + (PAD * extra)[:extra] + "]"


def build():
    en = json.loads((ARB / "app_en.arb").read_text(encoding="utf-8"))
    out = {"@@locale": "en_XA"}
    for k, v in en.items():
        if k.startswith("@"): continue
        out[k] = pad(v, transform(v))
    return out


def main():
    if not (ARB / "app_en.arb").exists():
        print("pseudo: no app_en.arb yet"); return 0
    data = build()
    text = json.dumps(data, ensure_ascii=False, indent=2) + "\n"
    target = ARB / "app_en_XA.arb"
    if "--check" in sys.argv:
        ok = target.exists() and target.read_text(encoding="utf-8") == text
        print("pseudo: up to date" if ok else "pseudo: app_en_XA.arb is stale, run tools/i18n/pseudo.py")
        return 0 if ok else 1
    target.write_text(text, encoding="utf-8")
    print(f"pseudo: wrote {target.relative_to(ROOT)} ({len(data) - 1} keys)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
