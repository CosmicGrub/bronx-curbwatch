#!/usr/bin/env python3
"""
Bronx CurbWatch ETL  (Agent 1 - Municipal Geospatial & ETL Architect)

Builds a self-contained SQLite "curb pack" for one borough from NYC Open Data
(Socrata) and a few static overlays.  The pack is what the mobile app downloads
and queries fully offline.

    python etl/ingest_and_parse.py --borough B               # live NYC Open Data
    python etl/ingest_and_parse.py --borough B --fixture     # offline synthetic data (CI / smoke test)

Datasets (IDs as specified by the product brief; verify they still resolve):
    nfid-uabd  parking regulation signs          5bgh-vtsn  hydrants
    e7yp-wx55  ParkNYC / meter zones             t62e-8n3k  DOT street construction permits
    s4kf-3yrf  LinkNYC Wi-Fi kiosks              w7w3-xahh  DCWP legally operating businesses (garages)
    39hk-dx4f  MTA subway stations (data.ny.gov)

Socrata column names drift between dataset versions, so every field read goes through
`pick()` with several candidate names.  Rows that cannot be geolocated are counted and
skipped (reported in the pack `meta` table), never silently invented.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import re
import datetime as _dt
import sqlite3
import sys
import time
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Iterable, Optional

# --------------------------------------------------------------------------------------
# Constants
# --------------------------------------------------------------------------------------

SCHEMA_VERSION = 3
SOCRATA_BASE = "https://data.cityofnewyork.us/resource"
DATASETS = {
    "signs": "nfid-uabd",
    "hydrants": "5bgh-vtsn",
    "meters": "e7yp-wx55",
    "permits": "tqtj-sjs8",
    "linknyc": "s4kf-3yrf",
    "garages": "w7w3-xahh",
}
SUBWAY_STATIONS_URL = "https://data.ny.gov/resource/39hk-dx4f.json"

PACK_FILENAMES = {
    "B": "bronx_curbs_seed.db",
    "M": "manhattan_curbs_seed.db",
    "Q": "queens_curbs_seed.db",
    "K": "brooklyn_curbs_seed.db",
    "R": "staten_island_curbs_seed.db",
}
BORO_NAMES = {"B": "Bronx", "M": "Manhattan", "Q": "Queens", "K": "Brooklyn", "R": "Staten Island"}
BORO_ALIASES = {
    "B": ["B", "BX", "BRONX", "Bronx", "2"],
    "M": ["M", "MN", "MANHATTAN", "Manhattan", "1"],
    "Q": ["Q", "QN", "QUEENS", "Queens", "4"],
    "K": ["K", "BK", "BROOKLYN", "Brooklyn", "3"],
    "R": ["R", "SI", "STATEN ISLAND", "Staten Island", "5"],
}
# (min_lat, min_lng, max_lat, max_lng)
BORO_BBOX = {
    "B": (40.785, -73.934, 40.916, -73.748),
    "M": (40.680, -74.050, 40.882, -73.907),
    "Q": (40.540, -73.962, 40.800, -73.700),
    "K": (40.570, -74.050, 40.740, -73.830),
    "R": (40.490, -74.260, 40.650, -74.050),
}

# Precedence: lower number wins (34 RCNY Chapter 4 ordering used by the app).
CATEGORY_PRIORITY = {
    "NO_STOPPING": 0,
    "NO_STANDING": 1,
    "NO_PARKING": 2,
    "COMMERCIAL_LOADING_ONLY": 3,
    "METERED": 4,
    "ASP_STREET_CLEANING": 5,
    "UNRESTRICTED_7_DAY": 6,
}

HYDRANT_CLEARANCE_FT = 15.0          # each side of a hydrant
HYDRANT_SEGMENT_ASSIGN_M = 90.0
FT_PER_M = 3.280839895
ALL_DAYS = 0b1111111

# Bronx Industrial Business Zones (approximate bounding polygons - overridable via --overlays-json).
BRONX_OVERLAYS: list[dict[str, Any]] = [
    {
        "overlay_id": "ibz-hunts-point", "kind": "IBZ", "name": "Hunts Point IBZ",
        "polygon": [(40.8010, -73.8990), (40.8010, -73.8620), (40.8230, -73.8620), (40.8230, -73.8990)],
    },
    {
        "overlay_id": "ibz-port-morris", "kind": "IBZ", "name": "Port Morris / Bronx River IBZ",
        "polygon": [(40.7990, -73.9330), (40.7990, -73.9050), (40.8130, -73.9050), (40.8130, -73.9330)],
    },
]
YANKEE_STADIUM = (40.82963, -73.92617)
PARKWAY_NAME_PATTERNS = [
    r"\bBRONX RIVER (PKWY|PARKWAY)\b", r"\bHUTCHINSON RIVER (PKWY|PARKWAY)\b",
    r"\bHENRY HUDSON (PKWY|PARKWAY)\b", r"\bMOSHOLU (PKWY|PARKWAY)\b",
    r"\bPELHAM (PKWY|PARKWAY)\b", r"\bSHERIDAN (BLVD|EXPY|EXPRESSWAY)\b",
]
# MTA Bus Automated Camera Enforcement corridors. Street patterns are configuration, not law:
# review against the current MTA ACE route list before shipping.
ACE_CORRIDORS = {
    "Bx12": [r"\bFORDHAM (RD|ROAD)\b", r"\bPELHAM (PKWY|PARKWAY)\b"],
    "Bx19": [r"\bE(AST)? 149 (ST|STREET)\b", r"\bSOUTHERN (BLVD|BOULEVARD)\b"],
    "Bx36": [r"\bE(AST)? 180 (ST|STREET)\b", r"\bE(AST)? 177 (ST|STREET)\b"],
    "Bx41": [r"\bWEBSTER (AVE|AVENUE)\b"],
}
# Metro-North stops in the Bronx, approximate coordinates (feeder-filter radius is 800 m, so
# ~100 m error is immaterial). Subway stops come from data.ny.gov when reachable.
METRO_NORTH_BRONX = [
    ("mn-melrose", "Melrose", 40.8269, -73.9150),
    ("mn-tremont", "Tremont", 40.8505, -73.8995),
    ("mn-fordham", "Fordham", 40.8613, -73.8905),
    ("mn-botanical-garden", "Botanical Garden", 40.8672, -73.8826),
    ("mn-williams-bridge", "Williams Bridge", 40.8786, -73.8710),
    ("mn-woodlawn", "Woodlawn", 40.8984, -73.8626),
    ("mn-marble-hill", "Marble Hill", 40.8742, -73.9111),
    ("mn-spuyten-duyvil", "Spuyten Duyvil", 40.8782, -73.9217),
    ("mn-riverdale", "Riverdale", 40.9039, -73.9138),
]

# --------------------------------------------------------------------------------------
# Schema
# --------------------------------------------------------------------------------------

SCHEMA_SQL = """
PRAGMA journal_mode=DELETE;
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);

CREATE TABLE curb_segments(
  segment_id TEXT PRIMARY KEY,
  boro_code TEXT NOT NULL,
  street TEXT NOT NULL,
  from_street TEXT,
  to_street TEXT,
  side_label TEXT NOT NULL,
  side_name TEXT NOT NULL,
  opposite_segment_id TEXT,
  lat REAL NOT NULL,
  lng REAL NOT NULL,
  bearing_deg REAL,
  length_ft REAL NOT NULL,
  usable_curb_length_ft REAL NOT NULL,
  zone_type TEXT NOT NULL DEFAULT 'R',
  is_parkway INTEGER NOT NULL DEFAULT 0,
  ace_routes TEXT,
  flood_prone INTEGER NOT NULL DEFAULT 0,
  feeder_m REAL,
  updated_at TEXT NOT NULL,
  axis_deg REAL
);
CREATE INDEX idx_seg_latlng ON curb_segments(lat, lng);
CREATE INDEX idx_seg_street ON curb_segments(boro_code, street);

