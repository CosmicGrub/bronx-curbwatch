"""
Bronx CurbWatch API  (Agent 2)

    uvicorn api.main:app --host 0.0.0.0 --port 8000

Endpoints
    GET  /healthz
    GET  /v1/status/overrides            ASP / meter suspensions, NWS snow+flood, stadium / TFR lockouts
    GET  /v1/packs/manifest              available borough packs (B/M/Q/K/R) with SHA-256
    GET  /v1/packs/download/{boro}       stream a pack (supports Range via FileResponse)
    GET  /v1/curbs/delta                 NOT SUPPORTED: always 501 "full pack only" (see delta())
    POST /v1/pulse/departures            anonymous "someone just left this blockface" ping
    GET  /v1/pulse/departures            recent departures for a segment

Data sources
    * ASP/holiday calendar: statutory holiday rules computed locally and extended by an optional
      JSON file (CURBWATCH_ASP_CALENDAR_JSON) that operators fill from NYC 311 / DOT notices.
      An optional live JSON feed (NYC_ASP_FEED_URL) of [{date,type,name}] is merged when set.
    * Weather: api.weather.gov active alerts for the Bronx (no key; User-Agent required).
    * Stadium: MLB StatsAPI Yankees home schedule; the FAA stadium TFR window (game -1h .. +1h
      standing 3-nautical-mile restriction) is derived from the same schedule.
"""
from __future__ import annotations

import asyncio
import hmac
import json
import os
import sqlite3
import time
from contextlib import asynccontextmanager, closing
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Optional
from zoneinfo import ZoneInfo

import httpx
from fastapi import FastAPI, Header, HTTPException, Query, Request
from fastapi.responses import FileResponse, JSONResponse
from pydantic import BaseModel, Field, field_validator

from api import hardening, report_guard
from api.manifest_signing import sign_if_configured, stamp_freshness
from api.pack_manifest_sync import BORO_NAMES, PACK_FILENAMES, build_manifest

NYC = ZoneInfo("America/New_York")
PACKS_DIR = Path(os.environ.get("CURBWATCH_PACKS_DIR", "out"))
PULSE_DB = Path(os.environ.get("CURBWATCH_PULSE_DB", "pulse.db"))
ASP_CAL_PATH = Path(os.environ.get("CURBWATCH_ASP_CALENDAR_JSON", "data/asp_calendar.json"))
ASP_FEED_URL = os.environ.get("NYC_ASP_FEED_URL")
NWS_UA = os.environ.get("NWS_USER_AGENT", "BronxCurbWatch/1.0 (ops@example.com)")
OVERRIDES_TTL = int(os.environ.get("OVERRIDES_TTL_SECONDS", "300"))
# How long a client may keep trusting one overrides document (and signature). Default 2 x TTL, never past NYC midnight.
MANIFEST_VALID_SECONDS = int(os.environ.get("MANIFEST_VALID_SECONDS", "900"))  # a manifest is fetched live, never cached by the phone
OVERRIDES_VALID_SECONDS = int(os.environ.get("OVERRIDES_VALID_SECONDS", str(max(2 * OVERRIDES_TTL, 60))))
ASP_CALENDAR_MIN_DAYS = 90
BRONX_POINT = "40.8448,-73.8648"
# Pack serving caps. A pack is ~34 MB; refuse to serve anything past the cap (a corrupt or runaway build must not become a bandwidth bomb).
MAX_PACK_BYTES = int(os.environ.get("CURBWATCH_MAX_PACK_BYTES", str(200 * 1024 * 1024)))
PUBLIC_BASE_URL = os.environ.get("CURBWATCH_PUBLIC_BASE_URL", "").strip().rstrip("/")   # manifest download_path base; else the Host header
FLAGGED_MIN_REPORTERS = max(5, int(os.environ.get("CURBWATCH_FLAGGED_MIN_REPORTERS", "5")))   # k-anonymity floor; env can only raise it
FLAGGED_MAX_LIMIT = 100
FLAGGED_MAX_OFFSET = 1000
ADMIN_TOKEN = os.environ.get("CURBWATCH_ADMIN_TOKEN", "")

SNOW_EVENTS = ("winter storm", "blizzard", "snow", "ice storm", "winter weather")
FLOOD_EVENTS = ("flood", "flash flood", "coastal flood")

# Storage caps. Both tables take anonymous input, so each has a hard row ceiling on top of its TTL.
REPORTS_MAX_ROWS = int(os.environ.get("CURBWATCH_REPORTS_MAX_ROWS", "200000"))
DEPARTURES_MAX_ROWS = int(os.environ.get("CURBWATCH_DEPARTURES_MAX_ROWS", "500000"))
CLEANUP_INTERVAL_S = int(os.environ.get("CURBWATCH_CLEANUP_INTERVAL_SECONDS", "3600"))
DEPARTURE_BUCKET_S = 300
DEPARTURE_MIN_K = int(os.environ.get("CURBWATCH_DEPARTURE_MIN_K", "5"))   # k floor: smaller counts are never published
DEPARTURE_KEEP_BUCKETS = 12 * 6          # 6 hours


