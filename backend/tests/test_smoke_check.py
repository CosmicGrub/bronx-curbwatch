import base64
import json
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools" / "ops"))
import smoke_check  # noqa: E402

from api import manifest_signing as ms  # noqa: E402

KEY = Ed25519PrivateKey.from_private_bytes(bytes(range(32)))
PUB = base64.b64encode(KEY.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)).decode()
NOW = datetime(2026, 12, 1, 15, 0, tzinfo=timezone.utc)


def _signed(body, serial=1796223600, valid_for=600):
    doc = dict(body)
    doc["serial"] = serial
    doc["valid_until"] = (NOW + timedelta(seconds=valid_for)).strftime("%Y-%m-%dT%H:%M:%SZ")
    return ms.sign_manifest(doc, KEY)


def _server(overrides=None, manifest=None, health=200, ready=200):
    routes = {
        "/healthz": (health, b"ok"),
        "/readyz": (ready, b"ok"),
        "/v1/status/overrides": (200, json.dumps(overrides if overrides is not None else _signed({"asp": {"suspended": False}})).encode()),
        "/v1/packs/manifest": (200, json.dumps(manifest if manifest is not None else _signed({"packs": [{"boro_code": "B"}]})).encode()),
    }
    return lambda path: routes.get(path, (404, b""))


def test_healthy_signed_server_passes_and_records_serials():
    state = {}
    assert smoke_check.run_checks(_server(), PUB, now=NOW, state=state) == []
    assert state == {"overrides": 1796223600, "manifest": 1796223600}


def test_health_and_ready_failures_are_reported():
    bad = smoke_check.run_checks(_server(health=503, ready=500), PUB, now=NOW, state={})
    assert any("/healthz returned 503" in b for b in bad) and any("/readyz returned 500" in b for b in bad)


def test_expired_document_fails():
    late = NOW + timedelta(hours=1)
    bad = smoke_check.run_checks(_server(), PUB, now=late, state={})
    assert any("expired" in b for b in bad)


def test_rolled_back_server_is_caught_by_the_state_file():
    bad = smoke_check.run_checks(_server(), PUB, now=NOW, state={"overrides": 1796223600 + 1000})
    assert any("stale_serial" in b for b in bad)


def test_forged_overrides_fail_the_signature():
    forged = _signed({"asp": {"suspended": False}})
    forged["asp"]["suspended"] = True
    bad = smoke_check.run_checks(_server(overrides=forged), PUB, now=NOW, state={})
    assert any("bad_signature" in b for b in bad)


def test_unsigned_documents_are_flagged_when_no_key_is_given():
    bad = smoke_check.run_checks(_server(overrides={"asp": {}}, manifest={"packs": [{"boro_code": "B"}]}), None, now=NOW, state={})
    assert sum("unsigned" in b for b in bad) == 2


def test_missing_bronx_pack_fails():
    bad = smoke_check.run_checks(_server(manifest=_signed({"packs": [{"boro_code": "M"}]})), PUB, now=NOW, state={})
    assert any("does not list pack B" in b for b in bad)


def test_unreachable_endpoint_is_a_failure_not_a_crash():
    bad = smoke_check.run_checks(lambda p: (503, b"<html>"), PUB, now=NOW, state={})
    assert len(bad) >= 4
