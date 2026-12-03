"""Security controls from research/SECURITY_PLAN.md (findings 1, 4, 5, 6, 12, 13, 15, 16): install tokens, salted/rotating hashes,
durable limits, coarse time, segment catalog, k-anonymous admin-only flagged feed, env-gated docs/metrics, fail-closed signing,
pack download caps, pinned base image."""
import base64
import json
import sqlite3
import subprocess
import sys
import time
from pathlib import Path

import pytest
from fastapi import FastAPI
from fastapi.testclient import TestClient

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from api import hardening, report_guard  # noqa: E402
from api.pack_manifest_sync import PACK_FILENAMES  # noqa: E402

SECRET = "unit-test-secret-A"


def guard(**kw):
    kw.setdefault("secrets_list", [SECRET])
    return report_guard.ReportGuard(**kw)


def boot(tmp_path, monkeypatch, db="r.db", **guard_kw):
    import api.main as m
    monkeypatch.setattr(m, "PACKS_DIR", tmp_path)
    monkeypatch.setattr(m, "PULSE_DB", tmp_path / db)
    monkeypatch.setattr(m, "GUARD", guard(**guard_kw))
    return m, TestClient(m.app)


def rep(c, seg="segAAA001", kind="rule_wrong", who="install-0001", token=None):
    h = {"X-Install-Token": token} if token else {}
    return c.post("/v1/reports", json={"segment_id": seg, "kind": kind, "reporter": who}, headers=h)


# ---------------------------------------------------------------------------------------------------------------- tokens

def test_report_requires_install_token_bound_to_reporter(tmp_path, monkeypatch, strict_guard):
    m, client = boot(tmp_path, monkeypatch)
    with client as c:
        assert rep(c).status_code == 401                                   # no token
        assert rep(c, token="v1.garbage").status_code == 401               # forged token
        t = c.post("/v1/installs", json={"install_id": "install-0001"})
        assert t.status_code == 201 and t.json()["token"].startswith("v1.")
        tok = t.json()["token"]
        assert rep(c, token=tok).status_code == 202
        assert rep(c, who="install-0002", token=tok).status_code == 401    # token is bound to its install id
        assert tok not in c.get("/v1/reports", params={"segment_id": "segAAA001"}).text


def test_token_is_secret_dependent_and_supports_rotation(tmp_path):
    a, b = guard(secrets_list=["s1"]), guard(secrets_list=["s2"])
    tok = a.mint_token("install-0001")
    assert a.token_valid(tok, "install-0001") and not b.token_valid(tok, "install-0001")
    rotated = guard(secrets_list=["s2", "s1"])           # new active secret, old one still verifies
    assert rotated.token_valid(tok, "install-0001") and rotated.mint_token("install-0001") != tok
    assert not guard(secrets_list=[]).token_valid(tok, "install-0001")


def test_production_without_secret_fails_closed(tmp_path, monkeypatch, strict_guard):
    m, client = boot(tmp_path, monkeypatch, secrets_list=[])
    monkeypatch.setattr(m, "GUARD", report_guard.ReportGuard(secrets_list=[]))
    with client as c:
        assert c.post("/v1/installs", json={"install_id": "install-0001"}).status_code == 503
        assert rep(c).status_code == 503


def test_attestation_placeholder_fails_closed(tmp_path, monkeypatch, strict_guard):
    m, client = boot(tmp_path, monkeypatch, attestation_mode="required")
    with client as c:
        r = c.post("/v1/installs", json={"install_id": "install-0001", "attestation": "anything"})
        assert r.status_code == 403
    assert report_guard.verify_attestation("x", "install-0001") is False


def test_registration_is_capped_per_network_durably(tmp_path, monkeypatch, strict_guard):
    m, client = boot(tmp_path, monkeypatch, installs_per_ip_daily=3)
    with client as c:
        codes = [c.post("/v1/installs", json={"install_id": f"install-{i:04d}"}).status_code for i in range(5)]
        assert codes == [201, 201, 201, 429, 429]
    m.GUARD = guard(installs_per_ip_daily=3)                         # restart: same database, new objects
    with TestClient(m.app) as c:
        assert c.post("/v1/installs", json={"install_id": "install-9999"}).status_code == 429


