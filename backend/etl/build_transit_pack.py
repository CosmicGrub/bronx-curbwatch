#!/usr/bin/env python3
"""Build bronx_transit.db, the standalone transit pack (subway, SIR, Metro-North, buses, bus lanes, ACE status).

Standard library only.  Usage:
    python3 backend/etl/build_transit_pack.py [--out PATH] [--cache DIR] [--fixture] [--today YYYY-MM-DD]

Defaults: --out mobile/assets/db/bronx_transit.db (relative to the repo root), downloads go to a temp dir
unless --cache is given (zips and SODA JSON are kept there and re-used).  --fixture builds a tiny synthetic
pack offline (used by the tests); it goes through exactly the same transform code as the live build.

SCOPE (documented decisions)
  * Bronx box lat 40.78..40.92, lng -73.94..-73.74.  Stops, stations and entrances are kept if they fall in
    the box PADDED by 0.02 deg (lat 40.76..40.94, lng -73.96..-73.72), which therefore also catches the
    northern tip of Manhattan, the edge of Queens/Rikers and Westchester (Yonkers, Mount Vernon, Pelham).
    Lines are clipped to the same padded box (a polyline that leaves and re-enters becomes several rows
    whose shape_id gets a "~2", "~3" ... suffix).  Bus lanes are kept by their MIDPOINT inside the UNPADDED
    Bronx box (lanes are parking rules, so we do not carry lanes from other boroughs in the pad).
  * Subway/SIR: stations from data.ny.gov 5f5g-n3cz (one row per complex_id already; rows are merged by
    complex_id defensively), entrances from i9wp-a4ja, lines from gtfs_subway.zip (shapes+trips+routes).
  * Metro-North: stops.txt + shapes of gtfsmnr.zip.  Route letters come from stop_times.txt (which routes
    serve the stop).  ADA is NOT taken from MNR's wheelchair_boarding: it is set to 0 (unknown) and the
    stations.source text says so.
  * Buses: the data.ny.gov bus datasets (2ucp-7wg5 stops, bzwk-3hb4 shapes) cover ALL boroughs and carry an
    in_effect flag for the current schedule bundle, so routes that enter the box from Manhattan/Queens
    (M, Q, BxM express ...) are included "for free"; gtfs_bx.zip / gtfs_m / gtfs_q are not needed and are
    not downloaded.  Only in_effect = true rows are used (older bundles are history).  School-only routes
    (route_type School / School Limited) are skipped.  route_type -> lines.kind: Local, Limited -> bus-local,
    SBS -> bus-sbs, Express -> bus-express.
  * lines.route_id and bus_stops.routes use the public SHORT name (e.g. 'Bx12-SBS', 'M60-SBS').  The ACE
    dataset publishes 'BX12+' which is the dataset route_id of the same route, so ace_routes.route is mapped to
    the short name when the route exists in the bus data; otherwise the published text is kept.  The published
    text is always preserved in ace_routes.source.

ACE STATUS RULE (ace_status below; ki2b-sg5y has only route / program / implementation_date, no fine date)
  * Rows with program 'ACE' are used; the earliest ACE implementation_date D of a route is its start.
    ABLE (older bus-lane-only pilot) rows are used only if a route has no ACE row, and then status is 'unknown'
    (it enforces the lane only, not stops).
  * MTA says every ACE route has a 60-day warning period first.  The dataset does not say whether D is the
    first warning day or the first fine day; we take D as the start of the warning period (conservative
    towards "warning"), so fines start at D + 60 days.
  * today >= D + 60 days  -> 'fining'; D <= today < D + 60 days -> 'warning'; D > today -> 'warning'
    (scheduled, not started); no usable date -> 'unknown'.
  * start_date stores D (the published implementation date, ISO) so it can be checked against the source.
"""
import argparse
import csv
import datetime as dt
import hashlib
import io
import json
import math
import os
import sqlite3
import sys
import tempfile
import time
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent.parent
DEFAULT_OUT = REPO / "mobile" / "assets" / "db" / "bronx_transit.db"

BOX = (40.78, 40.92, -73.94, -73.74)  # lat_min, lat_max, lng_min, lng_max
PAD = 0.02
PBOX = (BOX[0] - PAD, BOX[1] + PAD, BOX[2] - PAD, BOX[3] + PAD)
DP_TOL_M = 4.0
WARNING_DAYS = 60
PACK_NUMBER = 1

NY = "data.ny.gov"
NYC = "data.cityofnewyork.us"
GTFS_BASE = "https://rrgtfsfeeds.s3.amazonaws.com/"
DS_STATIONS, DS_ENTR, DS_BUSSTOPS, DS_BUSSHAPES, DS_ACE = "5f5g-n3cz", "i9wp-a4ja", "2ucp-7wg5", "bzwk-3hb4", "ki2b-sg5y"
DS_LANES = "ycrg-ses3"

