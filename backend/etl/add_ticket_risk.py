"""Add per-street enforcement statistics to an existing curb pack.

Source: NYC Open Data "Parking Violations Issued" (current fiscal year, dataset pvqr-7yc4), aggregated server-side by
(street, violation code, hour). Only aggregate counts are stored: no plates, summons numbers or addresses.

    python -m etl.add_ticket_risk --pack ../mobile/assets/db/bronx_curbs_seed.db [--dataset pvqr-7yc4] [--from 2026-07-01]
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import re
import sqlite3
import sys
import time
import urllib.parse
import urllib.request
from collections import defaultdict
from contextlib import closing

# Speed-camera (36) and red-light camera (7) tickets say nothing about curb rules.
EXCLUDED_CODES = {7, 36}
MIN_CELL = 3  # drop cells smaller than this (noise, and keeps the pack small)

_ABBR = {"AVENUE": "AVE", "STREET": "ST", "ROAD": "RD", "BOULEVARD": "BLVD", "PLACE": "PL", "DRIVE": "DR",
         "PARKWAY": "PKWY", "EXPRESSWAY": "EXPY", "TERRACE": "TER", "COURT": "CT", "LANE": "LN", "EAST": "E",
         "WEST": "W", "NORTH": "N", "SOUTH": "S"}
_DIRECTION_PREFIX = re.compile(r"^(EB|WB|NB|SB)\s+")


def normalize_street(s: str) -> str:
    """'EB BRUCKNER BLVD @ W', 'East 153rd Street', 'E 153 ST' -> comparable keys. Mirrors the app's ClosureMatcher."""
    t = s.upper().split("@")[0]
    t = _DIRECTION_PREFIX.sub("", t.strip())
    t = re.sub(r"[^A-Z0-9 ]", " ", t)
    t = re.sub(r"\b(\d+)(ST|ND|RD|TH)\b", r"\1", t)
    return " ".join(_ABBR.get(w, w) for w in t.split())


def to_hour(hh: str | None, ap: str | None) -> int | None:
    """Violation time is stored like '1145P' (hh, mm, A/P). Returns 0-23 or None when malformed."""
    if not hh or not ap or not hh.isdigit():
        return None
    h = int(hh)
    ap = ap.upper()
    if ap not in ("A", "P") or not 1 <= h <= 12:
        return None
    if ap == "A":
        return 0 if h == 12 else h
    return 12 if h == 12 else h + 12


def aggregate(rows, pack_streets: dict[str, str]):
    """rows: dicts with street_name, violation_code, hh, ap, n. Returns {pack_street: {(code, hour): n}} and match stats."""
    out: dict[str, dict[tuple[int, int], int]] = defaultdict(lambda: defaultdict(int))
    matched = unmatched = 0
    for r in rows:
        try:
            code, n = int(r["violation_code"]), int(r["n"])
        except (KeyError, ValueError, TypeError):
            continue
        if code in EXCLUDED_CODES:
            continue
        hour = to_hour(r.get("hh"), r.get("ap"))
        if hour is None:
            continue
        key = pack_streets.get(normalize_street(r.get("street_name") or ""))
        if key is None:
            unmatched += n
            continue
        matched += n
        out[key][(code, hour)] += n
    return out, matched, unmatched


def assign_levels(per_segment: dict[str, float]) -> dict[str, str]:
    """Relative to other Bronx streets in this pack: top 20% = high, bottom 40% = low, the rest typical."""
    if not per_segment:
        return {}
    ranked = sorted(per_segment, key=per_segment.get)
    n = len(ranked)
    levels = {}
    for i, k in enumerate(ranked):
        pct = i / max(n - 1, 1)
        levels[k] = "high" if pct >= 0.8 else ("low" if pct < 0.4 else "typical")
    return levels


