import base64
import json
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from cryptography.hazmat.primitives import serialization  # noqa: E402
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PrivateKey  # noqa: E402

from api import manifest_signing as ms  # noqa: E402

MANIFEST = {"generated_at": "2026-12-01T00:00:00Z", "packs": [
    {"boro_code": "B", "bytes": 123, "sha256": "ab" * 32, "built_at": None, "boro_name": "Bronx café"}]}


def keypair():
    k = Ed25519PrivateKey.generate()
    seed = base64.b64encode(k.private_bytes(serialization.Encoding.Raw, serialization.PrivateFormat.Raw,
                                            serialization.NoEncryption())).decode()
    pub = base64.b64encode(k.public_key().public_bytes(serialization.Encoding.Raw, serialization.PublicFormat.Raw)).decode()
    return k, seed, pub


def test_sign_and_verify_roundtrip():
    k, _, pub = keypair()
    signed = ms.sign_manifest(MANIFEST, k)
    assert signed["signature"]["alg"] == "ed25519" and len(signed["signature"]["key_id"]) == 16
    assert "signature" not in MANIFEST                      # input not mutated
    assert ms.verify_manifest(signed, pub)
    # survives re-serialisation with different whitespace / key order
    again = json.loads(json.dumps(signed, indent=4, sort_keys=False))
    assert ms.verify_manifest(again, pub)


def test_tamper_and_wrong_key_rejected():
    k, _, pub = keypair()
    signed = ms.sign_manifest(MANIFEST, k)
    bad = json.loads(json.dumps(signed))
    bad["packs"][0]["sha256"] = "cd" * 32
    assert not ms.verify_manifest(bad, pub)
    assert not ms.verify_manifest(signed, keypair()[2])
    no_sig = dict(MANIFEST)
    assert not ms.verify_manifest(no_sig, pub)
    wrong_alg = json.loads(json.dumps(signed))
    wrong_alg["signature"]["alg"] = "rsa"
    assert not ms.verify_manifest(wrong_alg, pub)
    garbage = json.loads(json.dumps(signed))
    garbage["signature"]["value"] = "!!!notbase64"
    assert not ms.verify_manifest(garbage, pub)
    assert not ms.verify_manifest(signed, "not-a-key")


def test_unsigned_when_no_key_and_key_loading():
    assert ms.sign_if_configured(MANIFEST, env={}) == MANIFEST
    assert ms.sign_if_configured(MANIFEST, env={ms.ENV_KEY: "  "}) == MANIFEST
    k, seed, pub = keypair()
    signed = ms.sign_if_configured(MANIFEST, env={ms.ENV_KEY: seed})
    assert ms.verify_manifest(signed, pub)
    pem = k.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()).decode()
    assert ms.verify_manifest(ms.sign_if_configured(MANIFEST, env={ms.ENV_KEY: pem}), pub)


def test_bad_key_raises_without_leaking_it():
    with pytest.raises(ms.SigningConfigError) as e:
        ms.configured_key({ms.ENV_KEY: "c2hvcnQ="})        # valid base64, wrong length
    assert "32 bytes" in str(e.value)
    with pytest.raises(ms.SigningConfigError) as e:
        ms.configured_key({ms.ENV_KEY: "SECRETSECRET!!"})
    assert "SECRETSECRET" not in str(e.value)


def test_api_serves_signed_manifest_only_when_key_set(tmp_path, monkeypatch):
    import api.main as m
    from fastapi.testclient import TestClient
    sys.path.insert(0, str(ROOT / "etl"))
    import ingest_and_parse as etl

    data = etl.fixture_data("B")
    etl.PackBuilder("B", tmp_path, "fixture-synthetic").build(
        data["signs"], data["hydrants"], data["meters"], data["permits"], data["links"], data["garages"],
        data["stops"], etl.build_overlays("B", None))
    monkeypatch.setattr(m, "PACKS_DIR", tmp_path)
    monkeypatch.setattr(m, "PULSE_DB", tmp_path / "pulse.db")
    with TestClient(m.app) as c:
        assert "signature" not in c.get("/v1/packs/manifest").json()
        _, seed, pub = keypair()
        monkeypatch.setenv(ms.ENV_KEY, seed)
        body = c.get("/v1/packs/manifest").json()
        assert ms.verify_manifest(body, pub)
        body["packs"][0]["sha256"] = "00" * 32
        assert not ms.verify_manifest(body, pub)


def test_cli_keygen_sign_verify(tmp_path, monkeypatch, capsys):
    assert ms._main(["keygen"]) == 0
    out = capsys.readouterr().out
    seed = out.split("goes in " + ms.ENV_KEY + "): ")[1].split()[0]
    pub = out.split("pin in the app):            ")[1].split()[0]
    f = tmp_path / "manifest.json"
    f.write_text(json.dumps(MANIFEST))
    monkeypatch.delenv(ms.ENV_KEY, raising=False)
    assert ms._main(["sign", str(f)]) == 2                  # no key configured
    monkeypatch.setenv(ms.ENV_KEY, seed)
    assert ms._main(["sign", str(f)]) == 0
    assert ms._main(["verify", str(f), pub]) == 0
    assert ms._main(["verify", str(f), keypair()[2]]) == 1


def test_dart_fixture_vectors_verify_with_python():
    """The Dart client test (mobile/test/manifest_signature_test.py's sibling) consumes this same fixture."""
    fx = json.loads((ROOT.parent / "mobile" / "test" / "fixtures" / "manifest_vectors.json").read_text())
    assert fx["vectors"]
    for v in fx["vectors"]:
        assert ms.verify_manifest(v["signed"], fx["public_key"]), v["name"]
        assert ms.canonical_bytes(v["signed"]).decode("ascii") == v["canonical"]
        assert not ms.verify_manifest(v["signed"], fx["other_public_key"])


def test_unusable_pem_variants_raise_config_error_not_raw_exceptions():
    k, _, _ = keypair()
    encrypted = k.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                serialization.BestAvailableEncryption(b"pw")).decode()
    for bad in (encrypted, "-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----"):
        with pytest.raises(ms.SigningConfigError):
            ms.configured_key({ms.ENV_KEY: bad})
    from cryptography.hazmat.primitives.asymmetric import rsa
    rsa_pem = rsa.generate_private_key(65537, 2048).private_bytes(
        serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8, serialization.NoEncryption()).decode()
    with pytest.raises(ms.SigningConfigError, match="not Ed25519"):
        ms.configured_key({ms.ENV_KEY: rsa_pem})


def test_canonicalisation_edge_cases_match_documented_form():
    m = {"b": 1, "a": {"z": None, "y": "café \U0001F697 \x7f \"q\" \\"}, "signature": {"junk": 1}}
    assert ms.canonical_bytes(m).decode() == \
        '{"a":{"y":"caf\\u00e9 \\ud83d\\ude97 \\u007f \\"q\\" \\\\","z":null},"b":1}'
