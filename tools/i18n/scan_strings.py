#!/usr/bin/env python3
"""Team L string inventory scanner (read-only; writes tools/i18n/string_inventory.csv).

Usage: python3 -I tools/i18n/scan_strings.py [--out tools/i18n/string_inventory.csv] [--summary]

Finds every user-visible string literal in mobile/lib (Dart) and the Android sources (Kotlin, manifest, strings.xml).
It is a lexer plus context heuristics, not a compiler: it errs on the side of listing a string (the `context` column
says how sure it is). Re-run it after any UI change; Phase 2 uses the CSV as the extraction worklist and, once a
string has moved to an ARB file, it disappears from the scan.

Columns: file,line,current_text,proposed_key,context,icu_needed,safety_critical,note
  icu_needed      = placeholder (Dart interpolation / Kotlin template), plural/ternary-s, or concatenation
  safety_critical = legal rule text, tickets/fines/deadlines, move-the-car alarms, towing, "do not park" verdicts.
                    These get the visible "English governs" note and are the first to get community review.
"""
import argparse
import csv
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
DART_ROOT = ROOT / "mobile" / "lib"
KT_ROOT = ROOT / "mobile" / "android" / "app" / "src" / "main"

# ---------------------------------------------------------------- Dart lexer
def lex_dart(src):
    """Yield (start_offset, end_offset, raw_body, is_raw, has_interp, quote) for each string literal; skips comments."""
    i, n = 0, len(src)
    while i < n:
        c = src[i]
        if c == "/" and src.startswith("//", i):
            j = src.find("\n", i)
            i = n if j < 0 else j
            continue
        if c == "/" and src.startswith("/*", i):
            depth, i = 1, i + 2
            while i < n and depth:
                if src.startswith("/*", i): depth += 1; i += 2
                elif src.startswith("*/", i): depth -= 1; i += 2
                else: i += 1
            continue
        raw = False
        st = i
        if c == "r" and i + 1 < n and src[i + 1] in "'\"" and (i == 0 or not (src[i - 1].isalnum() or src[i - 1] == "_")):
            raw, i, c = True, i + 1, src[i + 1]
        if c in "'\"":
            q3 = src[i:i + 3] == c * 3
            q = c * 3 if q3 else c
            i += len(q)
            body_start = i
            interp = False
            while i < n:
                if src.startswith(q, i):
                    break
                ch = src[i]
                if not raw and ch == "\\":
                    i += 2
                    continue
                if not raw and ch == "$":
                    if i + 1 < n and src[i + 1] == "{":
                        interp = True
                        depth, i = 1, i + 2
                        while i < n and depth:   # nested strings inside ${} are skipped naively
                            if src[i] == "{": depth += 1
                            elif src[i] == "}": depth -= 1
                            elif src[i] in "'\"":
                                qq = src[i]; i += 1
                                while i < n and src[i] != qq:
                                    i += 2 if src[i] == "\\" else 1
                            i += 1
                        continue
                    if i + 1 < n and (src[i + 1].isalpha() or src[i + 1] == "_"):
                        interp = True
                if not q3 and ch == "\n":
                    break
                i += 1
            body = src[body_start:i]
            i += len(q)
            yield st, i, body, raw, interp, q
            continue
        i += 1


# ---------------------------------------------------------------- classification
LETTERS = re.compile(r"[A-Za-z\u00C0-\u024F]")
IDENT = re.compile(r"^[a-z][A-Za-z0-9_.\-/:]*$")             # looks like a key / path / identifier
SNAKE_UPPER = re.compile(r"^[A-Z0-9_]+$")
URLISH = re.compile(r"^(https?://|[a-z]+://|/[a-z]|\w+\.(json|db|png|jpg|pdf|zip|txt)$)", re.I)
SQL = re.compile(r"\b(SELECT|INSERT|UPDATE|DELETE|CREATE TABLE|CREATE INDEX|FROM|WHERE|PRAGMA|ORDER BY)\b")
LOGCTX = re.compile(r"(problems\.add|\.where\(|rawQuery|execute\(|CrashLog\.record\w*|debugPrint|\bprint|developer\.log|MethodChannel|invokeMethod|RegExp|"
                    r"Uri\.|\.parse\(|jsonDecode|'\$|assert\(|StateError|ArgumentError|UnsupportedError|FormatException|"
                    r"RangeError|\bthrow\b|Exception\(|TestWidgetsFlutterBinding)")