def fetch_rows(dataset: str, start: str, end: str, county: str = "BX"):
    base = f"https://data.cityofnewyork.us/resource/{dataset}.json"
    page, offset = 50000, 0
    while True:
        q = {
            "$select": "street_name,violation_code,substring(violation_time,1,2) as hh,substring(violation_time,5,1) as ap,count(*) as n",
            "$where": f"violation_county='{county}' AND issue_date>='{start}T00:00:00' AND issue_date<='{end}T00:00:00'",
            "$group": "street_name,violation_code,hh,ap",
            "$order": "street_name,violation_code,hh,ap",
            "$limit": str(page), "$offset": str(offset),
        }
        req = urllib.request.Request(base + "?" + urllib.parse.urlencode(q), headers={"User-Agent": "BronxCurbWatch-ETL"})
        for attempt in range(4):
            try:
                with urllib.request.urlopen(req, timeout=180) as r:
                    batch = json.load(r)
                break
            except Exception:
                if attempt == 3:
                    raise
                time.sleep(3 * (attempt + 1))
        yield from batch
        if len(batch) < page:
            return
        offset += page


def write_tables(con: sqlite3.Connection, agg, seg_counts: dict[str, int], window: str, dataset: str) -> dict[str, int]:
    con.executescript("""
        DROP TABLE IF EXISTS ticket_risk; DROP TABLE IF EXISTS street_risk;
        CREATE TABLE ticket_risk(street TEXT NOT NULL, code INTEGER NOT NULL, hour INTEGER NOT NULL, n INTEGER NOT NULL,
                                 PRIMARY KEY(street, code, hour));
        CREATE TABLE street_risk(street TEXT PRIMARY KEY, total INTEGER NOT NULL, per_segment REAL NOT NULL, level TEXT NOT NULL);
    """)
    totals, per_seg = {}, {}
    cells = 0
    for street, cm in agg.items():
        kept = {k: v for k, v in cm.items() if v >= MIN_CELL}
        if not kept:
            continue
        con.executemany("INSERT INTO ticket_risk VALUES(?,?,?,?)", [(street, c, h, v) for (c, h), v in kept.items()])
        cells += len(kept)
        totals[street] = sum(kept.values())
        per_seg[street] = totals[street] / max(seg_counts.get(street, 1), 1)
    levels = assign_levels(per_seg)
    con.executemany("INSERT INTO street_risk VALUES(?,?,?,?)", [(s, totals[s], round(per_seg[s], 2), levels[s]) for s in totals])
    for k, v in {"ticket_risk_window": window, "ticket_risk_source": dataset,
                 "ticket_risk_built": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}.items():
        con.execute("INSERT OR REPLACE INTO meta(key,value) VALUES(?,?)", (k, v))
    con.commit()
    return {"streets": len(totals), "cells": cells}


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--pack", required=True)
    ap.add_argument("--dataset", default="pvqr-7yc4")
    ap.add_argument("--from", dest="start", default=None, help="default: start of the current fiscal year (July 1)")
    ap.add_argument("--to", dest="end", default=None)
    ap.add_argument("--rows-json", help="offline: read pre-aggregated rows from a JSON file instead of the API")
    a = ap.parse_args(argv)
    today = dt.date.today()
    start = a.start or f"{today.year if today.month >= 7 else today.year - 1}-07-01"
    end = a.end or today.isoformat()  # also drops the dataset's future-dated typos

    with closing(sqlite3.connect(a.pack)) as con:
        seg_counts: dict[str, int] = defaultdict(int)
        pack_streets: dict[str, str] = {}
        for (street,) in con.execute("SELECT street FROM curb_segments"):
            seg_counts[street] += 1
            pack_streets.setdefault(normalize_street(street), street)
        rows = json.load(open(a.rows_json)) if a.rows_json else fetch_rows(a.dataset, start, end)
        agg, matched, unmatched = aggregate(rows, pack_streets)
        stats = write_tables(con, agg, seg_counts, f"{start}..{end}", a.dataset)
    total = matched + unmatched
    print(f"matched {matched:,}/{total:,} tickets ({matched / max(total, 1):.1%}) to {stats['streets']} streets, {stats['cells']} cells", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