CREATE TABLE sign_rules(
  rule_id TEXT PRIMARY KEY,
  segment_id TEXT NOT NULL REFERENCES curb_segments(segment_id),
  category TEXT NOT NULL,
  priority INTEGER NOT NULL,
  days_mask INTEGER NOT NULL,
  start_min INTEGER NOT NULL,
  end_min INTEGER NOT NULL,
  max_stay_min INTEGER,
  is_paid INTEGER NOT NULL DEFAULT 0,
  school_days_only INTEGER NOT NULL DEFAULT 0,
  permit_exempt TEXT,
  raw_text TEXT NOT NULL,
  source_sign_id TEXT,
  updated_at TEXT NOT NULL
);
CREATE INDEX idx_rule_seg ON sign_rules(segment_id);

CREATE TABLE hydrants(hydrant_id TEXT PRIMARY KEY, lat REAL NOT NULL, lng REAL NOT NULL, segment_id TEXT);
CREATE INDEX idx_hyd_latlng ON hydrants(lat, lng);

CREATE TABLE meter_zones(
  zone_id TEXT PRIMARY KEY, segment_id TEXT, lat REAL NOT NULL, lng REAL NOT NULL,
  meter_no TEXT, rate_cents_hr INTEGER, max_minutes INTEGER, updated_at TEXT NOT NULL
);
CREATE INDEX idx_meter_latlng ON meter_zones(lat, lng);

CREATE TABLE construction_permits(
  permit_id TEXT PRIMARY KEY, segment_id TEXT NOT NULL, street TEXT,
  start_ts TEXT NOT NULL, end_ts TEXT NOT NULL, purpose TEXT, updated_at TEXT NOT NULL
);
CREATE INDEX idx_permit_seg ON construction_permits(segment_id);

CREATE TABLE linknyc_anchors(
  anchor_id TEXT PRIMARY KEY, bssid TEXT, ssid TEXT, lat REAL NOT NULL, lng REAL NOT NULL,
  segment_id TEXT, updated_at TEXT NOT NULL
);
CREATE INDEX idx_link_latlng ON linknyc_anchors(lat, lng);

CREATE TABLE garages(
  garage_id TEXT PRIMARY KEY, name TEXT NOT NULL, address TEXT, lat REAL NOT NULL, lng REAL NOT NULL,
  max_height_ft REAL, suv_surcharge INTEGER, capacity INTEGER, updated_at TEXT NOT NULL
);
CREATE INDEX idx_garage_latlng ON garages(lat, lng);

CREATE TABLE overlays(
  overlay_id TEXT PRIMARY KEY, kind TEXT NOT NULL, name TEXT NOT NULL, polygon_json TEXT NOT NULL,
  min_lat REAL NOT NULL, max_lat REAL NOT NULL, min_lng REAL NOT NULL, max_lng REAL NOT NULL, meta_json TEXT
);

CREATE TABLE transit_stops(
  stop_id TEXT PRIMARY KEY, name TEXT NOT NULL, kind TEXT NOT NULL, lat REAL NOT NULL, lng REAL NOT NULL
);

