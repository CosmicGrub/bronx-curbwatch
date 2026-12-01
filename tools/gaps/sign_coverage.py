#!/usr/bin/env python3
"""Sign-parser coverage report (Team K, gap item 6).

Reads a raw Socrata dump of `nfid-uabd` (Bronx rows, JSON list) and reports how many *usable* signs (same filter as the
ETL: geolocated, inside the borough box, has text/street/side) produce at least one rule, and which texts do not.
Unknown stays unknown: this tool never invents rules, it only measures the parser.

    python3 -I tools/gaps/sign_coverage.py RAW.json [--top 60] [--csv out.csv] [--json out.json]

Fetch the raw file (key-less):  see tools/gaps/README_sign_coverage.txt (one httpx loop, same query the ETL uses).
"""
from __future__ import annotations

import argparse
import collections
import csv
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "backend"))
from etl import ingest_and_parse as E  # noqa: E402


def usable_texts(rows):
    from pyproj import Transformer
    tf = Transformer.from_crs(2263, 4326, always_xy=True)
    bbox = E.BORO_BBOX["B"]
    for r in rows:
        ll = E.row_latlng(r, tf)
        text = E.pick(r, "sign_description", "signdescription", "description", "sign_text", "regulation")
        street = E.pick(r, "on_street", "main_street", "street", "on_street_name")
        if not ll or not text or not street or not E.in_bbox(ll[0], ll[1], bbox):
            continue
        side = str(E.pick(r, "side_of_street", "side", "sos") or "?").strip().upper()[:1]
        if side not in E._SIDE_NAMES:
            continue
        yield str(text)


# Texts that carry no parking regulation at all (information, bus/ped panels, orientation arrows, locator numbers).
NON_REGULATORY = re.compile(
    r"^(\s*(<->|->|<-|ARROW|\(?SUPERSEDES[^)]*\)?)\s*)*$|PAY-BY-CELL|LOCATOR|BUS (STOP|LANE)|BUS ONLY|STOP\b.*(ONLY)?|"
    r"ONE WAY|DO NOT ENTER|SCHOOL (CROSSING|ZONE|SPEED)|SPEED LIMIT|MPH|PEDESTRIAN|BIKE|CROSSWALK|CLEARANCE|"
    r"INFORMATION|\bPARK(ING)? (LOT|FIELD)\b|STREET NAME|TRUCK ROUTE|NO TURN|YIELD|LANE\b", re.I)


def classify(text: str, rules) -> str:
    if rules:
        return "parsed"
    return "no_regulation_likely" if NON_REGULATORY.search(text) else "unknown"


def report(rows):
    total = 0
    status = collections.Counter()
    by_norm: dict[str, collections.Counter] = {"unknown": collections.Counter(), "no_regulation_likely": collections.Counter()}
    for text in usable_texts(rows):
        total += 1
        st = classify(text, E.parse_sign_rules(text))
        status[st] += 1
        if st != "parsed":
            by_norm[st][E._normalise_sign(text)] += 1
    return total, status, by_norm


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("raw")
    ap.add_argument("--top", type=int, default=40)
    ap.add_argument("--csv")
    ap.add_argument("--json")
    a = ap.parse_args(argv)
    rows = json.loads(Path(a.raw).read_text())
    total, status, by_norm = report(rows)
    parsed = status["parsed"]
    print(f"usable signs: {total}")
    for k in ("parsed", "no_regulation_likely", "unknown"):
        print(f"  {k:22s} {status[k]:6d}  {100 * status[k] / total:5.1f}%")
    print(f"distinct unknown texts: {len(by_norm['unknown'])}")
    print("top unknown texts:")
    for t, n in by_norm["unknown"].most_common(a.top):
        print(f"  {n:5d}  {t[:110]}")
    if a.csv:
        with open(a.csv, "w", newline="") as f:
            w = csv.writer(f)
            w.writerow(["status", "count", "normalised_text"])
            for st in ("unknown", "no_regulation_likely"):
                for t, n in by_norm[st].most_common():
                    w.writerow([st, n, t])
    if a.json:
        Path(a.json).write_text(json.dumps({"usable": total, "status": status, "distinct_unknown": len(by_norm["unknown"])}, indent=1))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
