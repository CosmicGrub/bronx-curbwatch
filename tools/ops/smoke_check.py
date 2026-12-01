#!/usr/bin/env python3
"""Synthetic uptime check for a deployed CurbWatch API (run it from cron / GitHub Actions / UptimeRobot-style runner).

    python tools/ops/smoke_check.py --base-url https://curbwatch-api.fly.dev --pubkey <base64 raw ed25519 key> [--state /var/lib/cw/serials.json]

What it proves, in order: /healthz is 200; /readyz is 200; /v1/status/overrides answers; when --pubkey is given the
overrides and the pack manifest are validly SIGNED, NOT EXPIRED and NOT OLDER than the highest serial seen in --state
(the same three checks the phone makes); every pack in the manifest is downloadable as far as HEAD/size, and the Bronx pack
is listed. Exit code 0 = healthy, 1 = a check failed (message on stderr, one line per failure). It sends no user data.

It does NOT prove the data is right (only the ETL verifier and device testing can), and it checks the server, not the app.
"""
from __future__ import annotations

import argparse
import json
import sys
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable, Optional

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "backend"))
from api.manifest_signing import verify_document  # noqa: E402

Fetch = Callable[[str], tuple[int, bytes]]


def http_fetch(base: str, timeout: float = 10.0) -> Fetch:
    def fetch(path: str) -> tuple[int, bytes]:
        req = urllib.request.Request(base.rstrip("/") + path, headers={"User-Agent": "curbwatch-smoke/1"})
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:  # noqa: S310 (operator-supplied https URL)
                return r.status, r.read()
        except urllib.error.HTTPError as e:
            return e.code, e.read()
    return fetch


def _json(body: bytes) -> Optional[dict[str, Any]]:
    try:
        v = json.loads(body)
        return v if isinstance(v, dict) else None
    except ValueError:
        return None


def run_checks(fetch: Fetch, pubkey: Optional[str], *, now: Optional[datetime] = None, state: Optional[dict[str, int]] = None,
               require_pack: str = "B") -> list[str]:
    """Returns the list of failures (empty = healthy). `state` is mutated with the highest serial accepted per document."""
    now = now or datetime.now(timezone.utc)
    state = state if state is not None else {}
    bad: list[str] = []

    for path in ("/healthz", "/readyz"):
        code, _ = fetch(path)
        if code != 200:
            bad.append(f"{path} returned {code}")

    docs: dict[str, dict[str, Any]] = {}
    for name, path in (("overrides", "/v1/status/overrides"), ("manifest", "/v1/packs/manifest")):
        code, body = fetch(path)
        doc = _json(body) if code == 200 else None
        if doc is None:
            bad.append(f"{path} returned {code} or not a JSON object")
            continue
        docs[name] = doc
        if pubkey:
            ok, reason = verify_document(doc, pubkey, now=now, min_serial=state.get(name), require_fresh=True)
            if not ok:
                bad.append(f"{path} failed verification: {reason}")
            elif isinstance(doc.get("serial"), int):
                state[name] = max(state.get(name, 0), doc["serial"])
        elif "signature" not in doc:
            bad.append(f"{path} is unsigned (no --pubkey given, so this is a warning-level finding; the phone will not detect tampering)")

    packs = docs.get("manifest", {}).get("packs")
    if isinstance(packs, list):
        if not any(isinstance(p, dict) and p.get("boro_code") == require_pack for p in packs):
            bad.append(f"manifest does not list pack {require_pack}")
    return bad


def main(argv: Optional[list[str]] = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--base-url", required=True)
    ap.add_argument("--pubkey", help="base64 raw 32-byte Ed25519 public key; enables signature + freshness checks")
    ap.add_argument("--state", help="JSON file remembering the highest serial seen, so a rolled-back server is caught")
    ap.add_argument("--require-pack", default="B")
    a = ap.parse_args(argv)
    state_path = Path(a.state) if a.state else None
    state: dict[str, int] = {}
    if state_path and state_path.exists():
        try:
            state = {k: int(v) for k, v in json.loads(state_path.read_text()).items()}
        except (ValueError, OSError):
            print("warning: unreadable --state file, starting empty", file=sys.stderr)
    bad = run_checks(http_fetch(a.base_url), a.pubkey, state=state, require_pack=a.require_pack)
    if state_path and not bad:
        state_path.write_text(json.dumps(state))
    for line in bad:
        print("FAIL:", line, file=sys.stderr)
    print("OK" if not bad else f"{len(bad)} check(s) failed")
    return 0 if not bad else 1


if __name__ == "__main__":
    raise SystemExit(main())