SAFETY_WORDS = re.compile(
    r"(\bticket|\bsummons|\bfines?\b|\bpenalt|\btow(ed|ing)?\b|\bviolation|\bhearing|\bdispute|do not park|don't park|no standing|"
    r"no parking|no stopping|alternate side|\basp\b|move (your|the) car|move by|move now|must move|hydrant|bus stop|bus lane|crosswalk|"
    r"\brestricted|\bforbidden|\billegal|\blegally|\bdeadline|\bdue\b|never park|safe to park|not allowed|can't park|cannot park|"
    r"handicap|disabilit|loading zone|\bRCNY\b|\bVTL\b|statut|\bgrace\b|re-?pay|meter (expired|runs|expires)|expired meter)", re.I)
SAFETY_FILES = re.compile(r"(rule_evaluator|alarm_scheduler|ticket_defect_auditor|verdict_hero|dispute_exporter|models/dispute|"
                          r"paper_sign_rules|CurbActionPane|NearbyCurbs|CurbWidget|street_risk|asp_calendar|override_state|models/curb_models|"
                          r"curb_inspector_sheet)")

CTX_PATTERNS = [
    ("notification_title", r"\btitle\s*:\s*$|NotificationDetails|\.show\(\s*[^,]+,\s*$"),
    ("tts", r"speak\(|\.say\("),
    ("tooltip", r"tooltip\s*:\s*$"),
    ("semantics", r"semanticsLabel\s*:\s*$|Semantics\([^)]*label\s*:\s*$|\blabel\s*:\s*$|hint\s*:\s*$"),
    ("input_hint", r"(hintText|labelText|helperText|errorText|counterText)\s*:\s*$"),
    ("snackbar", r"SnackBar\(\s*content\s*:\s*(const\s+)?Text\(\s*$|_toast\(|showSnack"),
    ("dialog", r"AlertDialog|showDialog|SimpleDialog"),
    ("text_widget", r"\bText\(\s*$|\bText\.rich|TextSpan\(\s*text\s*:\s*$"),
    ("button_label", r"(TextButton|ElevatedButton|FilledButton|OutlinedButton|FilledButton\.tonal|ActionChip|ChoiceChip|FilterChip)[^;]*$"),
    ("list_tile", r"(ListTile|SwitchListTile|ExpansionTile)\([^;]*(title|subtitle)\s*:\s*(const\s+)?Text\(\s*$"),
]


def context_for(src, start, path):
    """Guess the UI role of a literal from the ~220 chars before it."""
    pre = src[max(0, start - 220):start]
    pre_line = pre[pre.rfind("\n") + 1:] if "\n" in pre else pre
    # nearest named argument or call directly before the literal
    m = re.search(r"([A-Za-z_]+)\s*:\s*(const\s+)?$", pre_line)
    named = m.group(1) if m else ""
    call = re.search(r"([A-Za-z_.]+)\(\s*(const\s+)?$", pre_line)
    callname = call.group(1) if call else ""
    lab = ""
    if callname in ("Text", "Text.rich"): lab = "text_widget"
    elif callname in ("speak", "say"): lab = "tts"
    elif named in ("tooltip",): lab = "tooltip"
    elif named in ("semanticsLabel", "label") or callname == "Semantics": lab = "semantics_or_label"
    elif named in ("hintText", "labelText", "helperText", "errorText", "counterText", "hint"): lab = "input_hint"
    elif named in ("title", "subtitle", "content", "body", "message", "description", "text", "helper", "detail", "headline", "caption"): lab = f"arg:{named}"
    elif "SnackBar" in pre: lab = "snackbar"
    elif callname: lab = f"arg_of:{callname}"
    elif named: lab = f"arg:{named}"
    else: lab = "other"
    return lab


