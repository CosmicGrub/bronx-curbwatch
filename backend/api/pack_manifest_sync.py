"""
Pack manifest + delta helpers (Agent 2 - Multi-Borough Sync & Override Systems Engineer).

The manifest tells the mobile client which borough packs exist, their SHA-256 and size so the
download can be verified end-to-end before it replaces the on-device SQLite pack.
"""
from __future__ import annotations

import hashlib
import json
import sqlite3
import threading
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Optional

PACK_FILENAMES = {
    "B": "bronx_curbs_seed.db",
    "M": "manhattan_curbs_seed.db",
    "Q": "queens_curbs_seed.db",
    "K": "brooklyn_curbs_seed.db",
    "R": "staten_island_curbs_seed.db",
}
BORO_NAMES = {"B": "Bronx", "M": "Manhattan", "Q": "Queens", "K": "Brooklyn", "R": "Staten Island"}
DELTA_TABLES = {
    "curb_segments": "segment_id",
    "sign_rules": "rule_id",
    "meter_zones": "zone_id",
    "construction_permits": "permit_id",
    "linknyc_anchors": "anchor_id",
    "garages": "garage_id",
}


def _sha256_uncached(path: Path, chunk: int = 1 << 20) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            b = f.read(chunk)
            if not b:
                break
            h.update(b)
    return h.hexdigest()


# Hashing a ~34 MB pack on every /v1/packs/manifest request wasted CPU (limitation L8). Cache the digest keyed on
# (resolved path, mtime_ns, size, inode): a replaced or rewritten pack changes at least one of them and is re-hashed.
# Bounded (oldest entry evicted) so a long-running process cannot grow it without limit.
_HASH_CACHE: dict[tuple[str, int, int, int], str] = {}
_HASH_CACHE_MAX = 32
_HASH_LOCK = threading.Lock()
hash_computations = 0  # how many times a file was actually hashed (exposed for tests)


def sha256_file(path: Path, chunk: int = 1 << 20) -> str:
    global hash_computations
    st = path.stat()
    key = (str(path.resolve()), st.st_mtime_ns, st.st_size, st.st_ino)
    with _HASH_LOCK:
        hit = _HASH_CACHE.get(key)
    if hit is not None:
        return hit
    digest = _sha256_uncached(path, chunk)
    with _HASH_LOCK:
        hash_computations += 1
        if len(_HASH_CACHE) >= _HASH_CACHE_MAX:
            _HASH_CACHE.pop(next(iter(_HASH_CACHE)))
        _HASH_CACHE[key] = digest
    return digest


def read_pack_meta(path: Path) -> dict[str, str]:
    con = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    try:
        return {k: v for k, v in con.execute("SELECT key, value FROM meta")}
    finally:
        con.close()


def build_manifest(packs_dir: Path, base_url: str = "") -> dict[str, Any]:
    packs: list[dict[str, Any]] = []
    for code, fname in PACK_FILENAMES.items():
        p = packs_dir / fname
        if not p.exists():
            continue
        try:
            meta = read_pack_meta(p)
        except sqlite3.DatabaseError:
            continue
        packs.append({
            "boro_code": code,
            "boro_name": BORO_NAMES[code],
            "filename": fname,
            "bytes": p.stat().st_size,
            "sha256": sha256_file(p),
            "schema_version": int(meta.get("schema_version", "0")),
            "built_at": meta.get("built_at"),
            "source": meta.get("source"),
            "download_path": f"{base_url}/v1/packs/download/{code}",
        })
    return {
        "generated_at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "packs": packs,
    }


def write_manifest(packs_dir: Path) -> Path:
    out = packs_dir / "manifest.json"
    out.write_text(json.dumps(build_manifest(packs_dir), indent=2))
    return out


def compute_delta(pack_path: Path, since_iso: Optional[str], max_rows: int = 20_000) -> dict[str, Any]:
    """Rows changed after `since_iso` (ISO-8601 UTC) plus tombstoned ids.

    NOT SERVED: GET /v1/curbs/delta answers 501 because this cannot give a useful result on real packs (the ETL stamps every
    row with the same build time and writes no tombstones, so the answer is "everything" or "nothing"). Kept only because
    the pack schema still has `updated_at` / `tombstones`; wire it up again only after the ETL records real per-row changes."""
    since = since_iso or "1970-01-01T00:00:00Z"
    con = sqlite3.connect(f"file:{pack_path}?mode=ro", uri=True)
    con.row_factory = sqlite3.Row
    try:
        upserts: dict[str, list[dict[str, Any]]] = {}
        total = 0
        for table in DELTA_TABLES:
            rows = [dict(r) for r in con.execute(
                f"SELECT * FROM {table} WHERE updated_at > ? ORDER BY updated_at LIMIT ?", (since, max_rows - total))]
            if rows:
                upserts[table] = rows
                total += len(rows)
            if total >= max_rows:
                break
        deletes = [dict(r) for r in con.execute(
            "SELECT table_name, row_id, deleted_at FROM tombstones WHERE deleted_at > ?", (since,))]
        built_at = con.execute("SELECT value FROM meta WHERE key='built_at'").fetchone()
        return {
            "since": since,
            "as_of": built_at[0] if built_at else None,
            "truncated": total >= max_rows,
            "upserts": upserts,
            "deletes": deletes,
        }
    finally:
        con.close()


if __name__ == "__main__":
    import argparse

    ap = argparse.ArgumentParser(description="Write manifest.json for a packs directory")
    ap.add_argument("packs_dir", type=Path)
    a = ap.parse_args()
    print(write_manifest(a.packs_dir))