SCHEMA = """
CREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT);
CREATE TABLE stations(complex_id TEXT PRIMARY KEY, name TEXT, lat REAL, lng REAL, routes TEXT, kind TEXT, ada INTEGER, source TEXT);
CREATE TABLE entrances(id TEXT PRIMARY KEY, complex_id TEXT, lat REAL, lng REAL, entry INTEGER, exit INTEGER, etype TEXT);
CREATE TABLE lines(route_id TEXT, shape_id TEXT, kind TEXT, name TEXT, coords TEXT, PRIMARY KEY(route_id, shape_id));
CREATE TABLE bus_stops(stop_id TEXT PRIMARY KEY, name TEXT, lat REAL, lng REAL, routes TEXT);
CREATE TABLE bus_lanes(segment_id TEXT, street TEXT, lat REAL, lng REAL, coords TEXT, hours TEXT, PRIMARY KEY(segment_id, lat, lng));
CREATE TABLE ace_routes(route TEXT PRIMARY KEY, status TEXT, start_date TEXT, source TEXT);
CREATE INDEX idx_stations_ll ON stations(lat, lng);
CREATE INDEX idx_entrances_ll ON entrances(lat, lng);
CREATE INDEX idx_bus_stops_ll ON bus_stops(lat, lng);
CREATE INDEX idx_bus_lanes_ll ON bus_lanes(lat, lng);
"""


# --------------------------------------------------------------------------------------------- geometry
def in_box(lat, lng, box=PBOX):
    return box[0] <= lat <= box[1] and box[2] <= lng <= box[3]


def _project(points):
    """Local equirectangular projection to metres (fine at city scale)."""
    lat0 = sum(p[0] for p in points) / len(points)
    kx = 111320.0 * math.cos(math.radians(lat0))
    ky = 110540.0
    return [(p[1] * kx, p[0] * ky) for p in points]


def _seg_dist(p, a, b):
    ax, ay = a
    bx, by = b
    dx, dy = bx - ax, by - ay
    if dx == 0 and dy == 0:
        return math.hypot(p[0] - ax, p[1] - ay)
    t = max(0.0, min(1.0, ((p[0] - ax) * dx + (p[1] - ay) * dy) / (dx * dx + dy * dy)))
    return math.hypot(p[0] - (ax + t * dx), p[1] - (ay + t * dy))


def douglas_peucker(points, tol_m=DP_TOL_M):
    """Simplify a [(lat,lng),...] polyline; end points always kept; iterative (no recursion limit)."""
    n = len(points)
    if n <= 2:
        return [tuple(p) for p in points]
    xy = _project(points)
    keep = [False] * n
    keep[0] = keep[-1] = True
    stack = [(0, n - 1)]
    while stack:
        i, j = stack.pop()
        best, idx = -1.0, -1
        for k in range(i + 1, j):
            d = _seg_dist(xy[k], xy[i], xy[j])
            if d > best:
                best, idx = d, k
        if best > tol_m and idx > 0:
            keep[idx] = True
            stack.append((i, idx))
            stack.append((idx, j))
    return [tuple(points[k]) for k in range(n) if keep[k]]


def _clip_segment(a, b, box):
    """Liang-Barsky. a,b = (lat,lng). Returns (p, q) clipped or None."""
    lat0, lng0 = a
    dlat, dlng = b[0] - a[0], b[1] - a[1]
    t0, t1 = 0.0, 1.0
    for p, q in ((-dlat, lat0 - box[0]), (dlat, box[1] - lat0), (-dlng, lng0 - box[2]), (dlng, box[3] - lng0)):
        if p == 0:
            if q < 0:
                return None
        else:
            r = q / p
            if p < 0:
                if r > t1:
                    return None
                t0 = max(t0, r)
            else:
                if r < t0:
                    return None
                t1 = min(t1, r)
    return ((lat0 + t0 * dlat, lng0 + t0 * dlng), (lat0 + t1 * dlat, lng0 + t1 * dlng))


def clip_polyline(points, box=PBOX):
    """Clip [(lat,lng),...] to box. Returns a list of runs (each a list of >=2 points)."""
    runs, cur = [], []
    for a, b in zip(points, points[1:]):
        seg = _clip_segment(a, b, box)
        if seg is None:
            if len(cur) >= 2:
                runs.append(cur)
            cur = []
            continue
        p, q = seg
        if cur and abs(cur[-1][0] - p[0]) < 1e-12 and abs(cur[-1][1] - p[1]) < 1e-12:
            cur.append(q)
        else:
            if len(cur) >= 2:
                runs.append(cur)
            cur = [p, q]
    if len(cur) >= 2:
        runs.append(cur)
    return runs


def join_parts(parts):
    """GeoJSON MultiLineString parts ([lng,lat] lists) -> list of [(lat,lng)] polylines. Some datasets (bus shapes)
    store a route as hundreds of 2-point parts that chain end-to-start; those are joined into one polyline."""
    runs = []
    for part in parts:
        pts = [(c[1], c[0]) for c in part if len(c) >= 2]
        if not pts:
            continue
        if runs and abs(runs[-1][-1][0] - pts[0][0]) < 1e-7 and abs(runs[-1][-1][1] - pts[0][1]) < 1e-7:
            runs[-1].extend(pts[1:])
        else:
            runs.append(list(pts))
    return runs


def finish_coords(points, tol_m=DP_TOL_M):
    """Simplify, round to 5 decimals, drop repeated points. Returns list of [lat,lng] or None if < 2 points."""
    s = douglas_peucker(points, tol_m)
    out = []
    for lat, lng in s:
        p = [round(lat, 5), round(lng, 5)]
        if not out or out[-1] != p:
            out.append(p)
    return out if len(out) >= 2 else None


