"""
Abuse controls and privacy primitives for the anonymous write endpoints (community reports, departure pulses, pack downloads).

Threat model (see research/SECURITY_PLAN.md findings 4, 5, 6, 13):
    * a script minting fake "distinct installs" to fake the 3-reporter confirmation or to fill the tables
    * a leaked database being used to rebuild a device's movement trail (unsalted hash, exact timestamps)
    * a network hammering the 34 MB pack download

What this module provides (stdlib + SQLite only, no new dependency):
    install token      HMAC-SHA256 over the install id with a server secret. Only the server can mint one (POST /v1/installs),
                       so a client cannot pick its own identity. The token is sent as `X-Install-Token` and must match the
                       `reporter` id in the body. ATTESTATION HOOK: `verify_attestation()` is where Play Integrity / App Attest
                       belongs; today it is a placeholder that fails closed, so CURBWATCH_ATTESTATION_MODE=required cannot be
                       switched on by accident before a real verifier exists. Until then registration is bounded by durable
                       per-network daily caps, which raises the cost of fake installs but does NOT prove a genuine app.
    salted hashes      the stored reporter value is HMAC(pepper, segment|install): it cannot be recomputed without the server
                       secret and it is different for every segment, so rows of one device on different segments cannot be linked.
                       The daily-limit key is HMAC(pepper, utc-day|install) in a separate table that holds only counters and is
                       purged after the day ends (rotating: no cross-day link, no link to the report rows).
    durable limits     per-network daily counters live in SQLite (survive restarts and multiple workers). Keys are
                       HMAC(pepper, day|scope|ip), so no address is stored, and a new key space starts every UTC day.
    coarse time        report timestamps are floored to the hour before storage.
    segment catalog    segment ids are accepted only if they exist in a built pack (curb_segments), so junk ids cannot fill tables.

Secrets (env):
    CURBWATCH_REPORT_SECRET        comma separated; first = active (mints tokens and keys hashes), the rest only verify tokens.
                                   Required in production (reports/installs answer 503 without it). In development an
                                   ephemeral random secret is generated per process (tokens die on restart).
    CURBWATCH_REPORT_TOKEN_REQUIRED  1|0  default 1
    CURBWATCH_ATTESTATION_MODE     none|required  default none
    CURBWATCH_REPORTS_PER_IP_DAILY, CURBWATCH_INSTALLS_PER_IP_DAILY, CURBWATCH_DOWNLOADS_PER_IP_DAILY   0 = off
"""
from __future__ import annotations

import base64
import hashlib
import hmac
import os
import secrets
import sqlite3
import time
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Iterable, Optional

from api.pack_manifest_sync import PACK_FILENAMES

HOUR = 3600


def _env_int(name: str, default: int) -> int:
    raw = os.environ.get(name, "").strip()
    try:
        return max(0, int(raw)) if raw else default
    except ValueError:
        return default


def _env_flag(name: str, default: bool) -> bool:
    raw = os.environ.get(name, "").strip().lower()
    return default if not raw else raw in ("1", "true", "yes", "on")


def coarse_hour(ts: int) -> int:
    """Floor to the hour: the server never stores the exact moment of a report."""
    return ts - ts % HOUR