CREATE TABLE tombstones(table_name TEXT NOT NULL, row_id TEXT NOT NULL, deleted_at TEXT NOT NULL);
-- signs the parser could not turn into a rule (sign_classes.py): the app says "Not sure: read the sign" instead of "no restriction"
CREATE TABLE sign_notices(segment_id TEXT NOT NULL, kind TEXT NOT NULL, n INTEGER NOT NULL, PRIMARY KEY(segment_id, kind));
"""

# --------------------------------------------------------------------------------------
# Sign text parsing (MUTCD-style NYC sign descriptions)
# --------------------------------------------------------------------------------------

_DAYP = (
    r"(MON(?:DAY)?|TUES?(?:DAY)?|WED(?:NES)?(?:DAY)?|THU(?:RS?)?(?:DAY)?|"
    r"FRI(?:DAY)?|SAT(?:URDAY)?|SUN(?:DAY)?)"
)
_DAY_INDEX = {"MON": 0, "TUE": 1, "WED": 2, "THU": 3, "FRI": 4, "SAT": 5, "SUN": 6}
_DAY_RE = re.compile(rf"\b{_DAYP}\b")
_DAY_RANGE_RE = re.compile(rf"\b{_DAYP}\s*(?:THRU|THROUGH|TO|-)\s*{_DAYP}\b")
_TIME_RANGE_RE = re.compile(
    r"(\d{1,2})(?::(\d{2}))?\s*(A\.?M\.?|P\.?M\.?)?\s*(?:-|TO|THRU)\s*"
    r"(\d{1,2})(?::(\d{2}))?\s*(A\.?M\.?|P\.?M\.?)"
)
_STAY_RE = re.compile(r"\b(\d+(?:/\d+)?)\s*(HRS?|HOURS?|MINS?|MINUTES?)\b")


@dataclass
class ParsedRule:
    category: str
    days_mask: int = ALL_DAYS
    start_min: int = 0
    end_min: int = 1440
    max_stay_min: Optional[int] = None
    is_paid: bool = False
    school_days_only: bool = False
    permit_exempt: list[str] = field(default_factory=list)
    raw_text: str = ""

    @property
    def priority(self) -> int:
        return CATEGORY_PRIORITY[self.category]


def _day_idx(token: str) -> int:
    return _DAY_INDEX[token[:3]]


def _days_in(segment: str) -> set[int]:
    days: set[int] = set()
    scrubbed = segment
    for m in _DAY_RANGE_RE.finditer(segment):
        a, b = _day_idx(m.group(1)), _day_idx(m.group(2))
        i = a
        while True:
            days.add(i)
            if i == b:
                break
            i = (i + 1) % 7
    scrubbed = _DAY_RANGE_RE.sub(" ", scrubbed)
    for m in _DAY_RE.finditer(scrubbed):
        days.add(_day_idx(m.group(1)))
    return days


def parse_days(text: str) -> int:
    """Return a Mon=bit0..Sun=bit6 mask. No day tokens => every day."""
    t = text.upper()
    k = t.find("EXCEPT")
    main, exc = (t, "") if k < 0 else (t[:k], t[k + 6:])
    base = _days_in(main)
    mask = ALL_DAYS if not base else sum(1 << d for d in base)
    if exc:
        mask &= ~sum(1 << d for d in _days_in(exc))
    return mask


def _to_minutes(h: int, m: int, mer: Optional[str]) -> Optional[int]:
    if mer is None:
        return None
    p = mer.upper().startswith("P")
    h = h % 12
    return (h + (12 if p else 0)) * 60 + m


def parse_time_window(text: str) -> tuple[int, int]:
    """Return (start_min, end_min) in minutes after midnight; end may be 1440. Default anytime."""
    t = text.upper().replace("NOON", "12PM").replace("MIDNIGHT", "12AM")
    m = _TIME_RANGE_RE.search(t)
    if not m:
        return 0, 1440
    h1, m1, mer1 = int(m.group(1)), int(m.group(2) or 0), m.group(3)
    h2, m2, mer2 = int(m.group(4)), int(m.group(5) or 0), m.group(6)
    end = _to_minutes(h2, m2, mer2)
    assert end is not None
    start = _to_minutes(h1, m1, mer1)
    if start is None:  # "8-6PM": borrow meridian from the end, flip if the window would be negative
        start = _to_minutes(h1, m1, mer2)
        if start is not None and start >= end:
            start = _to_minutes(h1, m1, "AM" if mer2.upper().startswith("P") else "PM")
    assert start is not None
    if end == 0:
        end = 1440
    return start, end


def _permit_exempt(t: str) -> list[str]:
    out: list[str] = []
    if re.search(r"\bPPPD\b|DISABILIT|HANDICAP", t):
        out.append("pppd")
    if re.search(r"CLERGY|\bPRESS\b|OFFICIAL|AUTHORIZED|\bNYPD\b|POLICE|\bFDNY\b|DIPLOMAT", t):
        out.append("clergyPressOfficial")
    return out


_HMP_RE = re.compile(r"\b(\d+(?:/\d+)?)\s*HMP\b")
_SUPERSEDES_RE = re.compile(r"\(\s*SUPERSED\w*[^)]*\)")
_RESERVED_RE = re.compile(
    r"\bAVO\b|AUTHORIZED VEHICLES? ONLY|AMBULANCE ONLY|AMBULETTE ONLY|DOCTOR LICENSE PLATES? ONLY|"
    r"NYS ROAD TEST ONLY|AMBULETTE\s*&\s*ACCESS-A-RIDE ONLY|\bNYP LICENSE PLATES? ONLY")
# A reservation limited to some months ("FARMERS MARKET ONLY JUNE 1 - NOV 30 ...") cannot be stored: the pack has day and
# time-of-day windows but no calendar months, so such a sign is left unparsed and flagged "verify on sign" (sign_classes.py).
_MONTH_RE = re.compile(
    r"\b(JAN(UARY)?|FEB(RUARY)?|MARCH?|APRIL?|MAY|JUNE?|JULY?|AUG(UST)?|SEPT?(EMBER)?|OCT(OBER)?|NOV(EMBER)?|DEC(EMBER)?)\b")
_FARMERS_RE = re.compile(r"FARMERS MARKET ONLY")


def _normalise_sign(text: str) -> str:
    t = re.sub(r"\s+", " ", text.upper().replace("\u2013", "-").replace("\u2014", "-")).strip()
    return _SUPERSEDES_RE.sub(" ", t)


def _split_windows(t: str) -> list[str]:
    """Split a sign with several 'days + time' clauses into one text per clause.

    "MONDAY-FRIDAY 4PM-7PM SATURDAY 8AM-7PM" -> ["MONDAY-FRIDAY 4PM-7PM", "SATURDAY 8AM-7PM"].
    Handles days-before-time and days-after-time layouts; single-window signs return [t].
    """
    ms = list(_TIME_RANGE_RE.finditer(t))
    if len(ms) <= 1:
        return [t]
    days_before = bool(_DAY_RE.search(t[:ms[0].start()]))
    out: list[str] = []
    for i, m in enumerate(ms):
        if days_before:
            lo = ms[i - 1].end() if i else 0
            out.append(t[lo:m.end()])
        else:
            hi = ms[i + 1].start() if i + 1 < len(ms) else len(t)
            out.append(t[m.start():hi])
    return out


def parse_sign_rules(text: str) -> list[ParsedRule]:
    """Parse one NYC sign description into zero or more rules (one per day/time window).

    Returns [] when the sign carries no parking regulation (bus panels, info signs, orientation-only signs).
    """
    if not text or not text.strip():
        return []
    t = _normalise_sign(text)

    stay: Optional[int] = None
    hmp = _HMP_RE.search(t)
    sm = _STAY_RE.search(t)
    if hmp:
        n = hmp.group(1)
        stay = int(round(((int(n.split("/")[0]) / int(n.split("/")[1])) if "/" in n else float(n)) * 60))
    elif sm:
        n = sm.group(1)
        val = (int(n.split("/")[0]) / int(n.split("/")[1])) if "/" in n else float(n)
        stay = int(round(val * (60 if sm.group(2).startswith("H") else 1)))

    loading_phrase = bool(re.search(
        r"COMMERCIAL VEHICLES? ONLY|TRUCK LOADING|LOADING ZONE|LOADING ONLY|"
        r"EXCEPT (COMMERCIAL|TRUCKS?|VEHICLES? LOADING)|\bCOMM(ERCIAL)? (VEH|VEHICLES)\b", t))
    is_paid = bool(re.search(r"METER|MUNI|\$|PAY (AT|BY)|PARKNYC|\bHMP\b", t))
    school = bool(re.search(r"SCHOOL DAYS?|SCHOOL HOLIDAYS?", t))
    reserved = bool(_RESERVED_RE.search(t))
    if _FARMERS_RE.search(t):
        if _MONTH_RE.search(t):
            return []  # seasonal reservation: not representable, flagged by sign_classes.classify_sign
        reserved = True
    exempt = _permit_exempt(t)
    if re.search(r"\bAVO\b|AUTHORIZED VEHICLES? ONLY", t) and "clergyPressOfficial" not in exempt:
        exempt.append("clergyPressOfficial")

    if "NO STOPPING" in t and not loading_phrase:
        cat = "NO_STOPPING"
    elif "NO STANDING" in t and not loading_phrase:
        cat = "NO_STANDING"
    elif loading_phrase and ("NO STANDING" in t or "NO PARKING" in t or "LOADING" in t or "COMMERCIAL" in t):
        cat = "COMMERCIAL_LOADING_ONLY"
    elif re.search(r"TAXI STAND", t):
        cat = "NO_STANDING"
    elif reserved:
        cat = "NO_PARKING"
    elif re.search(r"BROOM|SANITATION|STREET CLEANING|CLEANING", t):
        cat = "ASP_STREET_CLEANING"
    elif "NO PARKING" in t:
        cat = "NO_PARKING"
    elif is_paid or stay is not None:
        cat = "METERED"
    else:
        return []

    rules: list[ParsedRule] = []
    for clause in _split_windows(t):
        start, end = parse_time_window(clause)
        rules.append(ParsedRule(
            category=cat, days_mask=parse_days(clause), start_min=start, end_min=end,
            max_stay_min=stay if cat == "METERED" else None,
            is_paid=is_paid and cat == "METERED", school_days_only=school,
            permit_exempt=list(exempt), raw_text=text.strip(),
        ))
    return rules


def parse_sign_text(text: str) -> Optional[ParsedRule]:
    """First rule of a sign (back-compat helper); see parse_sign_rules for multi-window signs."""
    rules = parse_sign_rules(text)
    return rules[0] if rules else None


# --------------------------------------------------------------------------------------
# Geometry helpers
# --------------------------------------------------------------------------------------

def haversine_m(lat1: float, lng1: float, lat2: float, lng2: float) -> float:
    r = 6371008.8
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dphi, dlmb = p2 - p1, math.radians(lng2 - lng1)
    a = math.sin(dphi / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dlmb / 2) ** 2
    return 2 * r * math.asin(math.sqrt(a))


def bearing_deg(lat1: float, lng1: float, lat2: float, lng2: float) -> float:
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dl = math.radians(lng2 - lng1)
    y = math.sin(dl) * math.cos(p2)
    x = math.cos(p1) * math.sin(p2) - math.sin(p1) * math.cos(p2) * math.cos(dl)
    return (math.degrees(math.atan2(y, x)) + 360) % 360


MIN_AXIS_SPAN_FT = 60.0  # below this, two sign positions say more about GPS noise than about the street direction


def street_axis_deg(points: list[tuple[float, float]]) -> Optional[float]:
    """Direction of the street (0..180, 0 = north, clockwise, no travel sense) from the two sign positions that are
    furthest apart on one block face. None when the signs span less than MIN_AXIS_SPAN_FT: a guess is not stored.
    This is NOT `bearing_deg` in the pack, which is the bearing from a curb to the opposite curb (across the street)."""
    best, pair = 0.0, None
    for i, a in enumerate(points):
        for b in points[i + 1:]:
            d = haversine_m(a[0], a[1], b[0], b[1]) * FT_PER_M
            if d > best:
                best, pair = d, (a, b)
    if pair is None or best < MIN_AXIS_SPAN_FT:
        return None
    return round(bearing_deg(pair[0][0], pair[0][1], pair[1][0], pair[1][1]) % 180.0, 1)


def point_in_polygon(lat: float, lng: float, poly: list[tuple[float, float]]) -> bool:
    inside = False
    n = len(poly)
    for i in range(n):
        y1, x1 = poly[i]
        y2, x2 = poly[(i + 1) % n]
        if (y1 > lat) != (y2 > lat):
            x_at = (x2 - x1) * (lat - y1) / (y2 - y1) + x1
            if lng < x_at:
                inside = not inside
    return inside


def circle_polygon(lat: float, lng: float, radius_m: float, n: int = 24) -> list[tuple[float, float]]:
    out = []
    for i in range(n):
        a = 2 * math.pi * i / n
        dlat = (radius_m * math.cos(a)) / 111_320.0
        dlng = (radius_m * math.sin(a)) / (111_320.0 * math.cos(math.radians(lat)))
        out.append((lat + dlat, lng + dlng))
    return out


_SIDE_NAMES = {"N": "North", "S": "South", "E": "East", "W": "West"}
_OPPOSITE = {"N": "S", "S": "N", "E": "W", "W": "E"}


def norm_street(s: Optional[str]) -> str:
    s = (s or "").upper().strip()
    s = re.sub(r"\bSTREET\b", "ST", s)
    s = re.sub(r"\bAVENUE\b", "AVE", s)
    s = re.sub(r"\bBOULEVARD\b", "BLVD", s)
    s = re.sub(r"\bROAD\b", "RD", s)
    s = re.sub(r"\bPARKWAY\b", "PKWY", s)
    s = re.sub(r"\b(\d+)(ST|ND|RD|TH)\b", r"\1", s)
    s = re.sub(r"\bEAST\b", "E", s)
    s = re.sub(r"\bWEST\b", "W", s)
    return re.sub(r"\s+", " ", s)


def pick(row: dict[str, Any], *keys: str) -> Any:
    for k in keys:
        if k in row and row[k] not in (None, ""):
            return row[k]
    return None


def row_latlng(row: dict[str, Any], transformer: Any = None) -> Optional[tuple[float, float]]:
    lat = pick(row, "latitude", "lat", "gtfs_latitude", "y_coord_wgs84")
    lng = pick(row, "longitude", "long", "lng", "lon", "gtfs_longitude", "x_coord_wgs84")
    try:
        if lat is not None and lng is not None:
            return float(lat), float(lng)
    except (TypeError, ValueError):
        pass
    for gk in ("the_geom", "point", "location", "geocoded_column", "georeference"):
        g = row.get(gk)
        if isinstance(g, dict):
            c = g.get("coordinates")
            if isinstance(c, list) and len(c) >= 2 and all(isinstance(v, (int, float)) for v in c[:2]):
                return float(c[1]), float(c[0])
            if g.get("type") in ("LineString", "MultiLineString") and isinstance(c, list) and c:
                pts = c if g["type"] == "LineString" else [pt for part in c for pt in part]
                if pts:  # midpoint vertex of the block-face line
                    m = pts[len(pts) // 2]
                    return float(m[1]), float(m[0])
            if "latitude" in g and "longitude" in g:
                return float(g["latitude"]), float(g["longitude"])
    x = pick(row, "sign_x_coord", "x_coord", "xcoord", "x_coordinate")
    y = pick(row, "sign_y_coord", "y_coord", "ycoord", "y_coordinate")
    if x is not None and y is not None and transformer is not None:
        try:
            lng_, lat_ = transformer.transform(float(x), float(y))
            return lat_, lng_
        except Exception:  # noqa: BLE001
            return None
    return None


def in_bbox(lat: float, lng: float, bbox: tuple[float, float, float, float]) -> bool:
    return bbox[0] <= lat <= bbox[2] and bbox[1] <= lng <= bbox[3]


# --------------------------------------------------------------------------------------
# Fetching
# --------------------------------------------------------------------------------------

class TruncatedFetchError(RuntimeError):
    """A Socrata query still had more rows when the max_rows ceiling was reached. Shipping that would be silent data loss."""


class Fetcher:
    def __init__(self, app_token: Optional[str], page_size: int = 50_000, max_rows: int = 600_000):
        import httpx  # local import so unit tests of the parser do not need httpx

        headers = {"Accept": "application/json", "User-Agent": "BronxCurbWatch-ETL/1.0"}
        if app_token:
            headers["X-App-Token"] = app_token
        self.client = httpx.Client(headers=headers, timeout=120.0, follow_redirects=True)
        self.page_size = page_size
        self.max_rows = max_rows

    def _get(self, url: str, params: dict[str, Any]) -> list[dict[str, Any]]:
        last: Optional[Exception] = None
        for attempt in range(4):
            try:
                r = self.client.get(url, params=params)
                if r.status_code == 400:
                    raise ValueError(f"400 from {url}: {r.text[:200]}")
                r.raise_for_status()
                return r.json()
            except ValueError:
                raise
            except Exception as e:  # noqa: BLE001
                last = e
                time.sleep(1.5 * (attempt + 1))
        raise RuntimeError(f"giving up on {url}: {last}")

    def fetch(self, url: str, where: Optional[str] = None) -> list[dict[str, Any]]:
        rows: list[dict[str, Any]] = []
        offset = 0
        while True:
            if offset >= self.max_rows:
                # The last page was full and we are at the ceiling: more rows may exist. Fail instead of returning a prefix.
                raise TruncatedFetchError(
                    f"{url}: reached max_rows={self.max_rows:,} with more data available; raise max_rows or narrow the query")
            params: dict[str, Any] = {"$limit": self.page_size, "$offset": offset, "$order": ":id"}
            if where:
                params["$where"] = where
            page = self._get(url, params)
            rows.extend(page)
            if len(page) < self.page_size:
                return rows
            offset += self.page_size

    def fetch_borough(self, dataset: str, boro: str, where_templates: list[str]) -> list[dict[str, Any]]:
        """Try borough-filtered queries first; fall back to everything + client-side bbox filtering."""
        url = f"{SOCRATA_BASE}/{dataset}.json"
        aliases = ",".join(f"'{a}'" for a in BORO_ALIASES[boro])
        for tpl in where_templates:
            try:
                rows = self.fetch(url, tpl.format(aliases=aliases))
                if rows:
                    return rows
            except ValueError:      # a rejected filter (HTTP 400): try the next template. TruncatedFetchError is NOT caught.
                continue
        return self.fetch(url, None)


# --------------------------------------------------------------------------------------
# Pack builder
# --------------------------------------------------------------------------------------

def _now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _sid(*parts: str) -> str:
    return hashlib.sha1("|".join(parts).encode()).hexdigest()[:16]


@dataclass
class SignRow:
    sign_id: str
    street: str
    from_street: str
    to_street: str
    side: str
    lat: float
    lng: float
    text: str
    distance_ft: Optional[float] = None


class PackBuilder:
    def __init__(self, boro: str, out_dir: Path, source: str):
        self.boro = boro
        self.out_dir = out_dir
        self.source = source
        self.stats: dict[str, int] = {}
        self.updated_at = _now_iso()
        self.path = out_dir / PACK_FILENAMES[boro]

    # ---- helpers -------------------------------------------------------------------
    def _bump(self, key: str, n: int = 1) -> None:
        self.stats[key] = self.stats.get(key, 0) + n

    def build(
        self,
        signs: list[SignRow],
        hydrants: list[tuple[str, float, float]],
        meters: list[dict[str, Any]],
        permits: list[dict[str, Any]],
        links: list[dict[str, Any]],
        garages: list[dict[str, Any]],
        stops: list[tuple[str, str, str, float, float]],
        overlays: list[dict[str, Any]],
    ) -> Path:
        self.out_dir.mkdir(parents=True, exist_ok=True)
        tmp = self.path.with_suffix(".db.tmp")
        if tmp.exists():
            tmp.unlink()
        con = sqlite3.connect(tmp)
        con.executescript(SCHEMA_SQL)
        ts = self.updated_at

        # --- overlays -------------------------------------------------------------
        ibz_polys: list[list[tuple[float, float]]] = []
        for ov in overlays:
            poly = [(float(a), float(b)) for a, b in ov["polygon"]]
            if ov["kind"] == "IBZ":
                ibz_polys.append(poly)
            con.execute(
                "INSERT OR REPLACE INTO overlays VALUES(?,?,?,?,?,?,?,?,?)",
                (ov["overlay_id"], ov["kind"], ov["name"], json.dumps(poly),
                 min(p[0] for p in poly), max(p[0] for p in poly),
                 min(p[1] for p in poly), max(p[1] for p in poly), json.dumps(ov.get("meta", {}))),
            )

        # --- segments & rules -------------------------------------------------------
        groups: dict[tuple[str, str, str, str], list[SignRow]] = {}
        for s in signs:
            key = (norm_street(s.street), norm_street(s.from_street), norm_street(s.to_street), s.side)
            groups.setdefault(key, []).append(s)

        seg_ids: dict[tuple[str, str, str, str], str] = {}
        seg_rows: dict[str, dict[str, Any]] = {}
        for key, rows in groups.items():
            street, frm, to, side = key
            lat = sum(r.lat for r in rows) / len(rows)
            lng = sum(r.lng for r in rows) / len(rows)
            extent = max((haversine_m(a.lat, a.lng, b.lat, b.lng) for a in rows for b in rows), default=0.0) * FT_PER_M
            dists = [r.distance_ft for r in rows if r.distance_ft is not None]
            if dists and max(dists) - min(dists) > 40:
                length = max(dists) - min(dists) + 40.0
            elif extent > 40:
                length = extent + 40.0
            else:
                length = 200.0
            sid = _sid(self.boro, *key)
            seg_ids[key] = sid
            seg_rows[sid] = {
                "segment_id": sid, "street": street, "from": frm, "to": to, "side": side,
                "lat": lat, "lng": lng, "length": max(80.0, length), "rows": rows,
                "axis": street_axis_deg([(r.lat, r.lng) for r in rows]),
            }

        for sid, s in seg_rows.items():
            opp_key = (s["street"], s["from"], s["to"], _OPPOSITE.get(s["side"], s["side"]))
            s["opposite"] = seg_ids.get(opp_key)
            opp = seg_rows.get(s["opposite"]) if s["opposite"] else None
            s["bearing"] = bearing_deg(s["lat"], s["lng"], opp["lat"], opp["lng"]) if opp else None

        # hydrants -> nearest segment (<= 90 m); each hydrant masks 15 ft on both sides along the curb
        hydrant_hits: dict[str, int] = {}
        hyd_assign: dict[str, Optional[str]] = {}
        seg_list = list(seg_rows.values())
        for hid, hlat, hlng in hydrants:
            best, best_d = None, 1e12
            for s in seg_list:
                if abs(s["lat"] - hlat) > 0.002 or abs(s["lng"] - hlng) > 0.003:
                    continue
                d = haversine_m(hlat, hlng, s["lat"], s["lng"])
                if d < best_d:
                    best, best_d = s, d
            if best is not None and best_d <= HYDRANT_SEGMENT_ASSIGN_M:
                hydrant_hits[best["segment_id"]] = hydrant_hits.get(best["segment_id"], 0) + 1
                hyd_assign[hid] = best["segment_id"]
            else:
                hyd_assign[hid] = None
        self._bump("hydrants_assigned", sum(1 for v in hyd_assign.values() if v))

        # meter-zone -> segment
        def nearest_segment(lat: float, lng: float, max_m: float) -> Optional[str]:
            best, best_d = None, 1e12
            for s in seg_list:
                if abs(s["lat"] - lat) > 0.003 or abs(s["lng"] - lng) > 0.004:
                    continue
                d = haversine_m(lat, lng, s["lat"], s["lng"])
                if d < best_d:
                    best, best_d = s["segment_id"], d
            return best if best_d <= max_m else None

        meter_by_seg: dict[str, int] = {}
        for m in meters:
            sid = nearest_segment(m["lat"], m["lng"], 80.0)
            m["segment_id"] = sid
            if sid:
                meter_by_seg[sid] = meter_by_seg.get(sid, 0) + 1

        # transit proximity
        def feeder_m(lat: float, lng: float) -> Optional[float]:
            best = None
            for _sid_, _n, _k, slat, slng in stops:
                if abs(slat - lat) > 0.02 or abs(slng - lng) > 0.03:
                    continue
                d = haversine_m(lat, lng, slat, slng)
                if best is None or d < best:
                    best = d
            return best

        # persist segments + rules
        for sid, s in seg_rows.items():
            per_sign = [(r, parse_sign_rules(r.text)) for r in s["rows"]]
            rules = [(r, p) for r, ps in per_sign for p in ps]
            self._bump("signs_total", len(per_sign))
            self._bump("signs_parsed", sum(1 for _, ps in per_sign if ps))
            is_comm = any(p.category == "COMMERCIAL_LOADING_ONLY" for _, p in rules) or meter_by_seg.get(sid, 0) > 0
            in_ibz = any(point_in_polygon(s["lat"], s["lng"], poly) for poly in ibz_polys)
            zone = "M" if in_ibz else ("C" if is_comm else "R")
            is_pkwy = int(any(re.search(p, s["street"]) for p in PARKWAY_NAME_PATTERNS))
            ace = [rt for rt, pats in ACE_CORRIDORS.items() if any(re.search(p, s["street"]) for p in pats)]
            usable = max(0.0, s["length"] - 2 * HYDRANT_CLEARANCE_FT * hydrant_hits.get(sid, 0))
            con.execute(
                "INSERT INTO curb_segments VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (sid, self.boro, s["street"], s["from"], s["to"], s["side"], _SIDE_NAMES.get(s["side"], s["side"]),
                 s["opposite"], s["lat"], s["lng"], s["bearing"], round(s["length"], 1), round(usable, 1),
                 zone, is_pkwy, ",".join(ace) or None, 0, feeder_m(s["lat"], s["lng"]), ts, s["axis"]),
            )
            try:  # late import: sign_classes imports this module
                from . import sign_classes as _SC
            except ImportError:
                import sign_classes as _SC  # type: ignore[no-redef]

            notice_counts: dict[str, int] = {}
            for r, _ps in per_sign:
                c = _SC.classify_sign(r.text)
                if c.kind in (_SC.VERIFY, _SC.ORIENTATION):
                    notice_counts[c.kind] = notice_counts.get(c.kind, 0) + 1
            for kind, n in notice_counts.items():
                con.execute("INSERT INTO sign_notices VALUES(?,?,?)", (sid, kind, n))
            seen: set[str] = set()
            for r, p in rules:
                rid = _sid(sid, r.sign_id, p.category, str(p.days_mask), str(p.start_min), str(p.end_min))
                if rid in seen:
                    continue
                seen.add(rid)
                con.execute(
                    "INSERT INTO sign_rules VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                    (rid, sid, p.category, p.priority, p.days_mask, p.start_min, p.end_min, p.max_stay_min,
                     int(p.is_paid), int(p.school_days_only), ",".join(p.permit_exempt) or None,
                     p.raw_text, r.sign_id, ts),
                )

        for hid, hlat, hlng in hydrants:
            con.execute("INSERT OR REPLACE INTO hydrants VALUES(?,?,?,?)", (hid, hlat, hlng, hyd_assign.get(hid)))

        for m in meters:
            con.execute(
                "INSERT OR REPLACE INTO meter_zones VALUES(?,?,?,?,?,?,?,?)",
                (m["zone_id"], m.get("segment_id"), m["lat"], m["lng"], m.get("meter_no"),
                 m.get("rate_cents_hr"), m.get("max_minutes"), ts),
            )

        # permits: link by street name (+ from/to when available)
        by_street: dict[str, list[str]] = {}
        for sid, s in seg_rows.items():
            by_street.setdefault(s["street"], []).append(sid)
        for p in permits:
            street = norm_street(p["street"])
            cands = by_street.get(street, [])
            frm, to = norm_street(p.get("from_street")), norm_street(p.get("to_street"))
            narrowed = [sid for sid in cands if (not frm or seg_rows[sid]["from"] in (frm, to) or seg_rows[sid]["to"] in (frm, to))]
            for sid in (narrowed or cands):
                con.execute(
                    "INSERT OR REPLACE INTO construction_permits VALUES(?,?,?,?,?,?,?)",
                    (f"{p['permit_id']}:{sid}", sid, street, p["start_ts"], p["end_ts"], p.get("purpose"), ts),
                )
                self._bump("permit_links")

        for a in links:
            sid = nearest_segment(a["lat"], a["lng"], 45.0)
            con.execute(
                "INSERT OR REPLACE INTO linknyc_anchors VALUES(?,?,?,?,?,?,?)",
                (a["anchor_id"], a.get("bssid"), a.get("ssid") or "LinkNYC Free Wi-Fi", a["lat"], a["lng"], sid, ts),
            )

        for g in garages:
            con.execute(
                "INSERT OR REPLACE INTO garages VALUES(?,?,?,?,?,?,?,?,?)",
                (g["garage_id"], g["name"], g.get("address"), g["lat"], g["lng"], g.get("max_height_ft"),
                 g.get("suv_surcharge"), g.get("capacity"), ts),
            )
        for st in stops:
            con.execute("INSERT OR REPLACE INTO transit_stops VALUES(?,?,?,?,?)", st)

        meta = {
            "schema_version": str(SCHEMA_VERSION), "boro_code": self.boro, "boro_name": BORO_NAMES[self.boro],
            "built_at": ts, "source": self.source, "datasets": json.dumps(DATASETS),
            "stats": json.dumps(self.stats),
        }
        con.executemany("INSERT INTO meta VALUES(?,?)", list(meta.items()))
        con.commit()
        for tbl in ("curb_segments", "sign_rules", "hydrants", "meter_zones", "construction_permits",
                    "linknyc_anchors", "garages", "overlays", "transit_stops"):
            n = con.execute(f"SELECT COUNT(*) FROM {tbl}").fetchone()[0]
            self.stats[f"rows_{tbl}"] = n
        con.execute("UPDATE meta SET value=? WHERE key='stats'", (json.dumps(self.stats),))
        con.commit()
        con.execute("VACUUM")
        con.close()
        os.replace(tmp, self.path)
        return self.path


# --------------------------------------------------------------------------------------
# Live ingestion
# --------------------------------------------------------------------------------------

def _num(v: Any) -> Optional[float]:
    try:
        return float(v)
    except (TypeError, ValueError):
        return None


def _iso(v: Any) -> Optional[str]:
    if not v:
        return None
    s = str(v).replace("Z", "")
    for fmt in ("%Y-%m-%dT%H:%M:%S.%f", "%Y-%m-%dT%H:%M:%S", "%Y-%m-%d", "%m/%d/%Y %H:%M:%S", "%m/%d/%Y"):
        try:
            return datetime.strptime(s, fmt).replace(tzinfo=timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        except ValueError:
            continue
    return None


def load_garages_from_pack(path: Path) -> list[dict[str, Any]]:
    """Garage rows of an existing pack, for `--reuse-garages-from` when the upstream dataset is down. Explicit opt-in only."""
    con = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    try:
        cols = ("garage_id", "name", "address", "lat", "lng", "max_height_ft", "suv_surcharge", "capacity")
        return [dict(zip(cols, r)) for r in con.execute("SELECT " + ",".join(cols) + " FROM garages")]
    finally:
        con.close()


def fetch_signs(boro: str, fetcher: "Fetcher", limit: Optional[int] = None, tf: Any = None) -> tuple[list["SignRow"], int, int]:
    """Download and clean the borough's sign rows. Returns (usable signs, rows fetched, rows skipped)."""
    if tf is None:
        from pyproj import Transformer

        tf = Transformer.from_crs(2263, 4326, always_xy=True)
    bbox = BORO_BBOX[boro]
    cap = (lambda rows: rows[:limit]) if limit else (lambda rows: rows)
    skipped_signs = 0
    sign_rows = cap(fetcher.fetch_borough(
        DATASETS["signs"], boro,
        ["borough in({aliases})", "boro in({aliases})", "borough_code in({aliases})"]))
    signs: list[SignRow] = []
    for i, r in enumerate(sign_rows):
        ll = row_latlng(r, tf)
        text = pick(r, "sign_description", "signdescription", "description", "sign_text", "regulation")
        street = pick(r, "on_street", "main_street", "street", "on_street_name")
        if not ll or not text or not street or not in_bbox(ll[0], ll[1], bbox):
            skipped_signs += 1
            continue
        side = str(pick(r, "side_of_street", "side", "sos") or "?").strip().upper()[:1]
        if side not in _SIDE_NAMES:
            skipped_signs += 1
            continue
        signs.append(SignRow(
            sign_id=str(pick(r, "order_number", "sign_id", "record_id", "objectid") or f"row{i}") + f"#{i}",
            street=str(street), from_street=str(pick(r, "from_street", "from_street_name", "from") or ""),
            to_street=str(pick(r, "to_street", "to_street_name", "to") or ""), side=side,
            lat=ll[0], lng=ll[1], text=str(text), distance_ft=_num(pick(r, "distance_from_intersection", "distance")),
        ))
    return signs, len(sign_rows), skipped_signs


