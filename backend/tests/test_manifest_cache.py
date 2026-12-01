import os
import sqlite3
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from api import pack_manifest_sync as pms  # noqa: E402
from api.pack_manifest_sync import build_manifest, sha256_file  # noqa: E402


def _pack(path: Path, payload: bytes = b"x") -> None:
    con = sqlite3.connect(path)
    con.execute("CREATE TABLE meta (key TEXT, value TEXT)")
    con.execute("INSERT INTO meta VALUES ('schema_version','3')")
    con.execute("CREATE TABLE blob (b BLOB)")
    con.execute("INSERT INTO blob VALUES (?)", (payload * 5000,))
    con.commit()
    con.close()


def test_unchanged_pack_is_hashed_once(tmp_path):
    _pack(tmp_path / "bronx_curbs_seed.db")
    before = pms.hash_computations
    first = build_manifest(tmp_path)["packs"][0]["sha256"]
    for _ in range(5):
        assert build_manifest(tmp_path)["packs"][0]["sha256"] == first
    assert pms.hash_computations - before == 1


def test_changed_pack_is_rehashed_and_digest_is_correct(tmp_path):
    p = tmp_path / "bronx_curbs_seed.db"
    _pack(p, b"a")
    h1 = sha256_file(p)
    assert h1 == pms._sha256_uncached(p)
    p.unlink()
    _pack(p, b"b")
    before = pms.hash_computations
    h2 = sha256_file(p)
    assert h2 != h1 and h2 == pms._sha256_uncached(p)
    assert pms.hash_computations - before == 1


def test_same_size_rewrite_with_new_mtime_is_rehashed(tmp_path):
    p = tmp_path / "f.bin"
    p.write_bytes(b"A" * 1000)
    h1 = sha256_file(p)
    p.write_bytes(b"B" * 1000)
    st = p.stat()
    os.utime(p, ns=(st.st_atime_ns, st.st_mtime_ns + 5_000_000))
    assert sha256_file(p) != h1


def test_cache_is_bounded(tmp_path):
    for i in range(pms._HASH_CACHE_MAX + 10):
        f = tmp_path / f"f{i}.bin"
        f.write_bytes(bytes([i % 256]) * (i + 1))
        sha256_file(f)
    assert len(pms._HASH_CACHE) <= pms._HASH_CACHE_MAX


def test_signed_manifest_still_verifies_with_cached_hashes(tmp_path):
    import base64

    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

    from api import manifest_signing as ms

    _pack(tmp_path / "bronx_curbs_seed.db")
    build_manifest(tmp_path)  # warm the cache
    m = build_manifest(tmp_path)  # served from cache
    k = Ed25519PrivateKey.generate()
    pub = base64.b64encode(k.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)).decode()
    signed = ms.sign_manifest(m, k)
    assert ms.verify_manifest(signed, pub)
    assert signed["packs"][0]["sha256"] == pms._sha256_uncached(tmp_path / "bronx_curbs_seed.db")