# ----------------------------------------------------------------------------------------------- hashing / time / limits

def test_stored_reporter_is_salted_scoped_and_not_the_old_unsalted_hash(tmp_path, monkeypatch):
    import hashlib
    m, client = boot(tmp_path, monkeypatch, "h.db", token_required=False)
    with client as c:
        assert rep(c, seg="segAAA001").status_code == 202
        assert rep(c, seg="segBBB001").status_code == 202
        assert rep(c, seg="segAAA001", kind="sign_missing").status_code == 202
    rows = sqlite3.connect(tmp_path / "h.db").execute("SELECT segment_id, kind, reporter FROM reports").fetchall()
    old = hashlib.sha256(b"install-0001").hexdigest()[:32]
    assert all(r[2] != old for r in rows) and all(r[2] != "install-0001" for r in rows)
    by = {(s, k): h for s, k, h in rows}
    assert by[("segAAA001", "rule_wrong")] != by[("segBBB001", "rule_wrong")]          # not linkable across segments
    assert by[("segAAA001", "rule_wrong")] == by[("segAAA001", "sign_missing")]       # dedupe key stays stable on a segment
    assert guard(secrets_list=["other"]).reporter_hash("segAAA001", "install-0001") != by[("segAAA001", "rule_wrong")]


def test_daily_keys_rotate_and_counter_tables_are_purged(tmp_path, monkeypatch):
    g = guard()
    assert g.daily_install_key(1, "install-0001") != g.daily_install_key(2, "install-0001")
    assert g.ip_key(1, "report", "203.0.113.5") != g.ip_key(2, "report", "203.0.113.5")
    m, client = boot(tmp_path, monkeypatch, "p.db", token_required=False)
    with client as c:
        assert rep(c).status_code == 202
    con = sqlite3.connect(tmp_path / "p.db")
    assert con.execute("SELECT COUNT(*) FROM ip_daily").fetchone()[0] == 1
    assert con.execute("SELECT COUNT(*) FROM report_daily").fetchone()[0] == 1
    dump = json.dumps(con.execute("SELECT * FROM ip_daily").fetchall())
    assert "testclient" not in dump                                    # the network is stored only as a keyed hash
    m.cleanup_expired(int(time.time()) + 2 * 86400)                    # two days later
    assert con.execute("SELECT COUNT(*) FROM ip_daily").fetchone()[0] == 0
    assert con.execute("SELECT COUNT(*) FROM report_daily").fetchone()[0] == 0


def test_timestamps_are_hour_rounded(tmp_path, monkeypatch):
    m, client = boot(tmp_path, monkeypatch, "t.db", token_required=False)
    with client as c:
        assert rep(c).status_code == 202
    (created,) = sqlite3.connect(tmp_path / "t.db").execute("SELECT created FROM reports").fetchone()
    assert created % 3600 == 0 and 0 <= time.time() - created < 3600 + 5
    assert report_guard.coarse_hour(7384) == 7200


def test_per_install_daily_limit_is_durable(tmp_path, monkeypatch):
    m, client = boot(tmp_path, monkeypatch, "d.db", token_required=False, reports_per_ip_daily=0)
    m.GUARD.report_daily_limit = 3
    with client as c:
        codes = [rep(c, seg=f"seg{i:05d}").status_code for i in range(5)]
        assert codes == [202, 202, 202, 429, 429]
        # a rejected vote leaves no row behind
        assert sqlite3.connect(tmp_path / "d.db").execute("SELECT COUNT(*) FROM reports").fetchone()[0] == 3


# ---------------------------------------------------------------------------------------------------------- segment ids