def ingest_live(boro: str, fetcher: Fetcher, limit: Optional[int], reuse_garages_from: Optional[Path] = None) -> dict[str, Any]:
    from pyproj import Transformer

    tf = Transformer.from_crs(2263, 4326, always_xy=True)
    bbox = BORO_BBOX[boro]
    cap = (lambda rows: rows[:limit]) if limit else (lambda rows: rows)

    def log(msg: str) -> None:
        print(f"[etl] {msg}", file=sys.stderr, flush=True)

    skipped = {"signs": 0, "hydrants": 0, "meters": 0, "links": 0, "garages": 0, "permits": 0}

    # Signs
    signs, n_fetched, n_skipped_signs = fetch_signs(boro, fetcher, limit, tf)
    skipped["signs"] += n_skipped_signs
    sign_rows = range(n_fetched)  # only its length is used below
    log(f"signs: {len(signs)} usable / {len(sign_rows)} fetched")

    # Hydrants
    hyds: list[tuple[str, float, float]] = []
    for i, r in enumerate(cap(fetcher.fetch(f"{SOCRATA_BASE}/{DATASETS['hydrants']}.json"))):
        ll = row_latlng(r, tf)
        if ll and in_bbox(ll[0], ll[1], bbox):
            hyds.append((str(pick(r, "unitid", "hydrant_id", "objectid", "facilityid") or f"h{i}"), ll[0], ll[1]))
        else:
            skipped["hydrants"] += 1
    log(f"hydrants: {len(hyds)}")

    # Meters
    meters: list[dict[str, Any]] = []
    for i, r in enumerate(cap(fetcher.fetch_borough(
            DATASETS["meters"], boro, ["borough in({aliases})", "boro in({aliases})"]))):
        ll = row_latlng(r, tf)
        if not ll or not in_bbox(ll[0], ll[1], bbox):
            skipped["meters"] += 1
            continue
        rate_txt = str(pick(r, "all_vehi_2", "rate", "hourly_rate") or "")
        m_rate = re.search(r"\$\s*(\d+(?:\.\d+)?)", rate_txt)
        rate = float(m_rate.group(1)) if m_rate else _num(pick(r, "rate", "hourly_rate"))
        m_lim = re.search(r"(\d+)\s*(hour|hr|min)", str(pick(r, "all_vehicl") or ""), re.I)
        limit_min = (int(m_lim.group(1)) * (60 if m_lim.group(2).lower().startswith("h") else 1)) if m_lim else None
        meters.append({
            "zone_id": str(pick(r, "pay_by_cel", "meter_number", "meter_no", "objectid", "zone_id") or f"m{i}"),
            "meter_no": str(pick(r, "meter_number", "meter_no") or ""), "lat": ll[0], "lng": ll[1],
            "rate_cents_hr": int(round(rate * 100)) if rate is not None and rate < 20 else (int(rate) if rate else None),
            "max_minutes": limit_min or int(_num(pick(r, "max_minutes", "time_limit_minutes")) or 120),
        })
    log(f"meters: {len(meters)}")

    # Construction permits
    permits: list[dict[str, Any]] = []
    for i, r in enumerate(cap(fetcher.fetch_borough(
            DATASETS["permits"], boro, [
                "upper(boroughname) in({aliases}) AND issuedworkenddate >= '" + (_dt.datetime.now(_dt.timezone.utc) - _dt.timedelta(days=2)).strftime("%Y-%m-%dT00:00:00") +
                "' AND issuedworkstartdate <= '" + (_dt.datetime.now(_dt.timezone.utc) + _dt.timedelta(days=60)).strftime("%Y-%m-%dT00:00:00") + "'"]))):
        street = pick(r, "onstreetname", "on_street_name", "on_street")
        start = _iso(pick(r, "issuedworkstartdate", "issued_work_start_date", "permit_start", "start_date"))
        end = _iso(pick(r, "issuedworkenddate", "issued_work_end_date", "permit_end", "end_date"))
        if not street or not start or not end:
            skipped["permits"] += 1
            continue
        permits.append({
            "permit_id": str(pick(r, "permitnumber", "permit_number", "objectid") or f"p{i}"),
            "street": street, "from_street": pick(r, "fromstreetname", "from_street_name"),
            "to_street": pick(r, "tostreetname", "to_street_name"), "start_ts": start, "end_ts": end,
            "purpose": pick(r, "purpose", "permittypedescription", "permit_type"),
        })
    log(f"permits: {len(permits)}")

    # LinkNYC
    links: list[dict[str, Any]] = []
    for i, r in enumerate(cap(fetcher.fetch(f"{SOCRATA_BASE}/{DATASETS['linknyc']}.json"))):
        ll = row_latlng(r, tf)
        if not ll or not in_bbox(ll[0], ll[1], bbox):
            skipped["links"] += 1
            continue
        links.append({
            "anchor_id": str(pick(r, "link_site_id", "linkid", "site_id", "objectid") or f"l{i}"),
            "bssid": (str(pick(r, "bssid", "mac_address", "wifi_bssid")).lower() if pick(r, "bssid", "mac_address", "wifi_bssid") else None),
            "ssid": "LinkNYC Free Wi-Fi", "lat": ll[0], "lng": ll[1],
        })
    log(f"linknyc: {len(links)} ({sum(1 for a in links if a['bssid'])} with BSSID)")

    # Garages (DCWP)
    garages: list[dict[str, Any]] = []
    try:
        garage_rows = list(cap(fetcher.fetch(
            f"{SOCRATA_BASE}/{DATASETS['garages']}.json",
            "business_category = 'Garage & Parking Lot' AND license_status = 'Active' AND address_borough = '" + {'B':'Bronx','M':'Manhattan','Q':'Queens','K':'Brooklyn','R':'Staten Island'}[boro] + "'")))
    except TruncatedFetchError:
        raise  # a prefix of the dataset is wrong data, never reused around
    except RuntimeError as e:
        if reuse_garages_from is None:
            raise
        garages = load_garages_from_pack(reuse_garages_from)
        skipped["garages_reused_from_old_pack"] = len(garages)
        log(f"WARNING garages dataset unavailable ({e}); REUSING {len(garages)} garages from {reuse_garages_from} (explicit --reuse-garages-from)")
        garage_rows = []
    for i, r in enumerate(garage_rows):
        ll = row_latlng(r, tf)
        if not ll or not in_bbox(ll[0], ll[1], bbox):
            skipped["garages"] += 1
            continue
        addr = " ".join(str(x) for x in (pick(r, "address_building"), pick(r, "address_street_name")) if x)
        garages.append({
            "garage_id": str(pick(r, "license_nbr", "dca_license_number", "objectid") or f"g{i}"),
            "name": str(pick(r, "dba_trade_name", "business_name", "name") or "Garage"), "address": addr or None,
            "lat": ll[0], "lng": ll[1], "max_height_ft": None, "suv_surcharge": None,
            "capacity": int((re.search(r"Vehicle Capacity:\s*(\d+)", str(r.get("detail") or "")) or [None, 0])[1] or 0) or None,
        })
    log(f"garages: {len(garages)}")

    # Transit
    stops: list[tuple[str, str, str, float, float]] = []
    try:
        for r in fetcher.fetch(SUBWAY_STATIONS_URL):
            ll = row_latlng(r)
            if ll and in_bbox(ll[0], ll[1], (bbox[0] - 0.02, bbox[1] - 0.03, bbox[2] + 0.02, bbox[3] + 0.03)):
                stops.append((f"sub-{pick(r, 'station_id', 'complex_id', 'gtfs_stop_id') or len(stops)}",
                              str(pick(r, "stop_name", "station_name") or "Subway"), "subway", ll[0], ll[1]))
    except Exception as e:  # noqa: BLE001
        log(f"subway stations unavailable ({e}); continuing with Metro-North only")
    if boro == "B":
        stops += [(i, n, "metro-north", la, ln) for i, n, la, ln in METRO_NORTH_BRONX]
    log(f"transit stops: {len(stops)}")

    return {"signs": signs, "hydrants": hyds, "meters": meters, "permits": permits, "links": links,
            "garages": garages, "stops": stops, "skipped": skipped}


