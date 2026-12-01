"""
Bronx CurbWatch API  (Agent 2)

    uvicorn api.main:app --host 0.0.0.0 --port 8000

Endpoints
    GET  /healthz
    GET  /v1/status/overrides            ASP / meter suspensions, NWS snow+flood, stadium / TFR lockouts
    GET  /v1/packs/manifest              available borough packs (B/M/Q/K/R) with SHA-256
    GET  /v1/packs/download/{boro}       stream a pack (supports Range via FileResponse)
    GET  /v1/curbs/delta                 rows changed since a timestamp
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
import hashlib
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
from fastapi import FastAPI, HTTPException, Query, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, JSONResponse
from pydantic import BaseModel, Field, field_validator

from api.pack_manifest_sync import (
    BORO_NAMES, PACK_FILENAMES, build_manifest, compute_delta,
)

NYC = ZoneInfo("America/New_York")
PACKS_DIR = Path(os.environ.get("CURBWATCH_PACKS_DIR", "out"))
PULSE_DB = Path(os.environ.get("CURBWATCH_PULSE_DB", "pulse.db"))
ASP_CAL_PATH = Path(os.environ.get("CURBWATCH_ASP_CALENDAR_JSON", "data/asp_calendar.json"))
ASP_FEED_URL = os.environ.get("NYC_ASP_FEED_URL")
NWS_UA = os.environ.get("NWS_USER_AGENT", "BronxCurbWatch/1.0 (ops@example.com)")
OVERRIDES_TTL = int(os.environ.get("OVERRIDES_TTL_SECONDS", "300"))
BRONX_POINT = "40.8448,-73.8648"

SNOW_EVENTS = ("winter storm", "blizzard", "snow", "ice storm", "winter weather")
FLOOD_EVENTS = ("flood", "flash flood", "coastal flood")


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
            self._d[key] = (time.monotonic() + ttl, val)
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


async def fetch_feed_calendar(client: httpx.AsyncClient) -> dict[date, dict[str, str]]:
    if not ASP_FEED_URL:
        return {}
    try:
        r = await client.get(ASP_FEED_URL, timeout=8.0)
        r.raise_for_status()
        return {date.fromisoformat(e["date"]): {"name": e.get("name", "ASP suspension"),
                                                 "type": e.get("type", "ASP_ONLY").upper()} for e in r.json()}
    except Exception as e:  # noqa: BLE001
        print(f"[api] ASP feed failed: {e}")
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
        return {"ok": False, "error": str(e)[:160], "snow_emergency_possible": False, "flood_warning": False,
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
        return {"ok": False, "error": str(e)[:160], "games": []}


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


@asynccontextmanager
async def lifespan(_: FastAPI):
    global http
    http = httpx.AsyncClient(follow_redirects=True)
    PULSE_DB.parent.mkdir(parents=True, exist_ok=True)
    with closing(sqlite3.connect(PULSE_DB)) as con:
        con.execute("CREATE TABLE IF NOT EXISTS departures(segment_id TEXT NOT NULL, bucket INTEGER NOT NULL, "
                    "n INTEGER NOT NULL DEFAULT 1, PRIMARY KEY(segment_id, bucket))")
        con.execute("CREATE TABLE IF NOT EXISTS reports(segment_id TEXT NOT NULL, kind TEXT NOT NULL, reporter TEXT NOT NULL, "
                    "created INTEGER NOT NULL, PRIMARY KEY(segment_id, kind, reporter))")
        con.commit()
    yield
    await http.aclose()


app = FastAPI(title="Bronx CurbWatch API", version="1.0.0", lifespan=lifespan)
app.add_middleware(CORSMiddleware, allow_origins=["*"], allow_methods=["GET", "POST"], allow_headers=["*"])


@app.get("/healthz")
async def healthz() -> dict[str, str]:
    return {"status": "ok"}


async def compute_overrides(now_utc: datetime) -> dict[str, Any]:
    local = now_utc.astimezone(NYC)
    today = local.date()
    cal: dict[date, dict[str, str]] = {}
    for y in (today.year - 1, today.year, today.year + 1):
        cal.update(statutory_holidays(y))
    cal.update(load_operator_calendar())
    cal.update(await fetch_feed_calendar(http))

    nws, games = await asyncio.gather(fetch_nws(http), fetch_yankee_games(http, today))
    entry = cal.get(today)
    typ = entry["type"] if entry else "NONE"
    upcoming = [{"date": d.isoformat(), **v} for d, v in sorted(cal.items()) if today < d <= today + timedelta(days=7)]
    return {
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
    }


@app.get("/v1/status/overrides")
async def overrides() -> JSONResponse:
    now = datetime.now(timezone.utc)
    data = await cache.get_or_set("overrides", OVERRIDES_TTL, lambda: compute_overrides(now))
    return JSONResponse(data, headers={"Cache-Control": f"public, max-age={OVERRIDES_TTL}"})


@app.get("/v1/packs/manifest")
async def manifest(request: Request) -> dict[str, Any]:
    base = str(request.base_url).rstrip("/")
    return await asyncio.to_thread(build_manifest, PACKS_DIR, base)


def _pack_path(boro: str) -> Path:
    boro = boro.upper()
    if boro not in PACK_FILENAMES:
        raise HTTPException(404, f"unknown borough '{boro}'; expected one of {sorted(PACK_FILENAMES)}")
    p = PACKS_DIR / PACK_FILENAMES[boro]
    if not p.exists():
        raise HTTPException(404, f"{BORO_NAMES[boro]} pack has not been built yet")
    return p


@app.get("/v1/packs/download/{boro}")
async def download(boro: str) -> FileResponse:
    p = _pack_path(boro)
    return FileResponse(p, media_type="application/vnd.sqlite3", filename=p.name)


@app.get("/v1/curbs/delta")
async def delta(boro: str = Query("B", min_length=1, max_length=1), since: Optional[str] = None) -> dict[str, Any]:
    if since:
        try:
            datetime.fromisoformat(since.replace("Z", "+00:00"))
        except ValueError:
            raise HTTPException(422, "since must be ISO-8601, e.g. 2026-11-30T00:00:00Z")
    return await asyncio.to_thread(compute_delta, _pack_path(boro), since)


class DepartureIn(BaseModel):
    segment_id: str = Field(min_length=4, max_length=40, pattern=r"^[A-Za-z0-9_-]+$")

    @field_validator("segment_id")
    @classmethod
    def strip(cls, v: str) -> str:
        return v.strip()


@app.post("/v1/pulse/departures", status_code=202)
async def post_departure(body: DepartureIn) -> dict[str, str]:
    """Anonymous: only (segment, 5-minute bucket) counters are stored. No IP, device id or plate is recorded."""
    bucket = int(time.time() // 300)

    def write() -> None:
        with closing(sqlite3.connect(PULSE_DB)) as con:
            con.execute("INSERT INTO departures(segment_id,bucket,n) VALUES(?,?,1) "
                        "ON CONFLICT(segment_id,bucket) DO UPDATE SET n=n+1", (body.segment_id, bucket))
            con.execute("DELETE FROM departures WHERE bucket < ?", (bucket - 12 * 6,))
            con.commit()

    await asyncio.to_thread(write)
    return {"status": "accepted"}


@app.get("/v1/pulse/departures")
async def get_departures(segment_id: str = Query(min_length=4, max_length=40, pattern=r"^[A-Za-z0-9_-]+$"),
                         minutes: int = Query(30, ge=5, le=60)) -> dict[str, Any]:
    now_b = int(time.time() // 300)

    def read() -> int:
        with closing(sqlite3.connect(PULSE_DB)) as con:
            row = con.execute("SELECT COALESCE(SUM(n),0) FROM departures WHERE segment_id=? AND bucket>=?",
                              (segment_id, now_b - minutes // 5)).fetchone()
            return int(row[0])

    n = await asyncio.to_thread(read)
    return {"segment_id": segment_id, "window_minutes": minutes, "departures": n}


# --------------------------------------------------------------------------------------
# Community curb reports (hydrant blocked, sign missing/damaged, curb blocked)
# --------------------------------------------------------------------------------------
REPORT_KINDS = ("hydrant_blocked", "sign_missing", "sign_damaged", "curb_blocked")
REPORT_TTL_S = 14 * 86400
REPORT_CONFIRM_AT = 3          # distinct reporters needed before others see a report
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


@app.post("/v1/reports", status_code=202)
async def post_report(body: ReportIn) -> dict[str, str]:
    """One vote per (segment, kind, install). The install id is a random per-install token, not an identity.
    Free text is deliberately not accepted, so there is nothing to moderate except counts."""
    now = int(time.time())
    # Hash so raw install tokens are never stored.
    reporter = hashlib.sha256(body.reporter.encode()).hexdigest()[:32]

    def write() -> str:
        with closing(sqlite3.connect(PULSE_DB)) as con:
            con.execute("DELETE FROM reports WHERE created < ?", (now - REPORT_TTL_S,))
            n = con.execute("SELECT COUNT(*) FROM reports WHERE reporter=? AND created>=?", (reporter, now - 86400)).fetchone()[0]
            if n >= REPORT_DAILY_LIMIT:
                return "limited"
            con.execute("INSERT INTO reports(segment_id,kind,reporter,created) VALUES(?,?,?,?) "
                        "ON CONFLICT(segment_id,kind,reporter) DO UPDATE SET created=excluded.created",
                        (body.segment_id, body.kind, reporter, now))
            con.commit()
            return "accepted"

    status = await asyncio.to_thread(write)
    if status == "limited":
        raise HTTPException(429, "daily report limit reached")
    return {"status": status}


@app.get("/v1/reports")
async def get_reports(segment_id: str = Query(min_length=4, max_length=40, pattern=r"^[A-Za-z0-9_-]+$")) -> dict[str, Any]:
    cutoff = int(time.time()) - REPORT_TTL_S

    def read() -> list[tuple[str, int, int]]:
        with closing(sqlite3.connect(PULSE_DB)) as con:
            return con.execute("SELECT kind, COUNT(*), MAX(created) FROM reports WHERE segment_id=? AND created>=? GROUP BY kind",
                               (segment_id, cutoff)).fetchall()

    rows = await asyncio.to_thread(read)
    confirmed = [{"kind": k, "count": n, "last_reported": datetime.fromtimestamp(t, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")}
                 for k, n, t in rows if n >= REPORT_CONFIRM_AT]
    pending = sum(n for _, n, _ in rows if n < REPORT_CONFIRM_AT)
    return {"segment_id": segment_id, "confirmed": confirmed, "pending": pending, "confirm_threshold": REPORT_CONFIRM_AT}
