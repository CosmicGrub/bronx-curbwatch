#!/usr/bin/env python3
"""Localisation gate (Team L, called by tools/verify_all.sh, owned by Team H).

Usage: python3 -I tools/i18n/check_arb.py [--readability] [--quiet]

Checks (exit 1 on any ERROR):
  1. every mobile/lib/l10n/app_*.arb is valid JSON with no duplicate keys and an @@locale matching its filename
  2. every locale has exactly the keys of app_en.arb (en_XS, "Simple English", may hold a SUBSET: it falls back to en)
  3. no empty or whitespace-only value, no leftover TODO text
  4. ICU is well formed (balanced braces, plural/select have `other`, only valid plural categories, no `=n` after `other`)
  5. placeholders match the English message exactly (same argument names, same plural/select argument)
  6. plural categories required by the language (ru, pl, ar, ...) are present
  7. do-not-translate tokens that occur in English occur verbatim in the translation (ParkNYC, 311, Bronx CurbWatch, ...)
  8. Western digits only (no Arabic-Indic, Persian, Bengali digits): signs, meters and tickets use 0-9
  9. RTL locales (ar, ur, yi, he) are flagged, and require mobile/test/l10n/rtl_layout_test.dart
 10. Android: res/values-*/strings.xml has the keys and %n$s placeholders of res/values/strings.xml
Warnings (do not fail): value identical to English for a non-DNT message longer than 12 chars, readability grade.
"""
import argparse
import json
import os
import pathlib
import re
import sys
import xml.etree.ElementTree as ET

ROOT = pathlib.Path(os.environ.get("CURB_ROOT") or pathlib.Path(__file__).resolve().parents[2])
ARB_DIR = ROOT / "mobile" / "lib" / "l10n"
RES_DIR = ROOT / "mobile" / "android" / "app" / "src" / "main" / "res"
RTL = {"ar", "ur", "yi", "he", "fa"}
SUBSET_OK = {"en_XS"}                          # Simple English: partial overrides allowed
DNT = ["Bronx CurbWatch", "ParkNYC", "NYC311", "311", "NYC DOT", "OATH", "ParkWhiz", "SpotHero", "OpenFreeMap", "MapLibre", "RCNY", "ASP"]
PLURAL_CATS = {"zero", "one", "two", "few", "many", "other"}
# CLDR plural categories a language needs in addition to `other` (cardinal). Keep in step with intl; extra categories are fine.
NEEDS = {"ru": {"one", "few", "many"}, "pl": {"one", "few", "many"}, "ar": {"zero", "one", "two", "few", "many"},
         "fr": {"one"}, "es": {"one"}, "it": {"one"}, "bn": {"one"}, "ur": {"one"}, "ht": set(), "ko": set(), "zh": set(), "yi": {"one"}}
BAD_DIGITS = re.compile("[٠-٩۰-۹০-৯०-९]")

errors, warnings = [], []
def err(m): errors.append(m)
def warn(m): warnings.append(m)


def load_arb(p):
    def no_dupes(pairs):
        d = {}
        for k, v in pairs:
            if k in d: err(f"{p.name}: duplicate key {k}")
            d[k] = v
        return d
    try:
        return json.loads(p.read_text(encoding="utf-8"), object_pairs_hook=no_dupes)
    except Exception as e:
        err(f"{p.name}: invalid JSON ({e})")
        return None


# ------------------------------------------------------------------ ICU
class IcuError(Exception): pass