# --------------------------------------------------------------------------------------
# Offline synthetic fixture (clearly labelled; for CI, demos and smoke tests only)
# --------------------------------------------------------------------------------------

FIXTURE_BLOCKS = [
    # street, from, to, lat, lng, axis ("NS" street has E/W curbs, "EW" street has N/S curbs)
    ("GRAND CONCOURSE", "E 161 ST", "E 162 ST", 40.8285, -73.9230, "NS"),
    ("WALTON AVE", "E 161 ST", "E 162 ST", 40.8290, -73.9215, "NS"),
    ("RIVER AVE", "E 161 ST", "E 162 ST", 40.8280, -73.9270, "NS"),
    ("E FORDHAM RD", "GRAND CONCOURSE", "WALTON AVE", 40.8614, -73.8920, "EW"),
    ("E FORDHAM RD", "WALTON AVE", "VALENTINE AVE", 40.8618, -73.8895, "EW"),
    ("WEBSTER AVE", "E 188 ST", "E 189 ST", 40.8590, -73.8957, "NS"),
    ("ARTHUR AVE", "E 187 ST", "E 188 ST", 40.8545, -73.8886, "NS"),
    ("E TREMONT AVE", "WALTON AVE", "VALENTINE AVE", 40.8478, -73.9000, "EW"),
    ("HUNTS POINT AVE", "E 163 ST", "BRUCKNER BLVD", 40.8130, -73.8830, "NS"),
    ("LAFAYETTE AVE", "EDGEWATER RD", "HUNTS POINT AVE", 40.8112, -73.8890, "EW"),
    ("E 138 ST", "WILLIS AVE", "BROOK AVE", 40.8092, -73.9190, "EW"),
    ("PELHAM PKWY S", "WILLIAMSBRIDGE RD", "ARNOW AVE", 40.8570, -73.8610, "EW"),
    ("E 149 ST", "THIRD AVE", "COURTLANDT AVE", 40.8165, -73.9185, "EW"),
    ("MORRIS PARK AVE", "E TREMONT AVE", "WESTCHESTER SQ", 40.8392, -73.8450, "NS"),
]
FIXTURE_TEMPLATES = [
    ["NO PARKING 11:30AM-1PM TUES & FRI (BROOM SYMBOL)", "2 HR PARKING 8AM-7PM EXCEPT SUNDAY"],
    ["NO STANDING 7AM-10AM MON THRU FRI", "NO PARKING 8:30AM-10AM MON & THURS (BROOM SYMBOL)"],
    ["NO PARKING 9AM-4PM SCHOOL DAYS", "NO PARKING 11AM-12:30PM MON & THURS (STREET CLEANING)"],
    ["COMMERCIAL VEHICLES ONLY 7AM-7PM MON THRU SAT", "NO STANDING EXCEPT TRUCKS LOADING AND UNLOADING 7AM-7PM EXCEPT SUNDAY"],
    ["1 HR METERED PARKING 8AM-7PM EXCEPT SUNDAY", "NO PARKING 8AM-9AM TUES (BROOM SYMBOL)"],
    ["NO STOPPING ANYTIME", "BUS STOP NO STANDING ANYTIME"],
    ["NO PARKING EXCEPT AUTHORIZED PRESS VEHICLES 6AM-6PM", "NO PARKING 10AM-11:30AM WED & SAT (BROOM SYMBOL)"],
]