def test_unknown_segment_ids_are_rejected_and_tables_stay_empty(tmp_path, monkeypatch, strict_catalog):
    m, client = boot(tmp_path, monkeypatch, "s.db", token_required=False)
    monkeypatch.setattr(m, "SEGMENTS", report_guard.StaticCatalog({"realSeg001"}))
    with client as c:
        assert rep(c, seg="junkSeg001").status_code == 422
        assert c.post("/v1/pulse/departures", json={"segment_id": "junkSeg002"}).status_code == 422
        assert rep(c, seg="realSeg001").status_code == 202
        assert c.post("/v1/pulse/departures", json={"segment_id": "realSeg001"}).status_code == 202
    con = sqlite3.connect(tmp_path / "s.db")
    assert con.execute("SELECT segment_id FROM reports").fetchall() == [("realSeg001",)]
    assert con.execute("SELECT segment_id FROM departures").fetchall() == [("realSeg001",)]


def test_catalog_reads_pack_and_fails_closed_without_one(tmp_path, monkeypatch, strict_catalog):
    m, client = boot(tmp_path, monkeypatch, "c.db", token_required=False)
    monkeypatch.setattr(m, "SEGMENTS", report_guard.SegmentCatalog(lambda: tmp_path))
    with client as c:
        assert rep(c, seg="packSeg001").status_code == 503                 # no pack: nothing can be validated
        pack = tmp_path / PACK_FILENAMES["B"]
        with sqlite3.connect(pack) as con:
            con.execute("CREATE TABLE curb_segments(segment_id TEXT PRIMARY KEY)")
            con.execute("INSERT INTO curb_segments VALUES('packSeg001')")
        assert rep(c, seg="packSeg001").status_code == 202
        assert rep(c, seg="packSeg002").status_code == 422


# ------------------------------------------------------------------------------------------------------------- flagged

def _seed(tmp_path, n, kind="rule_wrong", seg="segFLAG01"):
    con = sqlite3.connect(tmp_path / "f.db")
    now = int(time.time())
    for i in range(n):
        con.execute("INSERT INTO reports VALUES(?,?,?,?)", (seg, kind, f"hash{i:03d}", now))
    con.commit()
    con.close()


def test_flagged_is_admin_only_paged_and_k_anonymous(tmp_path, monkeypatch):
    import api.main as m
    m, client = boot(tmp_path, monkeypatch, "f.db")
    H = {"Authorization": "Bearer test-admin-token"}
    with client as c:
        assert c.get("/v1/reports/flagged").status_code == 401
        assert c.get("/v1/reports/flagged", headers={"Authorization": "Bearer nope"}).status_code == 401
        _seed(tmp_path, 4)
        assert c.get("/v1/reports/flagged", headers=H).json()["segments"] == []        # 4 < k
        _seed(tmp_path, 5, seg="segFLAG02")
        r = c.get("/v1/reports/flagged", headers=H).json()
        assert [s["segment_id"] for s in r["segments"]] == ["segFLAG02"]
        assert r["segments"][0]["by_kind"] == {"rule_wrong": 5} and r["k_anonymity_min"] == 5
        assert r["segments"][0]["last_reported"].endswith("T00:00:00Z")                 # day-rounded
        assert c.get("/v1/reports/flagged", params={"limit": 101}, headers=H).status_code == 422
        assert c.get("/v1/reports/flagged", params={"offset": 5000}, headers=H).status_code == 422
        # an operator cannot lower k below 5 through the env (module floor), only raise it
        assert m.FLAGGED_MIN_REPORTERS >= 5
        monkeypatch.setattr(m, "FLAGGED_MIN_REPORTERS", 6)
        assert c.get("/v1/reports/flagged", headers=H).json()["segments"] == []


def test_flagged_disabled_without_admin_token(tmp_path, monkeypatch):
    m, client = boot(tmp_path, monkeypatch, "f.db")
    monkeypatch.setattr(m, "ADMIN_TOKEN", "")
    with client as c:
        assert c.get("/v1/reports/flagged", headers={"Authorization": "Bearer "}).status_code == 404
        assert c.get("/v1/reports/flagged").status_code == 404