def polyline_midpoint(points):
    """Point half way along the polyline length (lat,lng)."""
    if len(points) == 1:
        return points[0]
    xy = _project(points)
    seg = [math.hypot(b[0] - a[0], b[1] - a[1]) for a, b in zip(xy, xy[1:])]
    half = sum(seg) / 2.0
    acc = 0.0
    for i, d in enumerate(seg):
        if acc + d >= half and d > 0:
            t = (half - acc) / d
            a, b = points[i], points[i + 1]
            return (a[0] + t * (b[0] - a[0]), a[1] + t * (b[1] - a[1]))
        acc += d
    return points[len(points) // 2]


# --------------------------------------------------------------------------------------------- ACE rule
def parse_date(s):
    if not s:
        return None
    try:
        return dt.date.fromisoformat(str(s)[:10])
    except ValueError:
        return None


def ace_status(impl_date, today, warning_days=WARNING_DAYS):
    """(status, start_date_iso). impl_date: date|None. See module docstring for the rule."""
    if impl_date is None:
        return "unknown", ""
    if today >= impl_date + dt.timedelta(days=warning_days):
        return "fining", impl_date.isoformat()
    return "warning", impl_date.isoformat()  # in the 60-day window, or implementation still in the future


def derive_ace_rows(ace_rows, today, short_by_route_id):
    """ace_rows: SODA rows {route, program, implementation_date}. Returns [(route, status, start, source)]."""
    by_route = {}
    for r in ace_rows:
        pub = (r.get("route") or "").strip()
        if not pub:
            continue
        d = parse_date(r.get("implementation_date"))
        prog = (r.get("program") or "").strip().upper()
        rec = by_route.setdefault(pub, {"ACE": [], "ABLE": []})
        if prog in rec and d:
            rec[prog].append(d)
        elif prog in rec:
            rec[prog].append(None)
    out = {}
    for pub, rec in by_route.items():
        ace = sorted(d for d in rec["ACE"] if d)
        able = sorted(d for d in rec["ABLE"] if d)
        if ace:
            status, start = ace_status(ace[0], today)
            src = f"data.ny.gov {DS_ACE} program=ACE route={pub}"
        elif able:
            status, start = "unknown", able[0].isoformat()
            src = f"data.ny.gov {DS_ACE} program=ABLE only (bus-lane pilot, no ACE row) route={pub}"
        else:
            status, start = "unknown", ""
            src = f"data.ny.gov {DS_ACE} no usable date route={pub}"
        key = short_by_route_id.get(pub.upper(), pub)
        if key in out and out[key][1] == "fining":
            continue
        out[key] = (key, status, start, src)
    return sorted(out.values())


# --------------------------------------------------------------------------------------------- downloads
_CTX = {"cache": None}


def _opener():
    return urllib.request.build_opener()


def http_get(url, retries=4, timeout=180):
    last = None
    for i in range(retries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "curbwatch-transit-etl/1"})
            with _opener().open(req, timeout=timeout) as r:
                return r.read()
        except Exception as e:  # noqa: BLE001 - retried, then re-raised loudly
            last = e
            time.sleep(1.5 * (i + 1))
    raise RuntimeError(f"download failed after {retries} tries: {url}: {last}")


def cached(name, producer):
    cache = _CTX["cache"]
    if cache is None:
        return producer()
    p = Path(cache) / name
    if p.exists() and p.stat().st_size > 0:
        return p.read_bytes()
    data = producer()
    p.write_bytes(data)
    return data


def soda_all(domain, dataset, where=None, page=50000):
    """Every row of a SODA dataset (paged on :id so pages are stable). Fails loudly if a page errors."""
    key = hashlib.sha1(f"{domain}/{dataset}/{where}".encode()).hexdigest()[:10]

    def produce():
        rows, off = [], 0
        while True:
            q = {"$limit": str(page), "$offset": str(off), "$order": ":id"}
            if where:
                q["$where"] = where
            url = f"https://{domain}/resource/{dataset}.json?" + urllib.parse.urlencode(q)
            chunk = json.loads(http_get(url))
            if not isinstance(chunk, list):
                raise RuntimeError(f"unexpected SODA reply for {dataset}: {str(chunk)[:200]}")
            rows.extend(chunk)
            if len(chunk) < page:
                break
            off += page
        return json.dumps(rows).encode()

    return json.loads(cached(f"{dataset}-{key}.json", produce))


def gtfs_zip(name):
    return zipfile.ZipFile(io.BytesIO(cached(name, lambda: http_get(GTFS_BASE + name, timeout=600))))


def _csv_rows(zf, member):
    with zf.open(member) as fh:
        yield from csv.DictReader(io.TextIOWrapper(fh, encoding="utf-8-sig", newline=""))