def fixture_data(boro: str) -> dict[str, Any]:
    if boro != "B":
        raise SystemExit("--fixture only ships Bronx data; run live ingestion for other boroughs")
    signs: list[SignRow] = []
    hydrants: list[tuple[str, float, float]] = []
    meters: list[dict[str, Any]] = []
    links: list[dict[str, Any]] = []
    permits: list[dict[str, Any]] = []
    for i, (street, frm, to, lat, lng, axis) in enumerate(FIXTURE_BLOCKS):
        sides = (("W", "E") if axis == "NS" else ("N", "S"))
        for si, side in enumerate(sides):
            base = -0.00006 if axis == "NS" else 0.00006   # W curb is west of the centreline, N curb is north
            off = base if si == 0 else -base
            for k in range(3):
                t = (k - 1) * 0.00035
                slat = lat + (t if axis == "NS" else off)
                slng = lng + (off if axis == "NS" else t)
                texts = FIXTURE_TEMPLATES[(i + si + k) % len(FIXTURE_TEMPLATES)]
                signs.append(SignRow(f"fx{i}-{si}-{k}", street, frm, to, side, slat, slng,
                                     texts[k % len(texts)], distance_ft=60.0 + 70.0 * k))
        hydrants.append((f"fxh{i}", lat + 0.00008, lng + 0.00008))
        if i % 3 == 0:
            meters.append({"zone_id": f"fxm{i}", "meter_no": f"{1000 + i}", "lat": lat, "lng": lng,
                           "rate_cents_hr": 450, "max_minutes": 120})
        links.append({"anchor_id": f"fxl{i}", "bssid": f"02:00:00:00:{i:02x}:01", "ssid": "LinkNYC Free Wi-Fi",
                      "lat": lat + 0.00005, "lng": lng + 0.00005})
    tomorrow = datetime.now(timezone.utc).replace(hour=0, minute=0, second=0, microsecond=0) + timedelta(days=1)
    permits.append({"permit_id": "fxp1", "street": "WEBSTER AVE", "from_street": "E 188 ST", "to_street": "E 189 ST",
                    "start_ts": tomorrow.strftime("%Y-%m-%dT%H:%M:%SZ"),
                    "end_ts": (tomorrow + timedelta(days=3)).strftime("%Y-%m-%dT%H:%M:%SZ"),
                    "purpose": "Water main replacement (synthetic)"})
    garages = [
        {"garage_id": "fxg1", "name": "Concourse Plaza Garage (synthetic)", "address": "E 161 St", "lat": 40.8272,
         "lng": -73.9222, "max_height_ft": 7.0, "suv_surcharge": 1, "capacity": 220},
        {"garage_id": "fxg2", "name": "Fordham Plaza Parking (synthetic)", "address": "E Fordham Rd", "lat": 40.8608,
         "lng": -73.8903, "max_height_ft": 6.5, "suv_surcharge": 0, "capacity": 90},
    ]
    stops = [(i, n, "metro-north", la, ln) for i, n, la, ln in METRO_NORTH_BRONX]
    stops += [("sub-161", "161 St-Yankee Stadium", "subway", 40.8279, -73.9254),
              ("sub-fordham", "Fordham Rd (4)", "subway", 40.8627, -73.9010),
              ("sub-tremont", "Tremont Av (B/D)", "subway", 40.8402, -73.9059)]
    return {"signs": signs, "hydrants": hydrants, "meters": meters, "permits": permits, "links": links,
            "garages": garages, "stops": stops, "skipped": {}}


