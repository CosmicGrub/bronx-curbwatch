#!/usr/bin/env python3
"""Pack validation: one place for every check a CurbWatch SQLite pack must pass before it is published or installed.

    python etl/verify_pack.py out/bronx_curbs_seed.db [--min-segments 6000] [--min-rules 25000] [--require-ticket-risk]
        [--min-schema 3] [--max-schema 3] [--expect-boro B] [--min-built-at 2026-12-01T00:00:00Z]
        [--manifest out/manifest.json] [--quick] [--json] [--asp-calendar data/asp_calendar.json]

Checks (each failure is one line in the result list):
  * integrity     PRAGMA integrity_check (or quick_check with --quick), file opens read-only
  * schema        required tables and columns exist; meta has schema_version / built_at / boro_code
  * version       min_schema <= meta.schema_version <= max_schema (an app that only understands schema N must refuse N+1);
                  built_at parses, is not in the future, and is not older than --min-built-at (rollback guard)
  * boro          meta.boro_code is a known borough, and equals --expect-boro when given
  * row counts    absolute floors (segments, rules, ticket-risk cells) AND, when meta.stats records `rows_<table>`, the real
                  count must equal it (catches a truncated or half-written copy that still opens)
  * references    no sign_rules row points at a missing curb segment
  * manifest      with --manifest: size, SHA-256, schema_version and built_at must match the manifest entry for this borough
The floors default to about half of the Bronx pack built on 2026-12-01 (12,104 segments, 49,752 rules, 20,534 ticket-risk
cells), so normal dataset drift passes and a half-downloaded Socrata run fails. Exit 0 = OK, 1 = failed. Warnings (for example
a short ASP calendar) never change the exit code.

Reuse from Python (the app team can port the same list): `inspect_pack(path)` returns the facts, `verify(path, ...)` returns
the list of problems (empty = valid). Standard library only.

Pack compression (measured 2026-12-01 on the shipped bronx_curbs_seed.db, 33,882,112 bytes raw):
    gzip -9   7,287,971 bytes (4.6x)        xz -9   3,806,460 bytes (8.9x)
The app asset is stored raw on purpose (SQLite must be openable in place); do not change it without an app-side decompress
step. Compression only pays for transfer: if the server ever serves `.gz`/`.xz`, the manifest must carry the digest of the
compressed bytes AND of the decompressed pack, and the client must verify both and then run these checks on the result.
"""
from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import sqlite3
import sys
from contextlib import closing
from pathlib import Path
from typing import Any, Optional

SUPPORTED_SCHEMA_MIN = 3        # keep in step with SCHEMA_VERSION in ingest_and_parse.py (a test enforces it)
SUPPORTED_SCHEMA_MAX = 3
KNOWN_BOROS = {"B", "M", "Q", "K", "R"}
REQUIRED_META = ("schema_version", "built_at", "boro_code")
# table -> columns the app reads. Extra tables/columns are fine (ticket_risk, street_risk are optional add-ons).
REQUIRED_COLUMNS: dict[str, tuple[str, ...]] = {
    "meta": ("key", "value"),
    "curb_segments": ("segment_id", "boro_code", "street", "side_label", "lat", "lng"),
    "sign_rules": ("rule_id", "segment_id", "category", "priority", "days_mask", "start_min", "end_min", "raw_text"),
    "hydrants": ("hydrant_id", "lat", "lng"),
    "meter_zones": ("zone_id", "segment_id"),
    "overlays": ("overlay_id", "kind", "polygon_json"),
    "tombstones": ("table_name", "row_id", "deleted_at"),
}
CALENDAR_MIN_DAYS = 90