def _connect() -> sqlite3.Connection:
    """One short-lived connection per operation. busy_timeout makes concurrent writers (2 workers, thread pool) wait
    instead of failing with 'database is locked'; synchronous=NORMAL is the safe pairing for WAL."""
    con = sqlite3.connect(PULSE_DB, timeout=10)
    con.execute("PRAGMA synchronous=NORMAL")
    return con


def cleanup_expired(now: Optional[int] = None) -> tuple[int, int]:
    """Drop expired reports and departure buckets. Returns (reports_deleted, departures_deleted). Idempotent."""
    now = int(time.time()) if now is None else now
    with closing(_connect()) as con:
        r = con.execute("DELETE FROM reports WHERE created < ?", (now - REPORT_TTL_S,)).rowcount
        d = con.execute("DELETE FROM departures WHERE bucket < ?", (now // DEPARTURE_BUCKET_S - DEPARTURE_KEEP_BUCKETS,)).rowcount
        report_guard.purge_counters(con, now)      # finished-day limit counters: nothing linkable survives the day
        con.commit()
    return r, d


def _table_full(con: sqlite3.Connection, table: str, cap: int) -> bool:
    """True when `table` already holds `cap` rows. Bounded scan, so it stays cheap at the cap."""
    return con.execute(f"SELECT COUNT(*) FROM (SELECT 1 FROM {table} LIMIT ?)", (cap,)).fetchone()[0] >= cap   # noqa: S608 table is a literal


# --------------------------------------------------------------------------------------
# Tiny TTL cache
# --------------------------------------------------------------------------------------

class TTLCache:
    def __init__(self) -> None:
        self._d: dict[str, tuple[float, Any]] = {}
        self._lock = asyncio.Lock()

    async def get_or_set(self, key: str, ttl: float, producer):
        now = time.monotonic()
        hit = self._d.get(key)
        if hit and hit[0] > now:
            return hit[1]
        async with self._lock:
            hit = self._d.get(key)
            if hit and hit[0] > time.monotonic():
                return hit[1]
            val = await producer()
            now = time.monotonic()
            for k in [k for k, (exp, _) in self._d.items() if exp <= now]:     # drop expired entries (keys include a date)
                del self._d[k]
            self._d[key] = (now + ttl, val)
            return val


cache = TTLCache()


# --------------------------------------------------------------------------------------
# Holiday calendar
# --------------------------------------------------------------------------------------

def _nth_weekday(year: int, month: int, weekday: int, n: int) -> date:
    d = date(year, month, 1)
    d += timedelta(days=(weekday - d.weekday()) % 7)
    return d + timedelta(weeks=n - 1)


def _last_weekday(year: int, month: int, weekday: int) -> date:
    d = date(year + (month == 12), (month % 12) + 1, 1) - timedelta(days=1)
    return d - timedelta(days=(d.weekday() - weekday) % 7)


def _observed(d: date) -> date:
    return d + timedelta(days=1) if d.weekday() == 6 else d  # Sunday -> Monday


def statutory_holidays(year: int) -> dict[date, dict[str, str]]:
    """
    Federal / NYC legal holidays.  type=MAJOR: ASP and meters suspended.  type=ASP_ONLY: ASP suspended,
    meters stay in effect.  Religious-observance suspensions vary by year: supply them through the
    operator calendar JSON (CURBWATCH_ASP_CALENDAR_JSON), which always wins over this table.
    """
    h: dict[date, dict[str, str]] = {}

    def add(d: date, name: str, typ: str) -> None:
        h[d] = {"name": name, "type": typ}

    add(_observed(date(year, 1, 1)), "New Year's Day", "MAJOR")
    add(_nth_weekday(year, 1, 0, 3), "Martin Luther King Jr. Day", "ASP_ONLY")
    add(_nth_weekday(year, 2, 0, 3), "Presidents' Day", "ASP_ONLY")
    add(_last_weekday(year, 5, 0), "Memorial Day", "ASP_ONLY")
    add(_observed(date(year, 6, 19)), "Juneteenth", "ASP_ONLY")
    add(_observed(date(year, 7, 4)), "Independence Day", "ASP_ONLY")
    add(_nth_weekday(year, 9, 0, 1), "Labor Day", "ASP_ONLY")
    add(_nth_weekday(year, 10, 0, 2), "Columbus / Indigenous Peoples' Day", "ASP_ONLY")
    add(_observed(date(year, 11, 11)), "Veterans Day", "ASP_ONLY")
    add(_nth_weekday(year, 11, 3, 4), "Thanksgiving", "MAJOR")
    add(_observed(date(year, 12, 25)), "Christmas Day", "MAJOR")
    return h


def load_operator_calendar() -> dict[date, dict[str, str]]:
    out: dict[date, dict[str, str]] = {}
    try:
        for e in json.loads(ASP_CAL_PATH.read_text() or "[]"):
            out[date.fromisoformat(e["date"])] = {"name": e.get("name", "ASP suspension"),
                                                   "type": e.get("type", "ASP_ONLY").upper()}
    except FileNotFoundError:
        pass
    except (ValueError, KeyError, TypeError) as e:
        print(f"[api] bad ASP calendar JSON ({ASP_CAL_PATH}): {e}")
    return out


def asp_calendar_days_remaining(today: date, cal: Optional[dict[date, dict[str, str]]] = None) -> Optional[int]:
    """Days from `today` to the last entry of the operator ASP calendar (None when the file is missing/empty).
    Negative = the calendar is already exhausted and only the statutory table is in effect."""
    cal = load_operator_calendar() if cal is None else cal
    return (max(cal) - today).days if cal else None


def warn_if_calendar_short(today: date) -> Optional[str]:
    left = asp_calendar_days_remaining(today)
    if left is None or left >= ASP_CALENDAR_MIN_DAYS:
        return None
    msg = (f"ASP calendar {ASP_CAL_PATH} has {left} day(s) left (< {ASP_CALENDAR_MIN_DAYS}); run etl/sync_asp_calendar.py. "
           "After it ends only the statutory holiday table applies (no DOT-announced extra suspensions).") if left >= 0 else \
          f"ASP calendar {ASP_CAL_PATH} ended {-left} day(s) ago; only the statutory holiday table applies. Run etl/sync_asp_calendar.py."
    print(f"[api] WARNING: {msg}")
    return msg


async def fetch_feed_calendar(client: httpx.AsyncClient) -> dict[date, dict[str, str]]:
    if not ASP_FEED_URL:
        return {}
    try:
        r = await client.get(ASP_FEED_URL, timeout=8.0)
        r.raise_for_status()
        return {date.fromisoformat(e["date"]): {"name": e.get("name", "ASP suspension"),
                                                 "type": e.get("type", "ASP_ONLY").upper()} for e in r.json()}
    except Exception as e:  # noqa: BLE001
        print(f"[api] ASP feed failed: {type(e).__name__}")
        return {}


def school_in_session(d: date, closures: dict[date, dict[str, str]]) -> bool:
    """Heuristic DOE calendar: weekdays from the first Thursday after Labor Day through June 26,
    excluding known holidays and the winter recess (Dec 24 - Jan 1) and mid-winter/spring breaks supplied
    through the operator calendar (type SCHOOL_CLOSED)."""
    if d.weekday() >= 5:
        return False
    labor = _nth_weekday(d.year, 9, 0, 1)
    start = labor + timedelta(days=(3 - labor.weekday()) % 7 + (3 if (3 - labor.weekday()) % 7 == 0 else 0))
    if d < start and d.month >= 7:
        return False
    if date(d.year, 6, 27) <= d < date(d.year, 9, 1):
        return False
    if (d.month == 12 and d.day >= 24) or (d.month == 1 and d.day == 1):
        return False
    e = closures.get(d)
    return not (e and e["type"] in ("MAJOR", "ASP_ONLY", "SCHOOL_CLOSED"))


# --------------------------------------------------------------------------------------
# Live sources
# --------------------------------------------------------------------------------------

async def fetch_nws(client: httpx.AsyncClient) -> dict[str, Any]:
    try:
        r = await client.get(
            "https://api.weather.gov/alerts/active", params={"point": BRONX_POINT},
            headers={"User-Agent": NWS_UA, "Accept": "application/geo+json"}, timeout=8.0)
        r.raise_for_status()
        feats = r.json().get("features", [])
        alerts = []
        snow = flood = False
        for f in feats:
            p = f.get("properties", {})
            ev = (p.get("event") or "").lower()
            is_snow = any(k in ev for k in SNOW_EVENTS)
            is_flood = any(k in ev for k in FLOOD_EVENTS)
            if not (is_snow or is_flood):
                continue
            snow |= is_snow
            flood |= is_flood
            alerts.append({"event": p.get("event"), "severity": p.get("severity"), "headline": p.get("headline"),
                           "ends": p.get("ends") or p.get("expires")})
        return {"ok": True, "snow_emergency_possible": snow, "flood_warning": flood, "alerts": alerts}
    except Exception as e:  # noqa: BLE001
        print(f"[api] NWS fetch failed: {type(e).__name__}")
        return {"ok": False, "error": "upstream unavailable", "snow_emergency_possible": False, "flood_warning": False,
                "alerts": []}


async def fetch_yankee_games(client: httpx.AsyncClient, today: date) -> dict[str, Any]:
    try:
        r = await client.get(
            "https://statsapi.mlb.com/api/v1/schedule",
            params={"sportId": 1, "teamId": 147, "startDate": (today - timedelta(days=1)).isoformat(),
                    "endDate": (today + timedelta(days=2)).isoformat()}, timeout=8.0)
        r.raise_for_status()
        games = []
        for d in r.json().get("dates", []):
            for g in d.get("games", []):
                if g.get("teams", {}).get("home", {}).get("team", {}).get("id") != 147:
                    continue
                start = datetime.fromisoformat(g["gameDate"].replace("Z", "+00:00"))
                games.append({"game_pk": g.get("gamePk"), "start_utc": start,
                              "opponent": g["teams"]["away"]["team"].get("name"), "status": g.get("status", {}).get("detailedState")})
        return {"ok": True, "games": games}
    except Exception as e:  # noqa: BLE001
        print(f"[api] MLB schedule fetch failed: {type(e).__name__}")
        return {"ok": False, "error": "upstream unavailable", "games": []}


def stadium_status(games: dict[str, Any], now_utc: datetime) -> dict[str, Any]:
    active = None
    next_game = None
    for g in sorted(games.get("games", []), key=lambda x: x["start_utc"]):
        if (g.get("status") or "").lower() in ("postponed", "cancelled"):
            continue
        s = g["start_utc"]
        lock_start, lock_end = s - timedelta(hours=3), s + timedelta(hours=5)
        tfr_start, tfr_end = s - timedelta(hours=1), s + timedelta(hours=4, minutes=30)
        entry = {
            "venue": "Yankee Stadium", "opponent": g["opponent"], "game_start": s.isoformat(),
            "lockout_start": lock_start.isoformat(), "lockout_end": lock_end.isoformat(),
            "tfr_start": tfr_start.isoformat(), "tfr_end": tfr_end.isoformat(),
        }
        if lock_start <= now_utc <= lock_end and active is None:
            active = entry
        elif lock_start > now_utc and next_game is None:
            next_game = entry
    return {
        "source_ok": games.get("ok", False),
        "event_lockout_active": active is not None,
        "tfr_active": bool(active and datetime.fromisoformat(active["tfr_start"]) <= now_utc <= datetime.fromisoformat(active["tfr_end"])),
        "active": active, "next": next_game,
    }


# --------------------------------------------------------------------------------------
# App
# --------------------------------------------------------------------------------------

http: httpx.AsyncClient


async def _cleanup_loop() -> None:
    """TTL cleanup that does not depend on write traffic (a quiet server would otherwise keep expired rows forever)."""
    while True:
        try:
            await asyncio.to_thread(cleanup_expired)
        except Exception as e:  # noqa: BLE001
            print(f"[api] cleanup failed: {type(e).__name__}")
        await asyncio.sleep(CLEANUP_INTERVAL_S)


@asynccontextmanager
async def lifespan(_: FastAPI):
    global http
    http = httpx.AsyncClient(follow_redirects=True)
    PULSE_DB.parent.mkdir(parents=True, exist_ok=True)
    with closing(_connect()) as con:
        con.execute("PRAGMA journal_mode=WAL")      # persistent; readers no longer block the writer
        con.execute("CREATE TABLE IF NOT EXISTS departures(segment_id TEXT NOT NULL, bucket INTEGER NOT NULL, "
                    "n INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(segment_id, bucket))")
        con.execute("CREATE TABLE IF NOT EXISTS reports(segment_id TEXT NOT NULL, kind TEXT NOT NULL, reporter TEXT NOT NULL, "
                    "created INTEGER NOT NULL, PRIMARY KEY(segment_id, kind, reporter))")
        # The TTL delete, the per-reporter daily count and the flagged feed all filter on these; without them each is a full scan.
        con.execute("CREATE INDEX IF NOT EXISTS reports_created ON reports(created)")
        con.execute("CREATE INDEX IF NOT EXISTS reports_reporter_created ON reports(reporter, created)")
        con.execute("CREATE INDEX IF NOT EXISTS departures_bucket ON departures(bucket)")
        report_guard.ensure_schema(con)
        con.commit()
    if not GUARD.configured:
        print("[api] WARNING: CURBWATCH_REPORT_SECRET is not set; POST /v1/installs and POST /v1/reports answer 503 until it is.")
    warn_if_calendar_short(datetime.now(NYC).date())
    cleaner = asyncio.create_task(_cleanup_loop())
    try:
        yield
    finally:
        cleaner.cancel()
        await http.aclose()


_PROD = hardening.is_production()
GUARD = report_guard.ReportGuard.from_env(_PROD)
SEGMENTS = report_guard.SegmentCatalog(lambda: PACKS_DIR)

# Interactive docs and the schema are development-only: in production they do not exist (404), not merely hidden.
app = FastAPI(title="Bronx CurbWatch API", version="1.0.0", lifespan=lifespan,
              docs_url=None if _PROD else "/docs", redoc_url=None if _PROD else "/redoc",
              openapi_url=None if _PROD else "/openapi.json")
# Rate limits, body cap, CORS allowlist, security headers, /readyz, /metrics: see api/hardening.py (env-configured).
hardening.install(app, packs_dir=lambda: PACKS_DIR, db_path=lambda: PULSE_DB)


@app.get("/healthz")
async def healthz() -> dict[str, str]:
    return {"status": "ok"}


async def compute_overrides(now_utc: datetime) -> dict[str, Any]:
    local = now_utc.astimezone(NYC)
    today = local.date()
    cal: dict[date, dict[str, str]] = {}
    for y in (today.year - 1, today.year, today.year + 1):
        cal.update(statutory_holidays(y))
    cal_operator = load_operator_calendar()
    cal.update(cal_operator)
    cal.update(await fetch_feed_calendar(http))

    nws, games = await asyncio.gather(fetch_nws(http), fetch_yankee_games(http, today))
    entry = cal.get(today)
    typ = entry["type"] if entry else "NONE"
    upcoming = [{"date": d.isoformat(), **v} for d, v in sorted(cal.items()) if today < d <= today + timedelta(days=7)]
    next_midnight = datetime.combine(today + timedelta(days=1), datetime.min.time(), tzinfo=NYC)
    doc = {
        "generated_at": now_utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
        "nyc_local_date": today.isoformat(),
        "asp": {
            "suspended": typ in ("MAJOR", "ASP_ONLY"),
            "holiday_type": typ,
            "name": entry["name"] if entry else None,
            "meters_suspended": typ == "MAJOR",
            "upcoming_7d": upcoming,
            "source": "statutory+operator-calendar" + ("+feed" if ASP_FEED_URL else ""),
        },
        "school": {"in_session": school_in_session(today, cal), "source": "heuristic+operator-calendar"},
        "weather": nws,
        "stadium": stadium_status(games, now_utc),
        "ttl_seconds": OVERRIDES_TTL,
        "calendar_days_remaining": asp_calendar_days_remaining(today, cal_operator),
    }
    # serial + valid_until, then an Ed25519 signature when CURBWATCH_MANIFEST_SIGNING_KEY is set (unsigned otherwise).
    return sign_if_configured(stamp_freshness(doc, now_utc, OVERRIDES_VALID_SECONDS, not_after=next_midnight))


@app.get("/v1/status/overrides")
async def overrides() -> JSONResponse:
    now = datetime.now(timezone.utc)
    # Keyed by the NYC calendar date: a document cached at 23:58 must not be served after midnight (it would describe
    # yesterday's ASP status, and its valid_until + the clients' clock-skew allowance would still accept it).
    key = "overrides:" + now.astimezone(NYC).date().isoformat()
    data = await cache.get_or_set(key, OVERRIDES_TTL, lambda: compute_overrides(now))
    return JSONResponse(data, headers={"Cache-Control": f"public, max-age={OVERRIDES_TTL}"})


@app.get("/v1/packs/manifest")
async def manifest(request: Request) -> dict[str, Any]:
    # Prefer a configured public base URL: request.base_url comes from the Host header, which a client controls.
    base = PUBLIC_BASE_URL or str(request.base_url).rstrip("/")
    data = await asyncio.to_thread(build_manifest, PACKS_DIR, base)
    # serial + valid_until are part of the signed body: the phone rejects a manifest without them once a key is pinned
    # (replay protection), so they are stamped on every response. Unsigned unless CURBWATCH_MANIFEST_SIGNING_KEY is set.
    return sign_if_configured(stamp_freshness(data, datetime.now(timezone.utc), MANIFEST_VALID_SECONDS))


def _pack_path(boro: str) -> Path:
    boro = boro.upper()
    if boro not in PACK_FILENAMES:
        raise HTTPException(404, f"unknown borough; expected one of {sorted(PACK_FILENAMES)}")   # never echo the input
    p = PACKS_DIR / PACK_FILENAMES[boro]
    if not p.exists():
        raise HTTPException(404, f"{BORO_NAMES[boro]} pack has not been built yet")
    return p


@app.get("/v1/packs/download/{boro}")
async def download(boro: str, request: Request) -> FileResponse:
    p = _pack_path(boro)
    if p.stat().st_size > MAX_PACK_BYTES:
        print(f"[api] refusing to serve {p.name}: {p.stat().st_size} bytes exceeds CURBWATCH_MAX_PACK_BYTES")
        raise HTTPException(503, "pack temporarily unavailable")
    # Durable per-network daily cap (survives restarts). Every request counts, ranged or not: exempting "resumed" transfers let
    # `Range: bytes=1-` fetch the whole file with no count at all. A genuine resume costs one more hit of the daily allowance.
    if GUARD.downloads_per_ip_daily > 0 and GUARD.configured:
        hs = request.app.state.hardening
        ip = hardening.client_ip(request.scope, hs["settings"])

        def count() -> bool:
            with closing(_connect()) as con:
                ok = report_guard.hit_ip(con, GUARD, "download", ip, GUARD.downloads_per_ip_daily, time.time())
                con.commit()
                return ok

        if not await asyncio.to_thread(count):
            raise HTTPException(429, "daily pack download limit reached for this network")
    return FileResponse(p, media_type="application/vnd.sqlite3", filename=p.name)


@app.get("/v1/curbs/delta")
async def delta() -> JSONResponse:
    """Delta sync is NOT supported. Every row of a pack carries the build time as updated_at and packs hold no tombstones,
    so a "delta" could only ever be the whole table. Clients must download the full pack (see /v1/packs/manifest)."""
    # Signed (when a key is configured) so that a future client that starts trusting this document cannot be fed a forged one.
    body = sign_if_configured(stamp_freshness(
        {"supported": False, "detail": "delta sync is not supported; download the full pack", "use": "/v1/packs/manifest"},
        datetime.now(timezone.utc), MANIFEST_VALID_SECONDS))
    return JSONResponse(body, status_code=501, headers={"Cache-Control": "no-store"})


class DepartureIn(BaseModel):
    segment_id: str = Field(min_length=4, max_length=40, pattern=r"^[A-Za-z0-9_-]+$")

    @field_validator("segment_id")
    @classmethod
    def strip(cls, v: str) -> str:
        return v.strip()


@app.post("/v1/pulse/departures", status_code=202)
async def post_departure(body: DepartureIn) -> dict[str, str]:
    """Anonymous: only (segment, 5-minute bucket) counters are stored. No IP, device id or plate is recorded.
    The segment id must exist in a built pack, so junk ids cannot fill the table."""
    await _require_known_segment(body.segment_id)
    bucket = int(time.time() // DEPARTURE_BUCKET_S)

    def write() -> bool:
        with closing(_connect()) as con:
            con.execute("DELETE FROM departures WHERE bucket < ?", (bucket - DEPARTURE_KEEP_BUCKETS,))   # takes the write lock
            if _table_full(con, "departures", DEPARTURES_MAX_ROWS) and con.execute(
                    "SELECT 1 FROM departures WHERE segment_id=? AND bucket=?", (body.segment_id, bucket)).fetchone() is None:
                return False            # at the cap: only existing counters may still grow
            con.execute("INSERT INTO departures(segment_id,bucket,n) VALUES(?,?,1) "
                        "ON CONFLICT(segment_id,bucket) DO UPDATE SET n=n+1", (body.segment_id, bucket))
            con.commit()
            return True

    if not await asyncio.to_thread(write):
        raise HTTPException(503, "temporarily at capacity")
    return {"status": "accepted"}


@app.get("/v1/pulse/departures")
async def get_departures(segment_id: str = Query(min_length=4, max_length=40, pattern=r"^[A-Za-z0-9_-]+$"),
                         minutes: int = Query(30, ge=5, le=60)) -> dict[str, Any]:
    now_b = int(time.time() // DEPARTURE_BUCKET_S)

    def read() -> int:
        with closing(_connect()) as con:
            row = con.execute("SELECT COALESCE(SUM(n),0) FROM departures WHERE segment_id=? AND bucket>=?",
                              (segment_id, now_b - minutes // 5)).fetchone()
            return int(row[0])

    n = await asyncio.to_thread(read)
    if n < DEPARTURE_MIN_K:      # k floor: a small exact count could single out one driver, so publish none
        return {"segment_id": segment_id, "window_minutes": minutes, "departures": 0, "below_threshold": True}
    return {"segment_id": segment_id, "window_minutes": minutes, "departures": n, "below_threshold": False}


# --------------------------------------------------------------------------------------
# Community curb reports (hydrant blocked, sign missing/damaged, curb blocked)
# --------------------------------------------------------------------------------------
REPORT_KINDS = ("hydrant_blocked", "sign_missing", "sign_damaged", "curb_blocked", "rule_wrong")
REPORT_TTL_S = 14 * 86400
REPORT_CONFIRM_AT = 5          # distinct reporters needed before others see a report (k>=5, same as every other public aggregate)
REPORT_DAILY_LIMIT = 20        # per reporter


class ReportIn(BaseModel):
    segment_id: str = Field(min_length=4, max_length=40, pattern=r"^[A-Za-z0-9_-]+$")
    kind: str
    reporter: str = Field(min_length=8, max_length=64, pattern=r"^[A-Za-z0-9_-]+$")

    @field_validator("kind")
    @classmethod
    def known_kind(cls, v: str) -> str:
        if v not in REPORT_KINDS:
            raise ValueError(f"kind must be one of {REPORT_KINDS}")
        return v


class InstallIn(BaseModel):
    install_id: str = Field(min_length=8, max_length=64, pattern=r"^[A-Za-z0-9_-]+$")
    attestation: Optional[str] = Field(default=None, max_length=4096)   # Play Integrity / App Attest token (placeholder, see report_guard)


async def _require_known_segment(segment_id: str) -> None:
    def check() -> tuple[bool, bool]:
        return SEGMENTS.available(), segment_id in SEGMENTS

    available, known = await asyncio.to_thread(check)
    if not available:
        raise HTTPException(503, "segment catalog unavailable")        # fail closed: nothing can be validated without a pack
    if not known:
        raise HTTPException(422, "unknown segment")                    # never echo the input


@app.post("/v1/installs", status_code=201, include_in_schema=False)
async def register_install(body: InstallIn, request: Request) -> dict[str, str]:
    """Issue the install token that POST /v1/reports requires (X-Install-Token). The token is an HMAC of the install id under a
    server secret, so a client cannot choose its own identity. It is NOT proof of a genuine app until verify_attestation() is
    implemented; until then the control is the durable per-network daily cap on registrations."""
    if not GUARD.configured:
        raise HTTPException(503, "installs temporarily unavailable")
    if GUARD.attestation_mode == "required" and not report_guard.verify_attestation(body.attestation, body.install_id):
        raise HTTPException(403, "attestation failed")
    ip = hardening.client_ip(request.scope, request.app.state.hardening["settings"])

    def reg() -> bool:
        with closing(_connect()) as con:
            ok = report_guard.hit_ip(con, GUARD, "install", ip, GUARD.installs_per_ip_daily, time.time())
            con.commit()
            return ok

    if not await asyncio.to_thread(reg):
        raise HTTPException(429, "daily registration limit reached for this network")
    return {"install_id": body.install_id, "token": GUARD.mint_token(body.install_id)}


@app.post("/v1/reports", status_code=202)
async def post_report(body: ReportIn, request: Request, x_install_token: Optional[str] = Header(default=None)) -> dict[str, str]:
    """One vote per (segment, kind, install). Requires an install token (X-Install-Token, from POST /v1/installs) bound to the
    `reporter` id. Free text is deliberately not accepted, so there is nothing to moderate except counts.
    Privacy: the stored reporter value is a keyed hash scoped to the segment (not linkable across segments or reversible without
    the server secret), the daily-limit key rotates every UTC day and lives in a counter table, and the timestamp is floored to the hour."""
    if not GUARD.configured:
        raise HTTPException(503, "reports temporarily unavailable")
    if GUARD.token_required and not GUARD.token_valid(x_install_token, body.reporter):
        raise HTTPException(401, "valid install token required", headers={"WWW-Authenticate": "InstallToken"})
    await _require_known_segment(body.segment_id)
    now = int(time.time())
    created = report_guard.coarse_hour(now)
    ip = hardening.client_ip(request.scope, request.app.state.hardening["settings"])
    reporter = GUARD.reporter_hash(body.segment_id, body.reporter)

    def write() -> str:
        with closing(_connect()) as con:
            con.execute("DELETE FROM reports WHERE created < ?", (now - REPORT_TTL_S,))     # takes the write lock
            # Durable (SQLite) per-network and per-install daily allowances. Both are counted in this transaction, so a rejected
            # vote leaves no trace: closing without commit rolls everything back.
            if not report_guard.hit_ip(con, GUARD, "report", ip, GUARD.reports_per_ip_daily, now):
                return "ip_limited"
            if not report_guard.hit_install(con, GUARD, body.reporter, now):
                return "limited"
            if _table_full(con, "reports", REPORTS_MAX_ROWS) and con.execute(
                    "SELECT 1 FROM reports WHERE segment_id=? AND kind=? AND reporter=?",
                    (body.segment_id, body.kind, reporter)).fetchone() is None:
                return "full"           # total-row cap: refreshing an existing vote is still allowed
            con.execute("INSERT INTO reports(segment_id,kind,reporter,created) VALUES(?,?,?,?) "
                        "ON CONFLICT(segment_id,kind,reporter) DO UPDATE SET created=excluded.created",
                        (body.segment_id, body.kind, reporter, created))
            con.commit()
            return "accepted"

    status = await asyncio.to_thread(write)
    if status == "ip_limited":
        raise HTTPException(429, "daily report limit reached for this network")
    if status == "limited":
        raise HTTPException(429, "daily report limit reached")
    if status == "full":
        raise HTTPException(503, "reports temporarily at capacity")
    return {"status": status}


@app.get("/v1/reports")
async def get_reports(segment_id: str = Query(min_length=4, max_length=40, pattern=r"^[A-Za-z0-9_-]+$")) -> dict[str, Any]:
    cutoff = int(time.time()) - REPORT_TTL_S

    def read() -> list[tuple[str, int, int]]:
        with closing(_connect()) as con:
            return con.execute("SELECT kind, COUNT(*), MAX(created) FROM reports WHERE segment_id=? AND created>=? GROUP BY kind",
                               (segment_id, cutoff)).fetchall()

    rows = await asyncio.to_thread(read)
    confirmed = [{"kind": k, "count": n, "last_reported": datetime.fromtimestamp(t, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}
                 for k, n, t in rows if n >= REPORT_CONFIRM_AT]
    pending = any(n < REPORT_CONFIRM_AT for _, n, _ in rows)   # a flag only: exact below-threshold counts are never published
    return {"segment_id": segment_id, "confirmed": confirmed, "pending": pending, "confirm_threshold": REPORT_CONFIRM_AT}


# --- BEGIN team C: ETL prioritisation feed (read-only) ----------------------------------
FLAGGED_KINDS = ("rule_wrong", "sign_missing", "sign_damaged")


def _require_admin(request: Request) -> None:
    """Admin bearer token. Unset token = the feed is disabled (404, so it does not advertise itself)."""
    if not ADMIN_TOKEN:
        raise HTTPException(404, "not found")
    got = request.headers.get("authorization", "")
    if not hmac.compare_digest(got.encode(), f"Bearer {ADMIN_TOKEN}".encode()):
        raise HTTPException(401, "unauthorized", headers={"WWW-Authenticate": "Bearer"})


def _day_floor(t: int) -> str:
    return datetime.fromtimestamp(t - t % 86400, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


@app.get("/v1/reports/flagged", include_in_schema=False)
async def get_flagged_segments(request: Request, limit: int = Query(default=50, ge=1, le=FLAGGED_MAX_LIMIT),
                               offset: int = Query(default=0, ge=0, le=FLAGGED_MAX_OFFSET)) -> dict[str, Any]:
    """ETL prioritisation feed. ADMIN ONLY (CURBWATCH_ADMIN_TOKEN bearer; 404 when unset). Paged (limit <= 100, offset <= 1000), so
    there is no bulk export. K-ANONYMITY: a segment is returned only when at least FLAGGED_MIN_REPORTERS (>= 5) distinct reporters
    flagged it in the 14-day window, and a per-kind count is returned only when that count is itself >= k. Times are rounded to
    the day. Reporter ids are keyed hashes and never returned. Never used to change a verdict automatically."""
    _require_admin(request)
    cutoff = int(time.time()) - REPORT_TTL_S
    k = FLAGGED_MIN_REPORTERS
    marks = ",".join("?" for _ in FLAGGED_KINDS)

    def read() -> list[tuple[str, int, int]]:
        with closing(_connect()) as con:
            return con.execute(
                f"SELECT segment_id, COUNT(DISTINCT reporter) AS n, MAX(created) FROM reports "
                f"WHERE kind IN ({marks}) AND created>=? GROUP BY segment_id HAVING n>=? ORDER BY n DESC, segment_id LIMIT ? OFFSET ?",
                (*FLAGGED_KINDS, cutoff, k, limit, offset)).fetchall()

    def kinds(ids: list[str]) -> dict[str, dict[str, int]]:
        out: dict[str, dict[str, int]] = {i: {} for i in ids}
        if not ids:
            return out
        with closing(_connect()) as con:
            q = ",".join("?" for _ in ids)
            for sid, kd, n in con.execute(
                    f"SELECT segment_id, kind, COUNT(DISTINCT reporter) FROM reports WHERE kind IN ({marks}) AND created>=? AND segment_id IN ({q}) "
                    f"GROUP BY segment_id, kind", (*FLAGGED_KINDS, cutoff, *ids)):
                if n >= k:                 # sub-aggregates obey the same floor
                    out[sid][kd] = n
        return out

    rows = await asyncio.to_thread(read)
    by_kind = await asyncio.to_thread(kinds, [r[0] for r in rows])
    return {
        "window_days": REPORT_TTL_S // 86400,
        "confirm_threshold": k,
        "k_anonymity_min": k,
        "kinds": list(FLAGGED_KINDS),
        "limit": limit, "offset": offset,
        "segments": [{"segment_id": sid, "reporters": n, "by_kind": by_kind[sid], "last_reported": _day_floor(t)} for sid, n, t in rows],
    }
# --- END team C -------------------------------------------------------------------------