def build_overlays(boro: str, extra_json: Optional[Path]) -> list[dict[str, Any]]:
    overlays: list[dict[str, Any]] = []
    if boro == "B":
        overlays += [dict(o) for o in BRONX_OVERLAYS]
        overlays.append({
            "overlay_id": "stadium-yankee", "kind": "STADIUM", "name": "Yankee Stadium event perimeter",
            "polygon": circle_polygon(YANKEE_STADIUM[0], YANKEE_STADIUM[1], 450.0),
            "meta": {"venue": "Yankee Stadium", "radius_m": 450},
        })
    if extra_json and extra_json.exists():
        overlays += json.loads(extra_json.read_text())
    return overlays


def main(argv: Optional[Iterable[str]] = None) -> int:
    ap = argparse.ArgumentParser(description="Build a Bronx CurbWatch SQLite pack")
    ap.add_argument("--borough", default="B", choices=sorted(PACK_FILENAMES))
    ap.add_argument("--out", default="out", help="output directory (default ./out)")
    ap.add_argument("--fixture", action="store_true", help="use offline synthetic data instead of NYC Open Data")
    ap.add_argument("--limit", type=int, default=None, help="cap rows per dataset (smoke tests)")
    ap.add_argument("--overlays-json", type=Path, default=None, help="extra overlay polygons to merge")
    ap.add_argument("--manifest", action="store_true", help="regenerate packs manifest.json after build")
    ap.add_argument("--reuse-garages-from", type=Path, default=None, help="if the garages dataset is down, copy the garage rows from this existing pack (explicit opt-in; logged as a warning)")
    args = ap.parse_args(list(argv) if argv is not None else None)

    out_dir = Path(args.out)
    if args.fixture:
        data, source = fixture_data(args.borough), "fixture-synthetic"
    else:
        fetcher = Fetcher(os.environ.get("SOCRATA_APP_TOKEN"))
        data, source = ingest_live(args.borough, fetcher, args.limit, args.reuse_garages_from), "nyc-open-data"
        print(f"[etl] skipped rows (no geometry / unusable): {data['skipped']}", file=sys.stderr)
        if not data["signs"]:
            print("[etl] ERROR: zero usable sign rows. Check dataset IDs / column names in the schema notes.",
                  file=sys.stderr)
            return 2

    builder = PackBuilder(args.borough, out_dir, source)
    path = builder.build(
        data["signs"], data["hydrants"], data["meters"], data["permits"], data["links"], data["garages"],
        data["stops"], build_overlays(args.borough, args.overlays_json))
    print(f"[etl] wrote {path} ({path.stat().st_size / 1024:.1f} KiB) stats={json.dumps(builder.stats)}")

    if args.manifest:
        sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
        from api.pack_manifest_sync import write_manifest

        write_manifest(out_dir)
        print(f"[etl] wrote {out_dir / 'manifest.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