# ------------------------------------------------------------------------------------------- docs / metrics / signing

def _run_app(env_extra, code):
    import os
    env = {k: v for k, v in os.environ.items() if not k.startswith("CURBWATCH_")}
    env.update({"CURBWATCH_RATE_LIMIT_ENABLED": "0", "CURBWATCH_PULSE_DB": "/tmp/_cw_sec_test.db", "CURBWATCH_PACKS_DIR": "/tmp"})
    env.update(env_extra)
    return subprocess.run([sys.executable, "-c", code], cwd=ROOT, env=env, capture_output=True, text=True, timeout=60)


def _key():
    from cryptography.hazmat.primitives import serialization
    from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey
    k = Ed25519PrivateKey.generate()
    return base64.b64encode(k.private_bytes(serialization.Encoding.Raw, serialization.PrivateFormat.Raw,
                                            serialization.NoEncryption())).decode()


PROBE = ("from fastapi.testclient import TestClient\nimport api.main as m\n"
         "c = TestClient(m.app)\n"
         "print([c.get(p).status_code for p in ('/docs','/redoc','/openapi.json','/metrics')], "
         "c.get('/metrics', headers={'Authorization':'Bearer tok'}).status_code)")


def test_production_hides_docs_and_metrics_and_requires_signing_key():
    base = {"CURBWATCH_ENV": "production"}
    r = _run_app(base, PROBE)
    assert r.returncode != 0 and "CURBWATCH_MANIFEST_SIGNING_KEY" in r.stderr           # refuses to start unsigned
    r = _run_app({**base, "CURBWATCH_MANIFEST_SIGNING_KEY": _key()}, PROBE)
    assert r.returncode == 0, r.stderr
    assert r.stdout.strip() == "[404, 404, 404, 404] 404"                                # nothing exposed, metrics 404 without a token
    r = _run_app({**base, "CURBWATCH_MANIFEST_SIGNING_KEY": _key(), "CURBWATCH_METRICS_TOKEN": "tok"}, PROBE)
    assert r.stdout.strip() == "[404, 404, 404, 401] 200"                                # token turns metrics on; docs stay off
    r = _run_app({**base, "CURBWATCH_ALLOW_UNSIGNED": "1"}, PROBE)                       # explicit, logged opt-out
    assert r.returncode == 0 and "UNSIGNED" in r.stdout + r.stderr


def test_default_env_is_production_and_development_keeps_docs():
    r = _run_app({}, PROBE)                                                              # CURBWATCH_ENV unset -> production
    assert r.returncode != 0
    r = _run_app({"CURBWATCH_ENV": "development"}, PROBE)
    assert r.returncode == 0 and r.stdout.strip().startswith("[200, 200, 200, 200]")


def test_unusable_signing_key_stops_startup(monkeypatch):
    monkeypatch.setenv("CURBWATCH_MANIFEST_SIGNING_KEY", "not-a-key")
    with pytest.raises(Exception):
        hardening.install(FastAPI(), packs_dir=lambda: Path("."), db_path=lambda: Path("x.db"),
                          settings=hardening.Settings(production=True))


def test_production_install_without_key_raises(monkeypatch):
    monkeypatch.delenv("CURBWATCH_MANIFEST_SIGNING_KEY", raising=False)
    monkeypatch.delenv("CURBWATCH_ALLOW_UNSIGNED", raising=False)
    with pytest.raises(RuntimeError):
        hardening.install(FastAPI(), packs_dir=lambda: Path("."), db_path=lambda: Path("x.db"),
                          settings=hardening.Settings(production=True))
    hardening.install(FastAPI(), packs_dir=lambda: Path("."), db_path=lambda: Path("x.db"),
                      settings=hardening.Settings(production=False))                     # development: allowed


# ------------------------------------------------------------------------------------------------ delta / download