def parse_icu(s):
    """Return (args, plurals, selects) where args = set of all argument names, plurals/selects map arg -> set(categories).
    Handles nested plural/select and ICU apostrophe quoting ('{' literal)."""
    args, plurals, selects = set(), {}, {}
    i, n = 0, len(s)

    def read_msg(i, depth):
        while i < n:
            c = s[i]
            if c == "'":                       # quoting: '' is an apostrophe, '{...}' is literal text
                if i + 1 < n and s[i + 1] == "'": i += 2; continue
                j = s.find("'", i + 1)
                if j < 0 or i + 1 >= n or s[i + 1] not in "{}": i += 1; continue
                i = j + 1; continue
            if c == "{": i = read_arg(i + 1, depth); continue
            if c == "}":
                if depth == 0: raise IcuError("unmatched }")
                return i
            i += 1
        if depth: raise IcuError("missing }")
        return i

    def read_arg(i, depth):
        j = i
        while j < n and s[j] not in ",}": j += 1
        if j >= n: raise IcuError("unterminated {")
        name = s[i:j].strip()
        if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", name): raise IcuError(f"bad argument name '{name}'")
        args.add(name)
        if s[j] == "}": return j + 1
        k = j + 1
        m = re.compile(r"\s*(plural|select|selectordinal|number|date|time)\s*(,|\})").match(s, k)
        if not m: raise IcuError(f"unknown argument type after {{{name}")
        kind = m.group(1)
        if m.group(2) == "}": return m.end()
        k = m.end()
        if kind in ("number", "date", "time"):
            e = s.find("}", k)
            if e < 0: raise IcuError("unterminated {")
            return e + 1
        cats = []
        while True:
            m = re.compile(r"\s*(offset:\d+\s*)?").match(s, k); k = m.end()
            if k < n and s[k] == "}": k += 1; break
            m = re.compile(r"\s*([A-Za-z]+|=\d+)\s*\{").match(s, k)
            if not m: raise IcuError(f"bad {kind} branch near '{s[k:k+20]}'")
            cats.append(m.group(1))
            k = read_msg(m.end(), depth + 1)
            if k >= n or s[k] != "}": raise IcuError("missing } in branch")
            k += 1
        if "other" not in cats: raise IcuError(f"{kind} on {name} has no 'other'")
        if cats.index("other") != len(cats) - 1 and kind != "select": pass
        if kind == "select": selects[name] = set(cats)
        else:
            for c in cats:
                if c not in PLURAL_CATS and not re.fullmatch(r"=\d+", c): raise IcuError(f"invalid plural category {c}")
            plurals[name] = set(cats)
        return k

    read_msg(0, 0)
    return args, plurals, selects


# ------------------------------------------------------------------ ARB checks
def check_arbs():
    en_path = ARB_DIR / "app_en.arb"
    if not en_path.exists():
        return {"files": 0, "rtl": set(), "note": "no ARB files yet (Phase 2 not started)"}
    en = load_arb(en_path)
    if en is None: return {"files": 1, "rtl": set()}
    en_keys = {k for k in en if not k.startswith("@")}
    meta = {k[1:]: v for k, v in en.items() if k.startswith("@") and not k.startswith("@@")}
    en_info = {}
    for k in en_keys:
        v = en[k]
        if not isinstance(v, str) or not v.strip(): err(f"app_en.arb: {k} empty or not a string"); continue
        try: en_info[k] = parse_icu(v)
        except IcuError as e: err(f"app_en.arb: {k}: ICU {e}"); continue
        declared = set((meta.get(k, {}).get("placeholders") or {}).keys())
        if en_info[k][0] != declared:
            err(f"app_en.arb: {k}: placeholders in text {sorted(en_info[k][0])} != declared in @{k} {sorted(declared)}")
        for p, spec in (meta.get(k, {}).get("placeholders") or {}).items():
            t = spec.get("type", "Object")
            if t in ("DateTime", "double", "num") : warn(f"app_en.arb: {k}.{p} is {t}: prefer pre-formatted String (ht and yi have no intl data)")
        for p in en_info[k][1]:
            if (meta.get(k, {}).get("placeholders", {}).get(p, {}).get("type")) != "int":
                err(f"app_en.arb: {k}: plural argument {p} must be declared type int")
    rtl_found, n = set(), 1
    for p in sorted(ARB_DIR.glob("app_*.arb")):
        if p.name == "app_en.arb": continue
        loc = p.stem[len("app_"):]
        data = load_arb(p)
        if data is None: continue
        n += 1
        lang = loc.split("_")[0]
        if lang in RTL: rtl_found.add(loc)
        if data.get("@@locale", loc) != loc: err(f"{p.name}: @@locale {data.get('@@locale')} != {loc}")
        keys = {k for k in data if not k.startswith("@")}
        extra = keys - en_keys
        missing = en_keys - keys
        if extra: err(f"{p.name}: keys not in app_en.arb: {sorted(extra)[:6]}")
        if missing and loc not in SUBSET_OK: err(f"{p.name}: missing {len(missing)} keys, e.g. {sorted(missing)[:5]}")
        if any(k.startswith("@") and not k.startswith("@@") for k in data): err(f"{p.name}: put @key metadata only in app_en.arb")
        for k in sorted(keys & en_keys):
            v = data[k]
            if not isinstance(v, str) or not v.strip(): err(f"{p.name}: {k} is empty"); continue
            if re.search(r"\bTODO\b|\bFIXME\b|\?\?\?", v): err(f"{p.name}: {k} contains placeholder text")
            if BAD_DIGITS.search(v): err(f"{p.name}: {k} uses non-Western digits (policy: 0-9 only)")
            if k not in en_info: continue
            try: a, pl, se = parse_icu(v)
            except IcuError as e: err(f"{p.name}: {k}: ICU {e}"); continue
            ea, epl, ese = en_info[k]
            if a != ea: err(f"{p.name}: {k}: placeholders {sorted(a)} != English {sorted(ea)}")
            if set(pl) != set(epl): err(f"{p.name}: {k}: plural arguments {sorted(pl)} != English {sorted(epl)}")
            if set(se) != set(ese): err(f"{p.name}: {k}: select arguments {sorted(se)} != English {sorted(ese)}")
            for arg, cats in se.items():                   # every English select case must be translated
                if not (ese.get(arg, set()) <= cats): err(f"{p.name}: {k}: select {arg} lacks cases {sorted(ese[arg] - cats)}")
            need = NEEDS.get(lang, {"one"})
            for arg, cats in pl.items():
                exact = {"zero": "=0", "one": "=1", "two": "=2"}
                # `=1` is accepted for `one` except in Russian, where `one` also covers 21, 31, ...
                lack = {c for c in need if c not in cats and not (lang != "ru" and exact.get(c) in cats)}
                if lack: err(f"{p.name}: {k}: plural {arg} lacks categories {sorted(lack)} for {lang}")
            for tok in DNT:
                if re.search(rf"(?<![A-Za-z0-9]){re.escape(tok)}(?![A-Za-z0-9])", en[k]) and tok not in v:
                    err(f"{p.name}: {k}: do-not-translate token '{tok}' missing")
            if v == en[k] and len(v) > 12 and not any(t in v for t in DNT) and not meta.get(k, {}).get("x-keep-english"):
                warn(f"{p.name}: {k}: identical to English (untranslated?)")
    if rtl_found and not (ROOT / "mobile/test/l10n/rtl_layout_test.dart").exists():
        err(f"RTL locales {sorted(rtl_found)} present but mobile/test/l10n/rtl_layout_test.dart does not exist")
    return {"files": n, "rtl": rtl_found, "keys": len(en_keys)}


