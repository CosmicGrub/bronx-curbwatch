#!/usr/bin/env python3
"""Sanity gate for a freshly built pack: refuse to publish a pack that is empty or clearly truncated.

    python etl/verify_pack.py out/bronx_curbs_seed.db [--min-segments 6000] [--min-rules 25000] [--require-ticket-risk]

Defaults are about half of the Bronx pack built on 2026-12-01 (12,104 segments, 49,752 rules, 20,534 ticket-risk cells),
so normal dataset drift passes and a half-downloaded Socrata run fails. Exit 0 = OK, 1 = failed.
"""
from __future__ import annotations

import argparse
import sqlite3
import sys
from contextlib import closing


def verify(path: str, min_segments: int, min_rules: int, require_ticket_risk: bool, min_ticket_cells: int = 5000) -> list[str]:
    problems: list[str] = []
    try:
        with closing(sqlite3.connect(f"file:{path}?mode=ro", uri=True)) as con:
            if con.execute("PRAGMA integrity_check").fetchone()[0] != "ok":
                problems.append("PRAGMA integrity_check failed")
            meta = dict(con.execute("SELECT key, value FROM meta"))
            for k in ("schema_version", "built_at", "boro_code"):
                if not meta.get(k):
                    problems.append(f"meta.{k} missing")
            n = con.execute("SELECT COUNT(*) FROM curb_segments").fetchone()[0]
            if n < min_segments:
                problems.append(f"curb_segments={n} < {min_segments}")
            r = con.execute("SELECT COUNT(*) FROM sign_rules").fetchone()[0]
            if r < min_rules:
                problems.append(f"sign_rules={r} < {min_rules}")
            if require_ticket_risk:
                try:
                    t = con.execute("SELECT COUNT(*) FROM ticket_risk").fetchone()[0]
                except sqlite3.DatabaseError:
                    t = 0
                if t < min_ticket_cells:
                    problems.append(f"ticket_risk={t} < {min_ticket_cells}")
    except sqlite3.DatabaseError as e:
        problems.append(f"unreadable pack: {e}")
    return problems


def main(argv=None) -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("pack")
    ap.add_argument("--min-segments", type=int, default=6000)
    ap.add_argument("--min-rules", type=int, default=25000)
    ap.add_argument("--require-ticket-risk", action="store_true")
    a = ap.parse_args(argv)
    problems = verify(a.pack, a.min_segments, a.min_rules, a.require_ticket_risk)
    for p in problems:
        print(f"[verify_pack] FAIL: {p}", file=sys.stderr)
    if not problems:
        print(f"[verify_pack] OK: {a.pack}")
    return 1 if problems else 0


if __name__ == "__main__":
    raise SystemExit(main())
