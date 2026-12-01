import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "etl"))
sys.path.insert(0, str(ROOT))

import ingest_and_parse as etl  # noqa: E402
import verify_pack  # noqa: E402
from api.pack_manifest_sync import build_manifest, write_manifest  # noqa: E402


def _build(tmp_path):
    d = etl.fixture_data("B")
    return etl.PackBuilder("B", tmp_path, "fixture-synthetic").build(
        d["signs"], d["hydrants"], d["meters"], d["permits"], d["links"], d["garages"], d["stops"], etl.build_overlays("B", None))


def test_verify_pack_gate(tmp_path):
    p = _build(tmp_path)
    assert verify_pack.verify(str(p), 10, 10, False) == []
    assert any("curb_segments" in x for x in verify_pack.verify(str(p), 10_000, 10, False))
    assert any("ticket_risk" in x for x in verify_pack.verify(str(p), 10, 10, True))     # fixture has no ticket-risk table
    bad = tmp_path / "bad.db"
    bad.write_bytes(b"not sqlite" * 100)
    assert verify_pack.verify(str(bad), 1, 1, False)
    assert verify_pack.main([str(p), "--min-segments", "10", "--min-rules", "10"]) == 0
    assert verify_pack.main([str(bad)]) == 1


def test_manifest_cli_matches_file_hash(tmp_path):
    import hashlib
    p = _build(tmp_path)
    out = write_manifest(tmp_path)
    import json
    m = json.loads(out.read_text())
    assert m["packs"][0]["sha256"] == hashlib.sha256(p.read_bytes()).hexdigest()
    assert m["packs"][0]["bytes"] == p.stat().st_size == build_manifest(tmp_path)["packs"][0]["bytes"]