def is_ui_candidate(body, interp, ctx, pre_stmt):
    t = body.strip()
    bare = re.sub(r"\$\{[^}]*\}|\$[A-Za-z_][A-Za-z0-9_]*", "", t)      # text with placeholders removed
    if len(LETTERS.findall(bare)) < 2: return False
    if re.search(r"\braw\[|kSettings|\.path\b|\$_[a-z]", t): return False
    if ctx in ("arg:where", "arg:path", "arg:subject_log", "arg:orderBy", "arg:groupBy", "arg:table", "arg:columns") or ctx.startswith(("arg_of:File", "arg_of:Directory", "arg_of:p.contains", "arg_of:problems", "arg_of:store.", "arg_of:DateTime", "arg_of:_mdy", "arg_of:Uri", "arg_of:join", "arg_of:contains", "arg_of:startsWith", "arg_of:endsWith", "arg_of:RegExp", "arg_of:db.", "arg_of:_db", "arg_of:jsonDecode", "arg_of:Logger", "arg_of:Key", "arg_of:ValueKey", "arg_of:getSetting", "arg_of:setSetting", "arg_of:getString", "arg_of:setString")): return False
    if re.match(r"^[A-Z]{2,12}$", t) and ctx in ("other",) or re.match(r"^[A-Z]{4,}$", t) and ctx.startswith("arg_of"): return False   # OCR/data vocabulary
    if re.search(r"\\[sdwbS]|\(\?[:=!]|\[A-Z|\[0-9|\{\d", t): return False                      # regular expressions
    if re.search(r"(Exception|Error)\b.*:|^TimeWindow\(|^GeoPoint\(", t): return False
    if re.match(r"^[A-Za-z]+/[A-Za-z_]+$", t): return False                                          # tz names
    if URLISH.match(t) or SQL.search(t): return False
    if SNAKE_UPPER.match(t) and "_" in t: return False
    if LOGCTX.search(pre_stmt): return False
    if IDENT.match(t) and " " not in t:
        # bare lowercase words: only keep when the UI role is certain
        return ctx in ("text_widget", "tooltip", "semantics_or_label", "input_hint", "tts", "arg:title", "arg:subtitle", "arg:label") and len(t) > 2 and not re.match(r"^[a-z]+(_[a-z0-9]+)+$|^[a-z]+[A-Z]", t)
    if re.match(r"^[%\d\s.,:;/\-+*()\[\]{}$<>=|\\^~&@#!?_]*$", t): return False
    # strings with no space and not capitalised are almost always keys, ids, format patterns, enum names
    if " " not in t and not t[:1].isupper() and not interp and ctx not in ("text_widget", "tooltip", "semantics_or_label", "tts"):
        return False
    if re.match(r"^(yyyy|MM|dd|HH|hh|EEE|MMM|h:mm|H:mm|M/d)[A-Za-z:/\-, ]*$", t): return False   # DateFormat patterns (locale work, not strings)
    return True


def statement_prefix(src, start):
    """Text from the start of the statement/line to the literal (used to spot log/exception contexts)."""
    j = max(src.rfind(";", 0, start), src.rfind("{", 0, start), src.rfind("}", 0, start))
    seg = src[j + 1:start] if j >= 0 else src[:start]
    return seg[-260:]


# ---------------------------------------------------------------- concatenation / plural detection
def concat_info(src, st, en):
    """True when the literal is joined to another by '+' or sits in a ternary that picks plural 's' etc."""
    after = src[en:en + 25].lstrip()
    before = src[max(0, st - 25):st].rstrip()
    return after.startswith("+") or before.endswith("+")


PLURAL_TERNARY = re.compile(r"[=!]=\s*1\s*\?\s*'[^']*'\s*:\s*'(s|es)?'|\?\s*''\s*:\s*'s'|\?\s*'s'\s*:\s*''|== 1 \? '[a-z]+' : '[a-z]+s'")