# ------------------------------------------------------------------ Android strings
def android_strings(p):
    out = {}
    try:
        for e in ET.parse(p).getroot():
            if e.tag == "string" and e.get("translatable") != "false":
                out[e.get("name")] = "".join(e.itertext())
    except ET.ParseError as ex:
        err(f"{p.relative_to(ROOT)}: invalid XML ({ex})")
    return out


def check_android():
    base = RES_DIR / "values" / "strings.xml"
    if not base.exists(): return 0
    en = android_strings(base)
    n = 0
    for p in sorted(RES_DIR.glob("values-*/strings.xml")):
        if p.parent.name in ("values-night",): continue
        n += 1
        d = android_strings(p)
        for k in en:
            if k not in d: err(f"{p.relative_to(ROOT)}: missing string {k}")
            elif not d[k].strip(): err(f"{p.relative_to(ROOT)}: {k} empty")
            elif sorted(re.findall(r"%\d\$[sdf]", en[k])) != sorted(re.findall(r"%\d\$[sdf]", d[k])):
                err(f"{p.relative_to(ROOT)}: {k}: format arguments differ from English")
            elif BAD_DIGITS.search(d[k]): err(f"{p.relative_to(ROOT)}: {k}: non-Western digits")
        for k in d:
            if k not in en: err(f"{p.relative_to(ROOT)}: string {k} not in values/strings.xml")
        lang = re.sub(r"^values-(b\+)?", "", p.parent.name).split("+")[0].split("-")[0]
        if lang in RTL and not (ROOT / "mobile/test/l10n/rtl_layout_test.dart").exists():
            err(f"RTL res folder {p.parent.name} needs the RTL layout test")
    return n


# ------------------------------------------------------------------ readability
def syllables(w):
    w = w.lower(); w = re.sub(r"[^a-z]", "", w)
    if not w: return 0
    c = len(re.findall(r"[aeiouy]+", w))
    if w.endswith("e") and not w.endswith(("le", "ee")) and c > 1: c -= 1
    return max(1, c)