def _parse_ts(value: Any) -> Optional[dt.datetime]:
    try:
        return dt.datetime.strptime(str(value), "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=dt.timezone.utc)
    except ValueError:
        return None


def sha256_file(path: str, chunk: int = 1 << 20) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while b := f.read(chunk):
            h.update(b)
    return h.hexdigest()


def inspect_pack(path: str, quick: bool = False) -> dict[str, Any]:
    """Facts about a pack, read-only. Never raises for a bad pack: returns {'error': ...} instead."""
    info: dict[str, Any] = {"path": path}
    try:
        with closing(sqlite3.connect(f"file:{path}?mode=ro", uri=True)) as con:
            info["integrity"] = con.execute("PRAGMA quick_check" if quick else "PRAGMA integrity_check").fetchone()[0]
            info["meta"] = dict(con.execute("SELECT key, value FROM meta"))
            tables = {n for (n,) in con.execute("SELECT name FROM sqlite_master WHERE type='table'")}
            info["columns"] = {t: [c[1] for c in con.execute(f"PRAGMA table_info({t})")] for t in tables}   # noqa: S608
            info["rows"] = {t: con.execute(f"SELECT COUNT(*) FROM {t}").fetchone()[0] for t in sorted(tables)}   # noqa: S608
            if {"sign_rules", "curb_segments"} <= tables:
                info["orphan_rules"] = con.execute(
                    "SELECT COUNT(*) FROM sign_rules WHERE segment_id NOT IN (SELECT segment_id FROM curb_segments)").fetchone()[0]
    except sqlite3.Error as e:
        info["error"] = f"{type(e).__name__}: {e}"
    return info


def _scalar(path: str, sql: str) -> int:
    import sqlite3
    con = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    try:
        return int(con.execute(sql).fetchone()[0] or 0)
    finally:
        con.close()


def verify(path: str, min_segments: int, min_rules: int, require_ticket_risk: bool, min_ticket_cells: int = 5000, *,
           min_schema: int = SUPPORTED_SCHEMA_MIN, max_schema: int = SUPPORTED_SCHEMA_MAX, expect_boro: Optional[str] = None,
           min_built_at: Optional[str] = None, manifest_entry: Optional[dict] = None, quick: bool = False,
           check_stats: bool = True, now: Optional[dt.datetime] = None) -> list[str]:
    """Returns the list of problems; empty means the pack is valid."""
    info = inspect_pack(path, quick)
    if "error" in info:
        return [f"unreadable pack: {info['error']}"]
    problems: list[str] = []
    if info["integrity"] != "ok":
        problems.append(f"PRAGMA {'quick' if quick else 'integrity'}_check failed: {str(info['integrity'])[:80]}")
    meta, rows, cols = info["meta"], info["rows"], info["columns"]

    for k in REQUIRED_META:
        if not meta.get(k):
            problems.append(f"meta.{k} missing")
    for table, need in REQUIRED_COLUMNS.items():
        if table not in cols:
            problems.append(f"table {table} missing")
        else:
            missing = [c for c in need if c not in cols[table]]
            if missing:
                problems.append(f"table {table} lacks column(s) {', '.join(missing)}")

    sv = meta.get("schema_version", "")
    if sv:
        if not sv.isdigit():
            problems.append(f"meta.schema_version not an integer: {sv[:20]!r}")
        elif not min_schema <= int(sv) <= max_schema:
            problems.append(f"schema_version={sv} outside supported range {min_schema}..{max_schema}")
    built = meta.get("built_at", "")
    if built:
        ts = _parse_ts(built)
        now = now or dt.datetime.now(dt.timezone.utc)
        if ts is None:
            problems.append(f"meta.built_at not ISO-8601 UTC: {built[:30]!r}")
        else:
            if ts > now + dt.timedelta(days=1):
                problems.append(f"built_at {built} is in the future")
            if min_built_at:
                floor = _parse_ts(min_built_at)
                if floor is None:
                    problems.append(f"min_built_at {min_built_at!r} is not YYYY-MM-DDTHH:MM:SSZ")
                elif ts < floor:
                    problems.append(f"built_at {built} is older than {min_built_at} (rollback?)")
    boro = meta.get("boro_code", "")
    if boro and boro not in KNOWN_BOROS:
        problems.append(f"meta.boro_code {boro!r} is not one of {sorted(KNOWN_BOROS)}")
    if expect_boro and boro and boro != expect_boro:
        problems.append(f"meta.boro_code={boro} but {expect_boro} expected")

    n = rows.get("curb_segments", 0)
    if n < min_segments:
        problems.append(f"curb_segments={n} < {min_segments}")
    r = rows.get("sign_rules", 0)
    if r < min_rules:
        problems.append(f"sign_rules={r} < {min_rules}")
    if n >= 1000:
        # A full Bronx build must carry the flood flags: a refresh that skips the step would quietly ship 0 flood-prone blocks.
        if not meta.get("flood_flags_built_at"):
            problems.append("meta.flood_flags_built_at missing (run etl.add_flood_flags)")
        else:
            flagged = _scalar(path, "SELECT COUNT(*) FROM curb_segments WHERE flood_prone = 1")
            if flagged < max(1, int(n * 0.005)):
                problems.append(f"flood_prone={flagged} of {n} blocks (< 0.5%): flood flags look empty")
    if require_ticket_risk:
        t = rows.get("ticket_risk", 0)
        if t < min_ticket_cells:
            problems.append(f"ticket_risk={t} < {min_ticket_cells}")
    if rows.get("ticket_risk", 0):
        # Project rule: anything aggregated from tickets is k>=5 (no cell, and no street total, below 5).
        low = _scalar(path, "SELECT COUNT(*) FROM ticket_risk WHERE n < 5")
        if low:
            problems.append(f"ticket_risk has {low} cells with n < 5 (k>=5 rule)")
        if rows.get("street_risk", 0):
            lowt = _scalar(path, "SELECT COUNT(*) FROM street_risk WHERE total < 5")
            if lowt:
                problems.append(f"street_risk has {lowt} streets with total < 5 (k>=5 rule)")
    if check_stats and meta.get("stats"):
        try:
            stats = json.loads(meta["stats"])
        except ValueError:
            stats = None
            problems.append("meta.stats is not valid JSON")
        for k, want in (stats or {}).items():
            if k.startswith("rows_") and k[5:] in rows and rows[k[5:]] != want:
                problems.append(f"{k[5:]} has {rows[k[5:]]} rows but meta.stats says {want}")
    if info.get("orphan_rules"):
        problems.append(f"{info['orphan_rules']} sign_rules row(s) reference a missing curb segment")

    if manifest_entry is not None:
        size = Path(path).stat().st_size
        if manifest_entry.get("bytes") != size:
            problems.append(f"manifest bytes={manifest_entry.get('bytes')} but file is {size}")
        if manifest_entry.get("sha256") != sha256_file(path):
            problems.append("manifest sha256 does not match the file")
        if manifest_entry.get("schema_version") not in (None, int(sv) if sv.isdigit() else sv):
            problems.append(f"manifest schema_version={manifest_entry.get('schema_version')} but pack says {sv}")
        if manifest_entry.get("built_at") not in (None, built):
            problems.append(f"manifest built_at={manifest_entry.get('built_at')} but pack says {built}")
    return problems


def calendar_days_left(path: str, today: Optional[dt.date] = None) -> Optional[int]:
    """Days from today to the last date in the ASP calendar JSON; None if the file is absent/empty/unreadable."""
    try:
        dates = [dt.date.fromisoformat(e["date"]) for e in json.loads(Path(path).read_text() or "[]")]
    except (OSError, ValueError, KeyError, TypeError):
        return None
    return ((max(dates) - (today or dt.date.today())).days) if dates else None


def calendar_warning(path: str, today: Optional[dt.date] = None) -> Optional[str]:
    left = calendar_days_left(path, today)
    if left is None:
        return f"ASP calendar {path} missing or unreadable (only the statutory holiday table will apply)"
    if left < CALENDAR_MIN_DAYS:
        return (f"ASP calendar {path} has {left} day(s) left (< {CALENDAR_MIN_DAYS}); run etl/sync_asp_calendar.py"
                if left >= 0 else f"ASP calendar {path} ended {-left} day(s) ago; run etl/sync_asp_calendar.py")
    return None


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="Validate a CurbWatch pack")
    ap.add_argument("pack")
    ap.add_argument("--min-segments", type=int, default=6000)
    ap.add_argument("--min-rules", type=int, default=25000)
    ap.add_argument("--require-ticket-risk", action="store_true")
    ap.add_argument("--min-ticket-cells", type=int, default=5000)
    ap.add_argument("--min-schema", type=int, default=SUPPORTED_SCHEMA_MIN)
    ap.add_argument("--max-schema", type=int, default=SUPPORTED_SCHEMA_MAX)
    ap.add_argument("--expect-boro")
    ap.add_argument("--min-built-at", help="reject an older pack, e.g. the installed pack's built_at (YYYY-MM-DDTHH:MM:SSZ)")
    ap.add_argument("--manifest", help="manifest.json to check size/sha256/schema/built_at against (entry for the pack's borough)")
    ap.add_argument("--quick", action="store_true", help="PRAGMA quick_check instead of integrity_check")
    ap.add_argument("--json", action="store_true", help="print a machine-readable report on stdout")
    ap.add_argument("--asp-calendar", default=str(Path(__file__).resolve().parent.parent / "data" / "asp_calendar.json"),
                    help="warn (never fail) when this ASP calendar has under 90 days left; '' disables")
    a = ap.parse_args(argv)

    entry = None
    if a.manifest:
        try:
            packs = json.loads(Path(a.manifest).read_text())["packs"]
            boro = inspect_pack(a.pack, True).get("meta", {}).get("boro_code")
            entry = next((p for p in packs if p.get("boro_code") == boro), None)
            if entry is None:
                print(f"[verify_pack] FAIL: no manifest entry for borough {boro!r}", file=sys.stderr)
                return 1
        except (OSError, ValueError, KeyError, TypeError) as e:
            print(f"[verify_pack] FAIL: cannot read manifest: {type(e).__name__}", file=sys.stderr)
            return 1
    problems = verify(a.pack, a.min_segments, a.min_rules, a.require_ticket_risk, a.min_ticket_cells,
                      min_schema=a.min_schema, max_schema=a.max_schema, expect_boro=a.expect_boro,
                      min_built_at=a.min_built_at, manifest_entry=entry, quick=a.quick)
    warnings = [w for w in [calendar_warning(a.asp_calendar) if a.asp_calendar else None] if w]
    for w in warnings:
        print(f"[verify_pack] WARN: {w}", file=sys.stderr)
    if a.json:
        info = inspect_pack(a.pack, True)
        print(json.dumps({"ok": not problems, "problems": problems, "warnings": warnings,
                          "meta": {k: info.get("meta", {}).get(k) for k in REQUIRED_META},
                          "rows": info.get("rows")}, indent=2))
    for p in problems:
        print(f"[verify_pack] FAIL: {p}", file=sys.stderr)
    if not problems and not a.json:
        print(f"[verify_pack] OK: {a.pack}")
    return 1 if problems else 0


if __name__ == "__main__":
    raise SystemExit(main())