def slug(path, text, n):
    stem = pathlib.Path(path).stem
    stem = re.sub(r"(_screen|_sheet|_service|_widgets?)$", "", stem)
    words = re.findall(r"[A-Za-z]+", re.sub(r"\$\{?[A-Za-z_.()]+\}?", " ", text))[:5]
    core = "_".join(w.lower() for w in words) or "text"
    camel = "".join(w.capitalize() if i else w for i, w in enumerate(core.split("_")))
    stem_camel = "".join(w.capitalize() if i else w for i, w in enumerate(stem.split("_")))
    return f"{stem_camel}{camel[:1].upper()}{camel[1:]}"[:56]


def scan_dart(rows):
    for p in sorted(DART_ROOT.rglob("*.dart")):
        rel = p.relative_to(ROOT).as_posix()
        if "/l10n/" in rel: continue
        src = p.read_text(encoding="utf-8", errors="replace")
        # offsets -> line numbers
        starts = [0]
        for m in re.finditer("\n", src): starts.append(m.end())
        import bisect
        def line_of(off): return bisect.bisect_right(starts, off)
        lits = list(lex_dart(src))
        for idx, (st, en, body, raw, interp, q) in enumerate(lits):
            ln = line_of(st)
            line_txt = src[starts[ln - 1]: (starts[ln] if ln < len(starts) else len(src))]
            if re.match(r"\s*(import|export|part|library)\b", line_txt): continue
            pre = statement_prefix(src, st)
            ctx = context_for(src, st, rel)
            if not is_ui_candidate(body, interp, ctx, pre): continue
            if "silent-ok" in line_txt and "'" not in body[:0]: pass
            # adjacent string literals (Dart implicit concatenation) are one message: merge into the first
            if idx > 0:
                pst, pen = lits[idx - 1][0], lits[idx - 1][1]
                if src[pen:st].strip() == "" and is_ui_candidate(lits[idx - 1][2], lits[idx - 1][4], context_for(src, pst, rel), statement_prefix(src, pst)):
                    rows[-1]["current_text"] += body
                    rows[-1]["icu_needed"] = rows[-1]["icu_needed"] or interp
                    rows[-1]["note"] = (rows[-1]["note"] + "; adjacent literals merged").strip("; ")
                    continue
            text = body.replace("\\n", "\n").replace("\\'", "'").replace('\\"', '"').replace("\\$", "$")
            icu = interp
            note = []
            if interp: note.append("interpolation: becomes ICU placeholder(s)")
            if concat_info(src, st, en): icu = True; note.append("joined with '+': build one ICU message")
            win = src[max(0, st - 120):en + 160]
            if PLURAL_TERNARY.search(win): icu = True; note.append("plural by ternary: use ICU plural")
            if re.search(r"\.(toStringAsFixed|toStringAsPrecision)\(|DateFormat\(|NumberFormat\(|\.hour|\.minute|\.month|\.day\b", win) and interp:
                note.append("number/date in text: use intl formatting with placeholder type")
            safety = bool(SAFETY_WORDS.search(text)) or bool(SAFETY_FILES.search(rel))
            rows.append(dict(file=rel, line=ln, current_text=text, proposed_key="", context=ctx, icu_needed=icu,
                             safety_critical=safety, note="; ".join(note)))


# ---------------------------------------------------------------- Kotlin / XML
KT_STR = re.compile(r'"((?:[^"\\\n]|\\.)*)"')