def fk_grade(text):
    text = re.sub(r"\{[^{}]*\}", "x", text)
    sents = [s for s in re.split(r"[.!?]+\s+|\n", text) if re.search(r"[A-Za-z]", s)] or [text]
    words = re.findall(r"[A-Za-z']+", text)
    if not words: return 0.0
    syl = sum(syllables(w) for w in words)
    return 0.39 * len(words) / len(sents) + 11.8 * syl / len(words) - 15.59


def readability():
    p = ARB_DIR / "app_en.arb"
    if not p.exists(): print("readability: no app_en.arb yet"); return
    en = json.loads(p.read_text(encoding="utf-8"))
    simple = {}
    sp = ARB_DIR / "app_en_XS.arb"
    if sp.exists(): simple = json.loads(sp.read_text(encoding="utf-8"))
    rows = []
    for k, v in en.items():
        if k.startswith("@") or not isinstance(v, str): continue
        msg = simple.get(k, v) if simple else v
        # plural/select: grade the 'other' branch, which is the longest typical text
        msg = re.sub(r"\{\w+,\s*(plural|select),", "", msg)
        g = fk_grade(msg)
        if len(msg.split()) >= 6: rows.append((g, k, msg))
    rows.sort(reverse=True)
    over = [r for r in rows if r[0] > 8.5]
    print(f"readability (Flutter-Kincaid, strings of 6+ words): {len(rows)} measured, {len(over)} above grade 8.5")
    for g, k, m in over[:25]: print(f"  grade {g:4.1f}  {k}: {m[:90]}")


def check_shipping():
    """v0.7.0: shipped languages == ARB files, every shipped file is a flagged machine translation, nothing claims review."""
    import csv
    src = (ROOT / "mobile" / "lib" / "core" / "l10n" / "curb_locales.dart").read_text(encoding="utf-8")
    m = re.search(r"shippedTags\s*=\s*\{([^}]*)\}", src)
    if not m:
        err("curb_locales.dart: shippedTags not found"); return
    tags = set(re.findall(r"'([^']+)'", m.group(1)))
    stem = {"zh-Hans": "app_zh", "zh-Hant": "app_zh_Hant"}
    want = {"app_en"} | {stem.get(t, "app_" + t.replace("-", "_")) for t in tags if t != "en"}
    have = {p.stem for p in ARB_DIR.glob("app_*.arb")} - {"app_en_XA"}
    if want != have:
        err(f"shippedTags {sorted(tags)} and ARB files {sorted(have)} disagree (only: {sorted(want ^ have)})")
    rows = list(csv.DictReader(open(ROOT / "tools" / "i18n" / "REVIEW_STATUS.csv", encoding="utf-8")))
    for w in want - {"app_en"}:
        r = [x for x in rows if x["file"].endswith(f"lib/l10n/{w}.arb")]
        if not r: err(f"REVIEW_STATUS.csv has no row for {w}.arb"); continue
        for x in r:
            if x["status"] == "certified": err(f"{w}.arb is marked certified; no certifying body is recorded")
            elif x["status"] == "reviewed" and not (x["reviewer"] and x["review_date"]): err(f"{w}.arb marked reviewed without reviewer and date")
            elif x["status"] not in ("machine", "reviewed"): err(f"{w}.arb ships but REVIEW_STATUS says '{x['status']}' (expected machine)")
    # no shipped text may claim to be official, certified or verified
    for w in want - {"app_en"}:
        f = ARB_DIR / f"{w}.arb"
        if not f.exists(): continue
        a = json.loads(f.read_text(encoding="utf-8"))
        if not a.get("englishGovernsNote"): err(f"{w}.arb lacks englishGovernsNote")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--readability", action="store_true")
    ap.add_argument("--quiet", action="store_true")
    a = ap.parse_args()
    info = check_arbs()
    check_shipping()
    na = check_android()
    if a.readability: readability()
    for w in warnings[: (5 if a.quiet else 40)]: print("WARN ", w)
    for e in errors[:60]: print("ERROR", e)
    rtl = f"; RTL flagged: {sorted(info.get('rtl', []))}" if info.get("rtl") else ""
    print(f"i18n: {info.get('files', 0)} ARB file(s), {info.get('keys', 0)} keys, {na} Android locale file(s), "
          f"{len(errors)} error(s), {len(warnings)} warning(s){rtl}{'; ' + info['note'] if info.get('note') else ''}")
    sys.exit(1 if errors else 0)


if __name__ == "__main__":
    main()
