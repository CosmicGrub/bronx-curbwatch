"""Add per-street enforcement statistics to an existing curb pack.

Source: NYC Open Data "Parking Violations Issued - Fiscal Year N", aggregated server-side by (street, violation code, hour).
Only aggregate counts are stored: no plates, summons numbers or addresses.

The dataset id and the date window are DERIVED FROM THE CURRENT DATE (fiscal year N runs July 1 of N-1 to June 30 of N;
ids live in etl/ticket_sources.json, with a catalog lookup as fallback). The window is the current fiscal year to date, but
never shorter than MIN_WINDOW_DAYS: just after July 1 it reaches back into the previous fiscal year's dataset instead of
shipping a few days of data.

This tool FAILS LOUDLY (exit 1, message on stderr, pack left untouched) rather than ship thin or wrong data: unknown dataset,
dataset not updated recently, no rows, too few tickets/cells, or a poor street match rate. `--allow-thin` downgrades those
checks to warnings for local experiments only; never use it in the scheduled workflow.

    python -m etl.add_ticket_risk --pack ../mobile/assets/db/bronx_curbs_seed.db
        [--dataset ID[,ID]] [--from 2026-07-01] [--to 2026-12-01] [--min-cells 5000] [--min-tickets 50000]
        [--min-match-rate 0.5] [--allow-thin] [--rows-json FILE]
Exit codes: 0 ok, 1 refused (thin/unknown/stale data, or the portal could not be reached), 2 usage or local file error.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import re
import sqlite3
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from collections import defaultdict
from contextlib import closing
from pathlib import Path

PORTAL = "https://data.cityofnewyork.us"
SOURCES_JSON = Path(__file__).with_name("ticket_sources.json")
MIN_WINDOW_DAYS = 150       # a window shorter than this is not a usable sample (Dec 1 2026 = 154 days into FY2027)
MAX_STALE_DAYS = 45         # newest ticket in each dataset may lag the window end by at most this (publication lag)
MAX_PAGES = 400             # 400 x 50,000 aggregate rows; hitting it is an error, never a silent cut-off
DEFAULT_MIN_CELLS = 5000    # same floor as verify_pack --require-ticket-risk
DEFAULT_MIN_TICKETS = 50_000
DEFAULT_MIN_MATCH = 0.5     # share of Bronx tickets whose street name maps onto a pack street

# Speed-camera (36) and red-light camera (7) tickets say nothing about curb rules.
EXCLUDED_CODES = {7, 36}
MIN_CELL = 5  # k-anonymity floor: a cell with fewer than 5 tickets is never shipped (project rule: aggregates are k>=5)


class TicketRiskError(RuntimeError):
    """Raised for every condition under which we refuse to ship ticket-risk data."""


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


def fiscal_year(d: dt.date) -> int:
    """NYC fiscal year N = July 1 of N-1 .. June 30 of N."""
    return d.year + 1 if d.month >= 7 else d.year


def fiscal_year_bounds(fy: int) -> tuple[dt.date, dt.date]:
    return dt.date(fy - 1, 7, 1), dt.date(fy, 6, 30)


def default_window(today: dt.date) -> tuple[str, str]:
    """Current fiscal year to date, extended back so it is at least MIN_WINDOW_DAYS long. ISO strings (start, end)."""
    start = fiscal_year_bounds(fiscal_year(today))[0]
    if (today - start).days + 1 < MIN_WINDOW_DAYS:
        start = today - dt.timedelta(days=MIN_WINDOW_DAYS - 1)
    return start.isoformat(), today.isoformat()


def _http_json(url: str, retries: int = 4):
    headers = {"User-Agent": "BronxCurbWatch-ETL", "Accept": "application/json"}
    if os.environ.get("SOCRATA_APP_TOKEN"):
        headers["X-App-Token"] = os.environ["SOCRATA_APP_TOKEN"]
    last: Exception | None = None
    for attempt in range(retries):
        wait = 3 * (attempt + 1)
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=180) as r:
                return json.load(r)
        except urllib.error.HTTPError as e:
            last = e
            if e.code in (400, 404):
                break                       # not transient
            ra = e.headers.get("Retry-After") if e.headers else None
            if ra and ra.isdigit():
                wait = min(int(ra), 120)    # honour the server's back-off
        except Exception as e:  # noqa: BLE001
            last = e
        if attempt < retries - 1:
            time.sleep(wait)
    raise TicketRiskError(f"request failed after retries: {type(last).__name__}: {last}")


def load_sources(path: Path = SOURCES_JSON) -> dict[int, str]:
    return {int(k): v for k, v in json.loads(path.read_text())["datasets"].items()}


def discover_dataset(fy: int, fetch=_http_json) -> str | None:
    """Ask the portal catalog for 'Parking Violations Issued - Fiscal Year <fy>' (exact name match)."""
    q = urllib.parse.urlencode({"q": f"Parking Violations Issued Fiscal Year {fy}", "only": "datasets", "limit": 20})
    try:
        res = fetch(f"{PORTAL}/api/catalog/v1?{q}")
    except TicketRiskError:
        return None
    want = f"Parking Violations Issued - Fiscal Year {fy}"
    for r in res.get("results", []) if isinstance(res, dict) else []:
        if r.get("resource", {}).get("name") == want and re.fullmatch(r"[a-z0-9]{4}-[a-z0-9]{4}", r["resource"].get("id", "")):
            return r["resource"]["id"]
    return None


def datasets_for_window(start: str, end: str, sources: dict[int, str], discover=None) -> list[tuple[int, str]]:
    """[(fiscal_year, dataset_id)] covering start..end. Raises TicketRiskError naming the missing fiscal year."""
    discover = discover or discover_dataset
    out = []
    for fy in range(fiscal_year(dt.date.fromisoformat(start)), fiscal_year(dt.date.fromisoformat(end)) + 1):
        ds = sources.get(fy) or discover(fy)
        if not ds:
            raise TicketRiskError(
                f"no dataset id known for fiscal year {fy} (window {start}..{end}). Add it to etl/ticket_sources.json "
                f"(data.cityofnewyork.us, 'Parking Violations Issued - Fiscal Year {fy}') or pass --dataset.")
        out.append((fy, ds))
    return out


def check_coverage(dataset: str, start: str, end: str, county: str = "BX", fetch=_http_json) -> str:
    """Newest Bronx ticket inside the window must be recent. Returns the newest issue date (YYYY-MM-DD)."""
    q = {"$select": "max(issue_date) as mx",
         "$where": f"violation_county='{county}' AND issue_date>='{start}T00:00:00' AND issue_date<='{end}T00:00:00'"}
    res = fetch(f"{PORTAL}/resource/{dataset}.json?" + urllib.parse.urlencode(q))
    mx = (res[0].get("mx") if isinstance(res, list) and res else None) or ""
    if not mx:
        raise TicketRiskError(f"dataset {dataset} has no Bronx tickets between {start} and {end}")
    newest = mx[:10]
    if (dt.date.fromisoformat(end) - dt.date.fromisoformat(newest)).days > MAX_STALE_DAYS:
        raise TicketRiskError(f"dataset {dataset} is stale: newest ticket {newest}, window ends {end} "
                              f"(more than {MAX_STALE_DAYS} days); it may not be the right fiscal year or has stopped updating")
    return newest


def fetch_rows(dataset: str, start: str, end: str, county: str = "BX"):
    base = f"{PORTAL}/resource/{dataset}.json"
    page = 50000
    for n in range(MAX_PAGES):
        q = {
            "$select": "street_name,violation_code,substring(violation_time,1,2) as hh,substring(violation_time,5,1) as ap,count(*) as n",
            "$where": f"violation_county='{county}' AND issue_date>='{start}T00:00:00' AND issue_date<='{end}T00:00:00'",
            "$group": "street_name,violation_code,hh,ap",
            "$order": "street_name,violation_code,hh,ap",
            "$limit": str(page), "$offset": str(n * page),
        }
        batch = _http_json(base + "?" + urllib.parse.urlencode(q))
        if not isinstance(batch, list):
            raise TicketRiskError(f"unexpected response from {dataset}: {str(batch)[:120]}")
        yield from batch
        if len(batch) < page:
            return
    raise TicketRiskError(f"{dataset}: still more rows after {MAX_PAGES} pages; refusing to ship a truncated aggregate")


def check_quality(agg, matched: int, unmatched: int, min_cells: int, min_tickets: int, min_match: float) -> tuple[list[str], dict]:
    """Problems that make the result unfit to ship, plus the numbers. Cells counted as write_tables will keep them."""
    cells = sum(1 for cm in agg.values() for v in cm.values() if v >= MIN_CELL)
    total = matched + unmatched
    rate = matched / total if total else 0.0
    problems = []
    if total == 0:
        problems.append("no tickets returned for the window")
    if total < min_tickets:
        problems.append(f"only {total:,} Bronx tickets in the window (< {min_tickets:,})")
    if total and rate < min_match:
        problems.append(f"only {rate:.1%} of tickets matched a pack street (< {min_match:.0%}); street names may have changed")
    if cells < min_cells:
        problems.append(f"only {cells:,} ticket-risk cells (< {min_cells:,})")
    return problems, {"cells": cells, "tickets": total, "match_rate": rate}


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


def main(argv=None, today: dt.date | None = None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--pack", required=True)
    ap.add_argument("--dataset", default=None, help="override: dataset id, or comma-separated ids (default: derived from the window)")
    ap.add_argument("--from", dest="start", default=None, help="default: current fiscal year start, at least 150 days back")
    ap.add_argument("--to", dest="end", default=None)
    ap.add_argument("--rows-json", help="offline: read pre-aggregated rows from a JSON file instead of the API")
    ap.add_argument("--min-cells", type=int, default=DEFAULT_MIN_CELLS)
    ap.add_argument("--min-tickets", type=int, default=DEFAULT_MIN_TICKETS)
    ap.add_argument("--min-match-rate", type=float, default=DEFAULT_MIN_MATCH)
    ap.add_argument("--allow-thin", action="store_true", help="LOCAL EXPERIMENTS ONLY: downgrade refusals to warnings")
    a = ap.parse_args(argv)
    today = today or dt.date.today()
    d_start, d_end = default_window(today)
    start, end = a.start or d_start, a.end or d_end   # end=today also drops the dataset's future-dated typos

    def refuse(msg: str) -> int:
        print(f"[add_ticket_risk] FAIL: {msg}", file=sys.stderr)
        print("[add_ticket_risk] pack was NOT modified; no ticket-risk data will be shipped from this run.", file=sys.stderr)
        return 1

    try:
        if dt.date.fromisoformat(start) > dt.date.fromisoformat(end):
            return refuse(f"window start {start} is after end {end}")
        if a.rows_json:
            plan = [(0, a.dataset or "offline-rows-json")]
        elif a.dataset:
            plan = [(0, d.strip()) for d in a.dataset.split(",") if d.strip()]
        else:
            plan = datasets_for_window(start, end, load_sources())
        dataset_label = "+".join(ds for _, ds in plan)
        with closing(sqlite3.connect(a.pack)) as con:
            seg_counts: dict[str, int] = defaultdict(int)
            pack_streets: dict[str, str] = {}
            for (street,) in con.execute("SELECT street FROM curb_segments"):
                seg_counts[street] += 1
                pack_streets.setdefault(normalize_street(street), street)
            if not pack_streets:
                return refuse("the pack has no curb_segments")
            if a.rows_json:
                rows = json.load(open(a.rows_json))
            else:
                rows = []
                for fy, ds in plan:
                    lo, hi = start, end
                    if fy:
                        b0, b1 = fiscal_year_bounds(fy)
                        lo, hi = max(start, b0.isoformat()), min(end, b1.isoformat())
                    try:
                        newest = check_coverage(ds, lo, hi)
                    except TicketRiskError as e:
                        if not a.allow_thin:
                            raise
                        print(f"[add_ticket_risk] WARNING (--allow-thin): {e}", file=sys.stderr)
                    else:
                        print(f"[add_ticket_risk] {ds}: newest Bronx ticket {newest}", file=sys.stderr)
                    rows.extend(fetch_rows(ds, lo, hi))
            agg, matched, unmatched = aggregate(rows, pack_streets)
            problems, st = check_quality(agg, matched, unmatched, a.min_cells, a.min_tickets, a.min_match_rate)
            if problems:
                if not a.allow_thin:
                    return refuse("; ".join(problems))
                for p in problems:
                    print(f"[add_ticket_risk] WARNING (--allow-thin): {p}", file=sys.stderr)
            stats = write_tables(con, agg, seg_counts, f"{start}..{end}", dataset_label)
    except TicketRiskError as e:
        return refuse(str(e))
    except (OSError, ValueError, sqlite3.Error) as e:
        print(f"[add_ticket_risk] ERROR: {type(e).__name__}: {e}", file=sys.stderr)
        return 2
    print(f"[add_ticket_risk] window {start}..{end} from {dataset_label}: matched {matched:,}/{matched + unmatched:,} tickets "
          f"({st['match_rate']:.1%}) to {stats['streets']} streets, {stats['cells']} cells", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