def scan_kotlin(rows):
    for p in sorted((KT_ROOT / "kotlin").rglob("*.kt")):
        rel = p.relative_to(ROOT).as_posix()
        for ln, line in enumerate(p.read_text(encoding="utf-8", errors="replace").splitlines(), 1):
            s = line.strip()
            if s.startswith(("//", "*", "/*", "import", "package")): continue
            if re.search(r"Log\.[a-z]\(|\bTAG\b|getString|putExtra|getAction|Intent\(|MethodChannel|SharedPreferences|\.getString\(|\.putString\(|PendingIntent", line): continue
            for m in KT_STR.finditer(line):
                t = m.group(1)
                if len(re.findall(r"[A-Za-z]", t)) < 3: continue
                if IDENT.match(t) and " " not in t: continue
                if re.match(r"^(com\.|android\.|androidx\.|curbwatch)", t): continue
                if t in ("forbidden", "restricted", "allowed", "unknown", "DEPRECATION", "MissingPermission"): continue
                if re.match(r"^[A-Z_]{4,}$", t) or re.search(r"(Exception|Permission)\b", t) or "required" in t and "_" in t: continue
                if not (" " in t or t[:1].isupper()): continue
                icu = "$" in t
                rows.append(dict(file=rel, line=ln, current_text=t.replace('\\"', '"'), proposed_key="", context="kotlin_literal",
                                 icu_needed=icu, safety_critical=bool(SAFETY_WORDS.search(t)) or bool(SAFETY_FILES.search(rel)),
                                 note="Kotlin template: move to res/values/strings.xml with %1$s style args" if icu else "move to res/values/strings.xml"))


def scan_xml(rows):
    man = KT_ROOT / "AndroidManifest.xml"
    for ln, line in enumerate(man.read_text(encoding="utf-8").splitlines(), 1):
        m = re.search(r'android:label="([^"@][^"]*)"', line)
        if m:
            rows.append(dict(file=man.relative_to(ROOT).as_posix(), line=ln, current_text=m.group(1), proposed_key="app_name",
                             context="manifest_label", icu_needed=False, safety_critical=False,
                             note="brand name: keep untranslated in every locale but move to @string/app_name"))
    for p in sorted((KT_ROOT / "res").rglob("*.xml")):
        if p.parent.name.startswith("values-") or p.parent.name in ("xml",): continue
        rel = p.relative_to(ROOT).as_posix()
        txt = p.read_text(encoding="utf-8")
        for ln, line in enumerate(txt.splitlines(), 1):
            m = re.search(r'<string name="([^"]+)"[^>]*>(.*?)</string>', line)
            if m:
                rows.append(dict(file=rel, line=ln, current_text=m.group(2), proposed_key=m.group(1), context="android_string",
                                 icu_needed="%" in m.group(2), safety_critical=False, note="already an Android string resource"))
            m = re.search(r'android:(text|contentDescription|hint)="([^"@][^"]*)"', line)
            if m:
                rows.append(dict(file=rel, line=ln, current_text=m.group(2), proposed_key="", context=f"layout_{m.group(1)}",
                                 icu_needed=False, safety_critical=False, note="literal in layout: move to @string"))


# ---------------------------------------------------------------- keys
def assign_keys(rows):
    seen = {}
    for r in rows:
        if r["proposed_key"]:
            r["proposed_key"] = r["proposed_key"]
            continue
        base = slug(r["file"], r["current_text"], 0)
        k = base
        n = 2
        while k in seen and seen[k] != r["current_text"]:
            k = f"{base}{n}"; n += 1
        seen[k] = r["current_text"]
        r["proposed_key"] = k


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=str(ROOT / "tools/i18n/string_inventory.csv"))
    ap.add_argument("--summary", action="store_true")
    a = ap.parse_args()
    rows = []
    scan_dart(rows); scan_kotlin(rows); scan_xml(rows)
    assign_keys(rows)
    cols = ["file", "line", "current_text", "proposed_key", "context", "icu_needed", "safety_critical", "note"]
    with open(a.out, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=cols)
        w.writeheader()
        for r in rows:
            r = dict(r); r["icu_needed"] = "yes" if r["icu_needed"] else "no"; r["safety_critical"] = "yes" if r["safety_critical"] else "no"
            w.writerow(r)
    uniq = {r["current_text"] for r in rows}
    print(f"rows={len(rows)} unique_texts={len(uniq)} icu={sum(1 for r in rows if r['icu_needed'])} "
          f"safety={sum(1 for r in rows if r['safety_critical'])} files={len({r['file'] for r in rows})}")
    if a.summary:
        from collections import Counter
        c = Counter(r["file"] for r in rows)
        for f, n in c.most_common(60): print(f"{n:4d} {f}")


if __name__ == "__main__":
    main()
