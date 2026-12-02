"""Add the per-segment "signs we could not read" table to an existing curb pack.

New packs get this table from `ingest_and_parse.py`. This tool brings an already built pack up to date without rebuilding it:
it downloads the borough's sign rows again, groups them exactly as the pack builder does (street, from, to, side), classifies each
sign with `sign_classes.classify_sign`, and stores only counts per segment for the kinds that need a note
(`verify_on_sign`, `parking_orientation`). No plates, no addresses, no personal data: sign texts are not stored.

    python -m etl.add_sign_notices --pack ../mobile/assets/db/bronx_curbs_seed.db --borough B
        [--signs-json FILE]   (offline: a JSON list of {street, from_street, to_street, side, text}; used by tests)
Exit codes: 0 ok, 1 refused (too few segments matched, or no signs), 2 usage or local file error.
"""
from __future__ import annotations

import argparse
import json
import os
import sqlite3
import sys
from pathlib import Path

try:
    from . import ingest_and_parse as E
    from . import sign_classes as SC
except ImportError:  # run from the etl folder
    import ingest_and_parse as E  # type: ignore[no-redef]
    import sign_classes as SC  # type: ignore[no-redef]

MIN_MATCH_RATE = 0.9  # share of the pack's segments that must be found again in the downloaded signs


def counts_by_segment(boro: str, signs: list[dict]) -> dict[str, dict[str, int]]:
    """{segment_id: {kind: n}} for signs that need a note. Uses the builder's own grouping and id scheme."""
    groups: dict[tuple[str, str, str, str], list[str]] = {}
    for s in signs:
        key = (E.norm_street(s["street"]), E.norm_street(s.get("from_street")), E.norm_street(s.get("to_street")), s["side"])
        groups.setdefault(key, []).append(s["text"])
    out: dict[str, dict[str, int]] = {}
    seen: set[str] = set()
    for key, texts in groups.items():
        sid = E._sid(boro, *key)
        seen.add(sid)
        c: dict[str, int] = {}
        for t in texts:
            k = SC.classify_sign(t).kind
            if k in (SC.VERIFY, SC.ORIENTATION):
                c[k] = c.get(k, 0) + 1
        if c:
            out[sid] = c
    out["__all__"] = {sid: 0 for sid in seen}  # type: ignore[assignment]
    return out


def apply(pack: Path, boro: str, signs: list[dict], min_match: float = MIN_MATCH_RATE) -> tuple[int, int, int]:
    """Write the table. Returns (segments in pack, segments matched, segments with notices). Raises ValueError when refused."""
    con = sqlite3.connect(pack)
    try:
        pack_ids = {r[0] for r in con.execute("SELECT segment_id FROM curb_segments")}
        res = counts_by_segment(boro, signs)
        seen = set(res.pop("__all__"))  # type: ignore[arg-type]
        matched = pack_ids & seen
        if not pack_ids or len(matched) / len(pack_ids) < min_match:
            raise ValueError(f"only {len(matched)} of {len(pack_ids)} pack segments found in the downloaded signs (need {min_match:.0%})")
        con.execute("CREATE TABLE IF NOT EXISTS sign_notices(segment_id TEXT NOT NULL, kind TEXT NOT NULL, n INTEGER NOT NULL, PRIMARY KEY(segment_id, kind))")
        con.execute("DELETE FROM sign_notices")
        n_seg = 0
        for sid, c in res.items():
            if sid not in pack_ids:
                continue
            n_seg += 1
            for kind, n in c.items():
                con.execute("INSERT INTO sign_notices VALUES(?,?,?)", (sid, kind, n))
        con.execute("INSERT OR REPLACE INTO meta(key, value) VALUES('sign_notices_built_at', ?)", (E._now_iso(),))
        con.commit()
        con.execute("VACUUM")
        return len(pack_ids), len(matched), n_seg
    finally:
        con.close()


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description="Add sign_notices to a curb pack")
    ap.add_argument("--pack", type=Path, required=True)
    ap.add_argument("--borough", default="B", choices=sorted(E.PACK_FILENAMES))
    ap.add_argument("--signs-json", type=Path, default=None)
    args = ap.parse_args(argv)
    if not args.pack.exists():
        print(f"no such pack: {args.pack}", file=sys.stderr)
        return 2
    if args.signs_json:
        signs = json.loads(args.signs_json.read_text())
    else:
        rows, fetched, skipped = E.fetch_signs(args.borough, E.Fetcher(os.environ.get("SOCRATA_APP_TOKEN")))
        print(f"[notices] signs: {len(rows)} usable / {fetched} fetched", file=sys.stderr)
        signs = [{"street": r.street, "from_street": r.from_street, "to_street": r.to_street, "side": r.side, "text": r.text} for r in rows]
    if not signs:
        print("no signs to classify", file=sys.stderr)
        return 1
    try:
        total, matched, with_notices = apply(args.pack, args.borough, signs)
    except ValueError as e:
        print(f"refused: {e}", file=sys.stderr)
        return 1
    print(f"[notices] pack segments {total}, matched {matched}, with at least one note {with_notices}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