def utc_day(ts: float) -> int:
    return int(ts // 86400)


def verify_attestation(attestation: Optional[str], install_id: str) -> bool:
    """PLACEHOLDER. Replace with Play Integrity (Android) / App Attest (iOS) server-side verification, bound to `install_id`.
    Returns False for everything, so CURBWATCH_ATTESTATION_MODE=required rejects all registrations until this is implemented."""
    return False


@dataclass
class ReportGuard:
    secrets_list: list = field(default_factory=list)      # raw secret strings; [0] is active
    token_required: bool = True
    attestation_mode: str = "none"
    reports_per_ip_daily: int = 100
    installs_per_ip_daily: int = 10
    downloads_per_ip_daily: int = 20
    report_daily_limit: int = 20

    @classmethod
    def from_env(cls, production: bool) -> "ReportGuard":
        secs = [s.strip() for s in os.environ.get("CURBWATCH_REPORT_SECRET", "").split(",") if s.strip()]
        if not secs and not production:
            secs = [secrets.token_urlsafe(32)]            # development only: never a guessable default
        return cls(secrets_list=secs,
                   token_required=_env_flag("CURBWATCH_REPORT_TOKEN_REQUIRED", True),
                   attestation_mode=("required" if os.environ.get("CURBWATCH_ATTESTATION_MODE", "none").strip().lower() == "required" else "none"),
                   reports_per_ip_daily=_env_int("CURBWATCH_REPORTS_PER_IP_DAILY", 100),
                   installs_per_ip_daily=_env_int("CURBWATCH_INSTALLS_PER_IP_DAILY", 10),
                   downloads_per_ip_daily=_env_int("CURBWATCH_DOWNLOADS_PER_IP_DAILY", 20))

    # ---- key derivation (domain separated so one leaked derived key does not expose the others) ----------------------
    @property
    def configured(self) -> bool:
        return bool(self.secrets_list)

    def _key(self, label: str, secret: Optional[str] = None) -> bytes:
        s = (secret if secret is not None else self.secrets_list[0]).encode()
        return hmac.new(s, b"curbwatch|" + label.encode(), hashlib.sha256).digest()

    def _mac(self, label: str, message: str, secret: Optional[str] = None) -> bytes:
        return hmac.new(self._key(label, secret), message.encode(), hashlib.sha256).digest()

    # ---- install token ----------------------------------------------------------------------------------------------
    def mint_token(self, install_id: str) -> str:
        return "v1." + base64.urlsafe_b64encode(self._mac("token", install_id)).decode().rstrip("=")

    def token_valid(self, token: Optional[str], install_id: str) -> bool:
        if not token or not self.configured:
            return False
        for s in self.secrets_list:                       # any listed secret verifies (rotation); only [0] mints
            want = "v1." + base64.urlsafe_b64encode(self._mac("token", install_id, s)).decode().rstrip("=")
            if hmac.compare_digest(token.encode(), want.encode()):
                return True
        return False

    # ---- salted, scoped identifiers ---------------------------------------------------------------------------------
    def reporter_hash(self, segment_id: str, install_id: str) -> str:
        """Stored per vote. Same install + same segment -> same value (dedupe works across kinds); other segments differ."""
        return self._mac("reporter", f"{segment_id}|{install_id}").hex()[:32]

    def daily_install_key(self, day: int, install_id: str) -> str:
        return self._mac("daily-install", f"{day}|{install_id}").hex()[:32]

    def ip_key(self, day: int, scope: str, ip: str) -> str:
        return self._mac("ip", f"{day}|{scope}|{ip}").hex()[:32]


SCHEMA = (
    # Counters only. `k` is a keyed hash that changes every UTC day; rows of past days are deleted by cleanup.
    "CREATE TABLE IF NOT EXISTS ip_daily(k TEXT NOT NULL, day INTEGER NOT NULL, n INTEGER NOT NULL, PRIMARY KEY(k, day))",
    "CREATE TABLE IF NOT EXISTS report_daily(k TEXT NOT NULL, day INTEGER NOT NULL, n INTEGER NOT NULL, PRIMARY KEY(k, day))",
)


def ensure_schema(con: sqlite3.Connection) -> None:
    for stmt in SCHEMA:
        con.execute(stmt)


def _bump(con: sqlite3.Connection, table: str, key: str, day: int, limit: int) -> bool:
    """Atomic 'count one unless already at limit'. limit <= 0 means unlimited (no row written)."""
    if limit <= 0:
        return True
    cur = con.execute(f"INSERT INTO {table}(k,day,n) VALUES(?,?,1) ON CONFLICT(k,day) DO UPDATE SET n=n+1 WHERE n<?",   # noqa: S608 literal table
                      (key, day, limit))
    return cur.rowcount == 1


def hit_ip(con: sqlite3.Connection, guard: ReportGuard, scope: str, ip: str, limit: int, now: float) -> bool:
    ensure_schema(con)
    day = utc_day(now)
    return _bump(con, "ip_daily", guard.ip_key(day, scope, ip), day, limit)


def hit_install(con: sqlite3.Connection, guard: ReportGuard, install_id: str, now: float) -> bool:
    ensure_schema(con)
    day = utc_day(now)
    return _bump(con, "report_daily", guard.daily_install_key(day, install_id), day, guard.report_daily_limit)


def purge_counters(con: sqlite3.Connection, now: float) -> int:
    """Delete every counter of a finished UTC day. Returns rows removed."""
    ensure_schema(con)
    day = utc_day(now)
    n = 0
    for t in ("ip_daily", "report_daily"):
        n += con.execute(f"DELETE FROM {t} WHERE day < ?", (day,)).rowcount   # noqa: S608 literal table
    return n


class SegmentCatalog:
    """Set of valid segment ids read from the built packs (curb_segments). Reloaded when a pack file changes.
    An empty catalog (no pack built yet) rejects everything: reports cannot be validated, so they are not accepted."""

    def __init__(self, packs_dir: Callable[[], Path]) -> None:
        self._packs_dir = packs_dir
        self._sig: tuple = ()
        self._ids: frozenset = frozenset()

    def _load(self) -> frozenset:
        d = Path(self._packs_dir())
        files = [d / f for f in PACK_FILENAMES.values() if (d / f).is_file()]
        sig = tuple((str(p), p.stat().st_mtime_ns, p.stat().st_size) for p in files)
        if sig == self._sig:
            return self._ids
        ids: set = set()
        for p in files:
            try:
                con = sqlite3.connect(f"file:{p}?mode=ro", uri=True, timeout=2)
                try:
                    ids.update(r[0] for r in con.execute("SELECT segment_id FROM curb_segments"))
                finally:
                    con.close()
            except sqlite3.Error:
                continue
        self._sig, self._ids = sig, frozenset(ids)
        return self._ids

    def available(self) -> bool:
        return bool(self._load())

    def __contains__(self, segment_id: str) -> bool:
        return segment_id in self._load()


class AllowAllCatalog:
    """Test helper / explicit opt-out: accepts any well-formed id."""

    def available(self) -> bool:
        return True

    def __contains__(self, segment_id: str) -> bool:
        return True


class StaticCatalog:
    def __init__(self, ids: Iterable[str]) -> None:
        self._ids = frozenset(ids)

    def available(self) -> bool:
        return bool(self._ids)

    def __contains__(self, segment_id: str) -> bool:
        return segment_id in self._ids