def load_gtfs(zf, with_stop_routes=False, stop_ids=None):
    """Normalised GTFS tables used here. Returns dict(routes, route_shapes, shapes, stops, stop_routes)."""
    routes = {r["route_id"]: r for r in _csv_rows(zf, "routes.txt")}
    trip_route, route_shapes = {}, set()
    for t in _csv_rows(zf, "trips.txt"):
        trip_route[t["trip_id"]] = t["route_id"]
        if t.get("shape_id"):
            route_shapes.add((t["route_id"], t["shape_id"]))
    shapes = {}
    for s in _csv_rows(zf, "shapes.txt"):
        shapes.setdefault(s["shape_id"], []).append((int(float(s["shape_pt_sequence"])), float(s["shape_pt_lat"]), float(s["shape_pt_lon"])))
    shapes = {k: [(la, lo) for _, la, lo in sorted(v)] for k, v in shapes.items()}
    stops = list(_csv_rows(zf, "stops.txt"))
    stop_routes = {}
    if with_stop_routes:
        want = set(stop_ids) if stop_ids is not None else {s["stop_id"] for s in stops}
        for st in _csv_rows(zf, "stop_times.txt"):
            sid = st["stop_id"]
            if sid in want:
                stop_routes.setdefault(sid, set()).add(trip_route.get(st["trip_id"], ""))
    return {"routes": routes, "route_shapes": route_shapes, "shapes": shapes, "stops": stops, "stop_routes": stop_routes}


# --------------------------------------------------------------------------------------------- transforms
def _f(v):
    try:
        x = float(v)
    except (TypeError, ValueError):
        return None
    return x if math.isfinite(x) else None


def build_stations(station_rows, mnr):
    """Subway / SIR rows from 5f5g-n3cz, merged per complex_id, plus Metro-North stops."""
    merged = {}
    for r in station_rows:
        lat, lng = _f(r.get("latitude")), _f(r.get("longitude"))
        cid = str(r.get("complex_id", "")).strip()
        if lat is None or lng is None or not cid or not in_box(lat, lng):
            continue
        routes = (r.get("daytime_routes") or "").split()
        ada = int(_f(r.get("ada")) or 0)
        ada = ada if ada in (0, 1, 2) else 0
        m = merged.get(cid)
        if m is None:
            merged[cid] = {"name": (r.get("stop_name") or "").strip(), "lats": [lat], "lngs": [lng], "routes": list(routes),
                           "sir": routes == ["SIR"] or (r.get("borough") or "").upper() == "SI", "ada": ada}
        else:  # defensive merge of constituents
            m["lats"].append(lat)
            m["lngs"].append(lng)
            for x in routes:
                if x not in m["routes"]:
                    m["routes"].append(x)
            m["ada"] = 1 if (m["ada"] == 1 and ada == 1) else (2 if (m["ada"] or ada) else 0)
    out = []
    for cid, m in merged.items():
        kind = "sir" if m["sir"] else "subway"
        src = f"data.ny.gov {DS_STATIONS}" + (" (Staten Island Railway)" if kind == "sir" else "")
        out.append((cid, m["name"], sum(m["lats"]) / len(m["lats"]), sum(m["lngs"]) / len(m["lngs"]),
                    " ".join(m["routes"]), kind, m["ada"], src))
    if mnr:
        route_name = {rid: (r.get("route_long_name") or r.get("route_short_name") or rid) for rid, r in mnr["routes"].items()}
        seen_name = set()
        for s in sorted(mnr["stops"], key=lambda s: s["stop_id"]):
            if (s.get("location_type") or "0") not in ("", "0"):
                continue
            lat, lng = _f(s.get("stop_lat")), _f(s.get("stop_lon"))
            if lat is None or lng is None or not in_box(lat, lng):
                continue
            nm = s["stop_name"].strip()
            if "yard" in nm.lower():  # e.g. Highbridge Yard: a storage yard, not a passenger station
                continue
            if (nm, round(lat, 4), round(lng, 4)) in seen_name:
                continue
            seen_name.add((nm, round(lat, 4), round(lng, 4)))
            rts = sorted({route_name.get(r, r) for r in mnr["stop_routes"].get(s["stop_id"], set()) if r})
            out.append((f"mnr-{s['stop_id']}", nm, lat, lng, " ".join(x.replace(" ", "") for x in rts), "metro-north", 0,
                        "mta gtfsmnr.zip stops.txt; ADA unknown, stored as 0"))
    return sorted(out)


def build_entrances(rows, station_ids):
    seen, out = set(), []
    for r in rows:
        lat, lng = _f(r.get("entrance_latitude")), _f(r.get("entrance_longitude"))
        cid = str(r.get("complex_id", "")).strip()
        if lat is None or lng is None or not in_box(lat, lng) or cid not in station_ids:
            continue  # entrances of a complex whose centroid fell outside the padded box are dropped (no orphans)
        et = (r.get("entrance_type") or "").strip()
        entry = 1 if (r.get("entry_allowed") or "").upper() == "YES" else 0
        ex = 1 if (r.get("exit_allowed") or "").upper() == "YES" else 0
        key = (cid, round(lat, 6), round(lng, 6), et, entry, ex)
        if key in seen:
            continue
        seen.add(key)
        out.append((cid, str(r.get("gtfs_stop_id", "")), lat, lng, entry, ex, et))
    out.sort(key=lambda x: (x[0], x[1], x[2], x[3], x[6]))
    result, n = [], {}
    for cid, gid, lat, lng, entry, ex, et in out:
        n[cid] = n.get(cid, 0) + 1
        result.append((f"{cid}-{n[cid]:03d}", cid, lat, lng, entry, ex, et))
    return result


