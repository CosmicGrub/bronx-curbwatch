import sqlite3
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "etl"))
import ingest_and_parse as etl  # noqa: E402
import add_sign_notices as asn  # noqa: E402


def _signs():
    base = dict(street="MAIN ST", from_street="A AVE", to_street="B AVE", side="N", lat=40.85, lng=-73.9)
    return [
        {**base, "text": "NO PARKING 8AM-6PM MON THRU FRI"},          # parsed into a rule
        {**base, "text": "SOME UNKNOWN REGULATORY SIGN TEXT"},         # verify_on_sign
        {**base, "street": "OTHER ST", "text": "NO PARKING 8AM-6PM MON THRU FRI"},  # clean block
    ]


def test_counts_only_unreadable_signs():
    res = asn.counts_by_segment("B", _signs())
    res.pop("__all__")
    assert len(res) == 1, "only the block with the unreadable sign gets a row"
    (kinds,) = res.values()
    assert kinds == {"verify_on_sign": 1}


def test_apply_writes_table_and_refuses_poor_match(tmp_path):
    out = etl.PackBuilder("B", tmp_path, "fixture-synthetic")
    data = etl.fixture_data("B")
    pack = out.build(data["signs"], data["hydrants"], data["meters"], data["permits"], data["links"], data["garages"], data["stops"], [])
    con = sqlite3.connect(pack)
    n_before = con.execute("SELECT COUNT(*) FROM curb_segments").fetchone()[0]
    con.close()
    signs = [{"street": s.street, "from_street": s.from_street, "to_street": s.to_street, "side": s.side, "text": s.text} for s in data["signs"]]
    total, matched, with_notes = asn.apply(pack, "B", signs)
    assert total == n_before and matched == total
    with pytest.raises(ValueError):
        asn.apply(pack, "B", [{"street": "ZZZ", "from_street": "", "to_street": "", "side": "N", "text": "X"}])
    con = sqlite3.connect(pack)
    assert con.execute("SELECT COUNT(*) FROM sign_notices").fetchone()[0] >= 0
    con.close()


def test_builder_writes_the_same_table(tmp_path):
    data = etl.fixture_data("B")
    pack = etl.PackBuilder("B", tmp_path, "fixture-synthetic").build(
        data["signs"], data["hydrants"], data["meters"], data["permits"], data["links"], data["garages"], data["stops"], [])
    con = sqlite3.connect(pack)
    assert [r[1] for r in con.execute("PRAGMA table_info(sign_notices)")] == ["segment_id", "kind", "n"]
    con.close()


SEED = Path(__file__).resolve().parents[2] / "mobile" / "assets" / "db" / "bronx_curbs_seed.db"


def test_shipped_seed_notices_are_consistent():
    con = sqlite3.connect(SEED)
    try:
        assert con.execute("SELECT COUNT(*) FROM sign_notices").fetchone()[0] > 0
        assert {r[0] for r in con.execute("SELECT DISTINCT kind FROM sign_notices")} <= {"verify_on_sign", "parking_orientation"}
        assert con.execute("SELECT COUNT(*) FROM sign_notices WHERE n < 1").fetchone()[0] == 0
        orphans = con.execute("SELECT COUNT(*) FROM sign_notices WHERE segment_id NOT IN (SELECT segment_id FROM curb_segments)").fetchone()[0]
        assert orphans == 0
        # counts only: no sign text, plates or addresses in the table
        assert [r[1] for r in con.execute("PRAGMA table_info(sign_notices)")] == ["segment_id", "kind", "n"]
    finally:
        con.close()