def test_delta_serves_no_data_and_is_signed_when_a_key_is_configured(tmp_path, monkeypatch):
    from api import manifest_signing as ms
    m, client = boot(tmp_path, monkeypatch)
    with client as c:
        r = c.get("/v1/curbs/delta")
        assert r.status_code == 501 and r.json()["supported"] is False and "signature" not in r.json()
        monkeypatch.setenv(ms.ENV_KEY, _key())
        r = c.get("/v1/curbs/delta")
        assert r.status_code == 501 and r.json()["signature"]["alg"] == "ed25519" and "serial" in r.json()


def _pack(tmp_path, size=2048):
    (tmp_path / PACK_FILENAMES["B"]).write_bytes(b"x" * size)


def test_download_daily_cap_and_resume_and_size_cap(tmp_path, monkeypatch):
    m, client = boot(tmp_path, monkeypatch, "dl.db", downloads_per_ip_daily=3)
    _pack(tmp_path)
    with client as c:
        assert [c.get("/v1/packs/download/B").status_code for _ in range(5)] == [200, 200, 200, 429, 429]
        # ranged requests count too: exempting "resumed" ones let `Range: bytes=1-` fetch the whole file past the cap
        for rng in ("bytes=1024-", "bytes=1-", " bytes = 1-"):
            assert c.get("/v1/packs/download/B", headers={"Range": rng}).status_code == 429, rng
        monkeypatch.setattr(m, "MAX_PACK_BYTES", 100)
        assert c.get("/v1/packs/download/B").status_code == 503


def test_resume_within_the_allowance_still_works(tmp_path, monkeypatch):
    _m, client = boot(tmp_path, monkeypatch, "dl2.db", downloads_per_ip_daily=3)
    _pack(tmp_path)
    with client as c:
        assert c.get("/v1/packs/download/B").status_code == 200
        r = c.get("/v1/packs/download/B", headers={"Range": "bytes=1024-"})  # an interrupted transfer picks up where it stopped
        assert r.status_code == 206 and len(r.content) == 1024


def test_download_cap_is_durable_across_restart(tmp_path, monkeypatch):
    m, client = boot(tmp_path, monkeypatch, "dl2.db", downloads_per_ip_daily=1)
    _pack(tmp_path)
    with client as c:
        assert c.get("/v1/packs/download/B").status_code == 200
    m.GUARD = guard(downloads_per_ip_daily=1)
    with TestClient(m.app) as c:
        assert c.get("/v1/packs/download/B").status_code == 429


def test_manifest_uses_configured_public_base_url(tmp_path, monkeypatch):
    m, client = boot(tmp_path, monkeypatch)
    with client as c:
        monkeypatch.setattr(m, "PUBLIC_BASE_URL", "")
        monkeypatch.setattr(m, "build_manifest", lambda d, base: {"packs": [{"download_path": base}]})
        assert c.get("/v1/packs/manifest", headers={"Host": "evil.example"}).json()["packs"][0]["download_path"] == "http://evil.example"
        monkeypatch.setattr(m, "PUBLIC_BASE_URL", "https://api.example.org")
        assert c.get("/v1/packs/manifest", headers={"Host": "evil.example"}).json()["packs"][0]["download_path"] == "https://api.example.org"


# ------------------------------------------------------------------------------------------------------ Dockerfile pin

def test_dockerfile_base_image_is_pinned_by_digest():
    sys.path.insert(0, str(ROOT / "scripts"))
    import check_dockerfile_pin as chk
    assert chk.unpinned((ROOT / "Dockerfile").read_text()) == []
    assert chk.unpinned("FROM python:3.12-slim\n") != []
    assert chk.unpinned("FROM python:3.12@sha256:REPLACE_WITH_DIGEST\n") != []
    assert chk.unpinned("FROM python:3.12@sha256:" + "a" * 64 + " AS build\nFROM build\n") == []
    assert subprocess.run([sys.executable, str(ROOT / "scripts" / "check_dockerfile_pin.py")]).returncode == 0