def build_bus(stop_rows, shape_rows):
    """Returns (stops, lines, short_by_route_id, route_ids_seen)."""
    kinds = {"LOCAL": "bus-local", "LIMITED": "bus-local", "SBS": "bus-sbs", "EXPRESS": "bus-express"}
    short_by_id, keep_short = {}, set()
    lines, seen_geom, seen_pk = [], set(), set()
    for r in sorted(shape_rows, key=lambda r: (r.get("route_short_name", ""), r.get("shape_id", ""))):
        if str(r.get("in_effect", "true")).lower() != "true":
            continue
        kind = kinds.get((r.get("route_type") or "").strip().upper())
        if kind is None:
            continue
        short = (r.get("route_short_name") or r.get("route_id") or "").strip()
        short_by_id[(r.get("route_id") or "").strip().upper()] = short
        geom = r.get("geometry") or {}
        parts = geom.get("coordinates") or []
        if geom.get("type") == "LineString":
            parts = [parts]
        runs_all = []
        for pts in join_parts(parts):
            runs_all.extend(clip_polyline(pts))
        n = 0
        for run in runs_all:
            co = finish_coords(run)
            if co is None:
                continue
            n += 1
            sid = r["shape_id"] if n == 1 else f"{r['shape_id']}~{n}"
            g = (short, json.dumps(co))
            if g in seen_geom or (short, sid) in seen_pk:
                continue
            seen_geom.add(g)
            seen_pk.add((short, sid))
            keep_short.add(short)
            lines.append((short, sid, kind, (r.get("route_long_name") or "").strip(), json.dumps(co, separators=(",", ":"))))
    stops = {}
    for r in stop_rows:
        if str(r.get("in_effect", "true")).lower() != "true":
            continue
        lat, lng = _f(r.get("latitude")), _f(r.get("longitude"))
        if lat is None or lng is None or not in_box(lat, lng):
            continue
        sid = str(r.get("stop_id", "")).strip()
        short = (r.get("route_short_name") or r.get("route_id") or "").strip()
        if not sid or not short:
            continue
        s = stops.setdefault(sid, {"name": (r.get("stop_name") or "").strip(), "lat": lat, "lng": lng, "routes": set()})
        s["routes"].add(short)
    stop_out = []
    for sid, s in sorted(stops.items()):
        rts = sorted(x for x in s["routes"] if x in keep_short)  # drops school-only routes
        if rts:
            stop_out.append((sid, s["name"], s["lat"], s["lng"], " ".join(rts)))
    return stop_out, sorted(lines), short_by_id, keep_short


def build_gtfs_lines(g, kind, only_routes=None):
    lines, seen_geom, seen_pk = [], set(), set()
    for rid, shid in sorted(g["route_shapes"]):
        if only_routes is not None and rid not in only_routes:
            continue
        pts = g["shapes"].get(shid)
        if not pts:
            continue
        r = g["routes"].get(rid, {})
        name = (r.get("route_long_name") or "").strip()
        short = (r.get("route_short_name") or "").strip() or name or rid
        name = name or short
        n = 0
        for run in clip_polyline(pts):
            co = finish_coords(run)
            if co is None:
                continue
            n += 1
            sid = shid if n == 1 else f"{shid}~{n}"
            gk = (short, json.dumps(co))
            if gk in seen_geom or (short, sid) in seen_pk:
                continue
            seen_geom.add(gk)
            seen_pk.add((short, sid))
            lines.append((short, sid, kind, name, json.dumps(co, separators=(",", ":"))))
    return lines


def build_lanes(rows):
    out, seen = [], set()
    dropped_dups = 0
    for r in rows:
        geom = r.get("the_geom") or {}
        parts = geom.get("coordinates") or []
        if geom.get("type") == "LineString":
            parts = [parts]
        pts = [p for run in join_parts(parts) for p in run]
        if len(pts) < 2:
            continue
        mid = polyline_midpoint(pts)
        if not in_box(mid[0], mid[1], BOX):
            continue
        co = finish_coords(pts)
        if co is None:
            continue
        seg = str(r.get("segmentid", "")).strip()
        lat, lng = round(mid[0], 5), round(mid[1], 5)
        if (seg, lat, lng) in seen:
            dropped_dups += 1
            continue
        seen.add((seg, lat, lng))
        hrs = (r.get("hours") or "").strip()
        days = (r.get("days") or "").strip()
        hours = f"{hrs}, {days}" if hrs and days else (hrs or days)
        out.append((seg, (r.get("street") or "").strip(), lat, lng, json.dumps(co, separators=(",", ":")), hours))
    return sorted(out), dropped_dups


# --------------------------------------------------------------------------------------------- fixture
def fixture_inputs():
    """Tiny synthetic raw inputs in the exact shape the live fetchers return. Deliberately includes edge cases:
    a station out of the padded box, a duplicate complex row, a polyline leaving and re-entering the box, duplicate
    bus stop rows, school route, ABLE-only route, a lane outside the box."""
    stations = [
        {"complex_id": "10", "stop_name": "Fx Ave", "borough": "Bx", "daytime_routes": "4 5", "ada": "1", "latitude": "40.85", "longitude": "-73.89"},
        {"complex_id": "10", "stop_name": "Fx Ave", "borough": "Bx", "daytime_routes": "6", "ada": "0", "latitude": "40.8502", "longitude": "-73.8902"},
        {"complex_id": "11", "stop_name": "Padded St", "borough": "M", "daytime_routes": "2", "ada": "2", "latitude": "40.765", "longitude": "-73.95"},
        {"complex_id": "12", "stop_name": "Far Away", "borough": "Bk", "daytime_routes": "A", "ada": "0", "latitude": "40.60", "longitude": "-73.95"},
        {"complex_id": "501", "stop_name": "Pretend SIR", "borough": "SI", "daytime_routes": "SIR", "ada": "1", "latitude": "40.90", "longitude": "-73.80"},
    ]
    entrances = [
        {"complex_id": "10", "gtfs_stop_id": "A1", "entrance_type": "Stair", "entry_allowed": "YES", "exit_allowed": "YES", "entrance_latitude": "40.8499", "entrance_longitude": "-73.8899"},
        {"complex_id": "10", "gtfs_stop_id": "A1", "entrance_type": "Stair", "entry_allowed": "YES", "exit_allowed": "YES", "entrance_latitude": "40.8499", "entrance_longitude": "-73.8899"},
        {"complex_id": "10", "gtfs_stop_id": "A1", "entrance_type": "Elevator", "entry_allowed": "YES", "exit_allowed": "NO", "entrance_latitude": "40.8503", "entrance_longitude": "-73.8903"},
        {"complex_id": "12", "gtfs_stop_id": "Z1", "entrance_type": "Stair", "entry_allowed": "YES", "exit_allowed": "YES", "entrance_latitude": "40.60", "entrance_longitude": "-73.95"},
        {"complex_id": "99", "gtfs_stop_id": "Q1", "entrance_type": "Stair", "entry_allowed": "YES", "exit_allowed": "YES", "entrance_latitude": "40.80", "entrance_longitude": "-73.90"},
    ]
    zig = [[-73.99 + i * 0.01, 40.85 + (0.14 if i % 6 == 3 else 0.0)] for i in range(0, 30)]  # [lng,lat]
    shapes = [
        {"in_effect": "true", "route_id": "BX99", "route_short_name": "Bx99", "route_long_name": "Fixture Local", "route_type": "Local", "shape_id": "BX990001",
         "geometry": {"type": "MultiLineString", "coordinates": [[[-73.93, 40.80], [-73.90, 40.80], [-73.90, 40.84], [-73.85, 40.84], [-73.80, 40.90]]]}},
        {"in_effect": "true", "route_id": "BX99", "route_short_name": "Bx99", "route_long_name": "Fixture Local", "route_type": "Local", "shape_id": "BX990001",
         "geometry": {"type": "MultiLineString", "coordinates": [[[-73.93, 40.80], [-73.90, 40.80]]]}},
        {"in_effect": "true", "route_id": "BX98+", "route_short_name": "Bx98-SBS", "route_long_name": "Fixture SBS", "route_type": "SBS", "shape_id": "SBS980001",
         "geometry": {"type": "MultiLineString", "coordinates": [zig]}},
        {"in_effect": "true", "route_id": "BXM1", "route_short_name": "BxM1", "route_long_name": "Fixture Express", "route_type": "Express", "shape_id": "BXM10001",
         "geometry": {"type": "MultiLineString", "coordinates": [[[-73.99, 40.70], [-73.93, 40.80], [-73.88, 40.87]]]}},
        {"in_effect": "true", "route_id": "BX97", "route_short_name": "Bx97", "route_long_name": "School Only", "route_type": "School", "shape_id": "BX970001",
         "geometry": {"type": "MultiLineString", "coordinates": [[[-73.93, 40.80], [-73.90, 40.80]]]}},
        {"in_effect": "false", "route_id": "BX96", "route_short_name": "Bx96", "route_long_name": "Old bundle", "route_type": "Local", "shape_id": "BX960001",
         "geometry": {"type": "MultiLineString", "coordinates": [[[-73.93, 40.80], [-73.90, 40.80]]]}},
    ]
    bstops = []
    for sid, nm, la, lo, rid, short in [("S1", "FX AV/1 ST", 40.80, -73.90, "BX99", "Bx99"), ("S1", "FX AV/1 ST", 40.80, -73.90, "BX98+", "Bx98-SBS"),
                                        ("S1", "FX AV/1 ST", 40.80, -73.90, "BX98+", "Bx98-SBS"), ("S2", "SCHOOL", 40.81, -73.91, "BX97", "Bx97"),
                                        ("S3", "FAR", 40.60, -73.90, "BX99", "Bx99"), ("S4", "PAD", 40.765, -73.95, "BXM1", "BxM1")]:
        bstops.append({"in_effect": "true", "stop_id": sid, "stop_name": nm, "latitude": str(la), "longitude": str(lo), "route_id": rid, "route_short_name": short})
    lanes = [
        {"segmentid": "L1", "street": "FX AVE", "hours": "7AM-7PM", "days": "Mon-Fri", "the_geom": {"type": "MultiLineString", "coordinates": [[[-73.90, 40.80], [-73.90, 40.81]]]}},
        {"segmentid": "L1", "street": "FX AVE", "hours": "24 Hours", "days": "7 Days/Week", "the_geom": {"type": "MultiLineString", "coordinates": [[[-73.90, 40.80], [-73.90, 40.81]]]}},
        {"segmentid": "L2", "street": "NO HOURS", "the_geom": {"type": "MultiLineString", "coordinates": [[[-73.88, 40.82], [-73.88, 40.83], [-73.89, 40.84]]]}},
        {"segmentid": "L3", "street": "MANHATTAN", "hours": "24 Hours", "the_geom": {"type": "MultiLineString", "coordinates": [[[-73.96, 40.70], [-73.96, 40.71]]]}},
    ]
    ace = [
        {"route": "BX99", "program": "ACE", "implementation_date": "2024-06-20T00:00:00.000"},
        {"route": "BX98+", "program": "ACE", "implementation_date": "2026-10-20T00:00:00.000"},
        {"route": "BX98+", "program": "ABLE", "implementation_date": "2022-11-18T00:00:00.000"},
        {"route": "BXM1", "program": "ACE", "implementation_date": "2027-01-05T00:00:00.000"},
        {"route": "BX55", "program": "ABLE", "implementation_date": "2023-05-01T00:00:00.000"},
        {"route": "BX56", "program": "ACE", "implementation_date": ""},
        {"route": "M15+", "program": "ACE", "implementation_date": "2019-10-07T00:00:00.000"},
    ]
    subway = {
        "routes": {"4": {"route_id": "4", "route_short_name": "4", "route_long_name": "Lexington Av Express"},
                   "SI": {"route_id": "SI", "route_short_name": "SI", "route_long_name": "Staten Island Railway"}},
        "route_shapes": {("4", "4..N01"), ("4", "4..S01"), ("SI", "SI..N")},
        "shapes": {"4..N01": [(40.70, -73.99), (40.80, -73.93), (40.85, -73.89), (40.90, -73.87)],
                   "4..S01": [(40.70, -73.99), (40.80, -73.93), (40.85, -73.89), (40.90, -73.87)],
                   "SI..N": [(40.60, -74.10), (40.55, -74.15)]},
        "stops": [], "stop_routes": {},
    }
    mnr = {
        "routes": {"2": {"route_id": "2", "route_long_name": "Harlem"}, "3": {"route_id": "3", "route_long_name": "New Haven"}},
        "route_shapes": {("2", "7")},
        "shapes": {"7": [(40.80, -73.94), (40.86, -73.90), (40.95, -73.85)]},
        "stops": [
            {"stop_id": "4", "stop_name": "Harlem-125 St", "stop_lat": "40.805157", "stop_lon": "-73.939149", "location_type": "0"},
            {"stop_id": "5", "stop_name": "Fordham", "stop_lat": "40.862", "stop_lon": "-73.89", "location_type": "0"},
            {"stop_id": "184", "stop_name": "Highbridge Yard", "stop_lat": "40.8359", "stop_lon": "-73.9315", "location_type": "0"},
            {"stop_id": "1", "stop_name": "Grand Central", "stop_lat": "40.752998", "stop_lon": "-73.977056", "location_type": "0"},
        ],
        "stop_routes": {"4": {"2", "3"}, "5": {"2"}, "1": {"2", "3"}, "184": {"2"}},
    }
    return {"stations": stations, "entrances": entrances, "bus_stops": bstops, "bus_shapes": shapes, "lanes": lanes, "ace": ace, "subway": subway, "mnr": mnr}


def live_inputs(log):
    log("fetching stations 5f5g-n3cz")
    stations = soda_all(NY, DS_STATIONS)
    log("fetching entrances i9wp-a4ja")
    entrances = soda_all(NY, DS_ENTR)
    log("fetching bus stops 2ucp-7wg5 (in_effect only)")
    bus_stops = soda_all(NY, DS_BUSSTOPS, where="in_effect='true'")
    log("fetching bus shapes bzwk-3hb4 (in_effect only)")
    bus_shapes = soda_all(NY, DS_BUSSHAPES, where="in_effect='true'")
    log("fetching bus lanes ycrg-ses3")
    lanes = soda_all(NYC, DS_LANES)
    log("fetching ACE ki2b-sg5y")
    ace = soda_all(NY, DS_ACE)
    log("fetching gtfs_subway.zip")
    subway = load_gtfs(gtfs_zip("gtfs_subway.zip"))
    log("fetching gtfsmnr.zip")
    mz = gtfs_zip("gtfsmnr.zip")
    stops = list(_csv_rows(mz, "stops.txt"))
    inbox = [s["stop_id"] for s in stops if _f(s.get("stop_lat")) is not None and in_box(_f(s["stop_lat"]), _f(s["stop_lon"]))]
    mnr = load_gtfs(mz, with_stop_routes=True, stop_ids=inbox)
    return {"stations": stations, "entrances": entrances, "bus_stops": bus_stops, "bus_shapes": bus_shapes, "lanes": lanes,
            "ace": ace, "subway": subway, "mnr": mnr}


# --------------------------------------------------------------------------------------------- build
def build(out_path, inputs, today, live, log=lambda m: None):
    stations = build_stations(inputs["stations"], inputs["mnr"])
    station_ids = {s[0] for s in stations}
    entrances = build_entrances(inputs["entrances"], station_ids)
    bstops, blines, short_by_id, _ = build_bus(inputs["bus_stops"], inputs["bus_shapes"])
    sub_lines = build_gtfs_lines(inputs["subway"], "subway")
    mnr_lines = build_gtfs_lines(inputs["mnr"], "metro-north")
    # Metro-North lines: keep only the lines that really run through the box (clip already guarantees geometry)
    lines = sorted(sub_lines + mnr_lines + blines)
    lanes, lane_dups = build_lanes(inputs["lanes"])
    ace_all = derive_ace_rows(inputs["ace"], today, short_by_id)
    bus_names = {l[0] for l in blines}
    ace = [a for a in ace_all if a[0] in bus_names or a[0].upper().startswith("BX")]

    entr_orphans = sum(1 for e in entrances if e[1] not in station_ids)
    built = dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
    counts = {"stations": len(stations), "entrances": len(entrances), "lines": len(lines), "bus_stops": len(bstops),
              "bus_lanes": len(lanes), "ace_routes": len(ace)}
    sources = [
        {"id": DS_STATIONS, "url": f"https://{NY}/resource/{DS_STATIONS}.json", "rows_in": len(inputs["stations"]), "rows_used": sum(1 for s in stations if s[5] != "metro-north")},
        {"id": DS_ENTR, "url": f"https://{NY}/resource/{DS_ENTR}.json", "rows_in": len(inputs["entrances"]), "rows_used": len(entrances)},
        {"id": DS_BUSSTOPS, "url": f"https://{NY}/resource/{DS_BUSSTOPS}.json?$where=in_effect='true'", "rows_in": len(inputs["bus_stops"]), "rows_used": len(bstops)},
        {"id": DS_BUSSHAPES, "url": f"https://{NY}/resource/{DS_BUSSHAPES}.json?$where=in_effect='true'", "rows_in": len(inputs["bus_shapes"]), "rows_used": len(blines)},
        {"id": DS_LANES, "url": f"https://{NYC}/resource/{DS_LANES}.json", "rows_in": len(inputs["lanes"]), "rows_used": len(lanes), "duplicate_pk_dropped": lane_dups},
        {"id": DS_ACE, "url": f"https://{NY}/resource/{DS_ACE}.json", "rows_in": len(inputs["ace"]), "rows_used": len(ace)},
        {"id": "gtfs_subway.zip", "url": GTFS_BASE + "gtfs_subway.zip", "rows_in": len(inputs["subway"]["route_shapes"]), "rows_used": len(sub_lines)},
        {"id": "gtfsmnr.zip", "url": GTFS_BASE + "gtfsmnr.zip", "rows_in": len(inputs["mnr"]["stops"]), "rows_used": sum(1 for s in stations if s[5] == "metro-north"), "line_rows_used": len(mnr_lines)},
    ]
    note = ("Bronx transit pack. Box lat 40.78..40.92 lng -73.94..-73.74, stations/stops/entrances padded 0.02 deg, lines clipped to padded box, "
            "bus lanes by midpoint in unpadded box. Lines Douglas-Peucker 4 m, 5 decimals. Metro-North ADA unknown (0). "
            "ACE status derived: fining when today >= implementation_date + 60 d, warning otherwise, unknown if only ABLE or no date; start_date is the published implementation date. "
            "Data from MTA / NYC DOT open data; not real time; not an official MTA product." + (" FIXTURE BUILD (synthetic, not real data)." if not live else ""))
    out_path = Path(out_path)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    tmp = out_path.with_name(out_path.name + ".tmp")
    if tmp.exists():
        tmp.unlink()
    con = sqlite3.connect(str(tmp))
    try:
        con.executescript(SCHEMA)
        con.executemany("INSERT INTO stations VALUES (?,?,?,?,?,?,?,?)", stations)
        con.executemany("INSERT INTO entrances VALUES (?,?,?,?,?,?,?)", entrances)
        con.executemany("INSERT INTO lines VALUES (?,?,?,?,?)", lines)
        con.executemany("INSERT INTO bus_stops VALUES (?,?,?,?,?)", bstops)
        con.executemany("INSERT INTO bus_lanes VALUES (?,?,?,?,?,?)", lanes)
        con.executemany("INSERT INTO ace_routes VALUES (?,?,?,?)", ace)
        meta = [("rev", f"{PACK_NUMBER}-{'live' if live else 'fixture'}-bronx-transit-{built.date().isoformat()}"),
                ("built_utc", built.isoformat().replace("+00:00", "Z")),
                ("sources", json.dumps({"datasets": sources, "counts": counts, "today_for_ace": today.isoformat()}, separators=(",", ":"))),
                ("note", note)]
        con.executemany("INSERT INTO meta VALUES (?,?)", meta)
        con.commit()
        con.execute("VACUUM")
    finally:
        con.close()
    os.replace(tmp, out_path)
    log(f"entrance rows whose complex_id has no station (e.g. outside box): {entr_orphans}")
    return counts


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--out", default=str(DEFAULT_OUT))
    ap.add_argument("--fixture", action="store_true", help="offline tiny synthetic build (tests)")
    ap.add_argument("--cache", default=None, help="directory to keep downloaded zips/json")
    ap.add_argument("--today", default=None, help="override today's date for the ACE rule (YYYY-MM-DD)")
    a = ap.parse_args(argv)
    today = dt.date.fromisoformat(a.today) if a.today else dt.datetime.now(dt.timezone.utc).date()
    log = lambda m: print(m, file=sys.stderr)  # noqa: E731
    if a.fixture:
        inputs, live = fixture_inputs(), False
    else:
        if a.cache:
            Path(a.cache).mkdir(parents=True, exist_ok=True)
            _CTX["cache"] = a.cache
        else:
            _CTX["cache"] = tempfile.mkdtemp(prefix="transit_cache_")
        inputs, live = live_inputs(log), True
    counts = build(a.out, inputs, today, live, log)
    size = Path(a.out).stat().st_size
    print(json.dumps({"out": str(a.out), "bytes": size, "counts": counts}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
