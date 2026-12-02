#!/usr/bin/env python3
"""Bronx CurbWatch: secure (download, hash, catalogue) every open dataset the app needs.

Usage:
  python3 tools/data/secure_data.py --out /path/lake            # fetch all (resumes after interruption)
  python3 tools/data/secure_data.py --out /path/lake --count-only
  python3 tools/data/secure_data.py --out /path/lake --only sidewalk,curbs
  python3 tools/data/secure_data.py --out /path/lake --verify    # re-hash files against the manifest
  python3 tools/data/secure_data.py --check                      # freshness report for CI; exit 2 if anything changed upstream,
                                                                 #   1 if upstream could not be read, 0 if all current
  python3 tools/data/secure_data.py --out /path/lake --refresh   # re-pull only the changed sources (use --force for all)
  asp_calendar: NYC DOT alternate-side-parking holiday .ics (nyc.gov, host allow-listed), 2025..next year, parsed to JSON.

Data policy (see DATASETS):
  kind "event"   live/event feeds: only rows with date_col >= SINCE (2025-01-01). Filter recorded in the manifest.
  kind "base"    base geometry: latest release kept; manifest records source_updated_utc, age_days and age_label.
  kind "static"  reference inventories (latest), same age fields as base.
  kind "status"  attribute-only status layer joined to a geometry source.
  kind "agg"     server-side aggregates only (no row-level data is ever downloaded).
  SUPERSEDED     keys replaced by a newer dataset; their file and manifest entry are pruned.

Paging is deterministic: every row query is ordered by :id and pages until a short page; ids are de-duplicated
and the final row count is reconciled against count(*) (sampled until two reads agree, because Socrata spatial
counts can flap between replicas). Writes are atomic (tmp + fsync + rename); pages are checkpointed under
<out>/.parts/<key>/ so an interrupted run resumes where it stopped. Needs only the Python stdlib.
Set SSL_CERT_FILE if your network uses a proxy CA. The data is NOT committed to git; the manifest is.
"""
import argparse, datetime as dt, hashlib, json, os, random, re, shutil, sys, time
import urllib.error, urllib.parse, urllib.request

HOST = "https://data.cityofnewyork.us"
HERE = os.path.dirname(os.path.abspath(__file__))
REPO_MANIFEST = os.path.join(HERE, "MANIFEST.json")
N, W, S, E = 40.9176, -73.9339, 40.7856, -73.7655   # Bronx bounding box
SINCE = "2025-01-01"          # live/event feeds start here
SINCE_TS = SINCE + "T00:00:00"
TIMEOUT = 90                  # seconds per HTTP request
TRIES = 7                     # attempts per request (exponential backoff, capped)
BACKOFF_BASE, BACKOFF_CAP = 2.0, 60.0
NYC_LIC = "NYC Open Data terms, not re-verified"

def box(col): return f"within_box({col},{N},{W},{S},{E})"
# within_box counts flap between replicas on some sets (bike routes: 6337/6341); intersects is stable.
BOX_POLY = f"POLYGON(({W} {S},{E} {S},{E} {N},{W} {N},{W} {S}))"
def isect(col): return f"intersects({col},'{BOX_POLY}')"

# Never request these from any dataset (parking violations are aggregate-only; no personal/vehicle fields).
FORBIDDEN_COLS = {"plate_id", "registration_state", "plate_type", "summons_number", "vehicle_body_type", "vehicle_make",
                  "vehicle_color", "vehicle_year", "vehicle_expiration_date", "unregistered_vehicle"}
# Column-name pattern dropped from rows of datasets flagged pii=True (applicant / owner / permittee personal fields).
PII_RE = re.compile(r"(applicant|filing_representative|owner_|permittee|license|first_name|last_name|middle_initial|phone|email)", re.I)

# Hard ban (project data rules): never request these Socrata datasets, from any code path. Enforced in D() and q().
BANNED_IDS = frozenset({"nc67-uf89", "qmh3-uvgq"})
def assert_not_banned(id_):
    if id_ in BANNED_IDS: raise RuntimeError(f"dataset {id_} is banned by project data rules and must never be ingested")

def D(key, id_, where, role, lic=NYC_LIC, kind="static", date_cols=None, select=None, page=10000, count_optional=False, pii=False, order=":id", note=None, window_col=None):
    assert_not_banned(id_)
    return dict(key=key, id=id_, where=where, role=role, lic=lic, kind=kind, date_cols=date_cols or [], select=select, page=page,
                count_optional=count_optional, pii=pii, order=order, note=note, window_col=window_col)

CALL311 = ["unique_key", "created_date", "closed_date", "agency", "complaint_type", "descriptor", "location_type", "incident_zip",
           "street_name", "cross_street_1", "cross_street_2", "intersection_street_1", "intersection_street_2", "address_type",
           "status", "community_board", "borough", "latitude", "longitude"]   # no incident_address, no free-text resolution

DATASETS = [
 # ---- base geometry: latest release kept, age recorded
 D("footprints", "5zhs-2jue", box("the_geom"), "building footprints + height_roof", "NYC Open Data TOU", "base", page=20000),
 D("sidewalk",   "52n9-sdep", box("the_geom"), "planimetric sidewalk polygons",     "NYC Open Data TOU (OTI)", "base", page=20000),
 D("curbs",      "5xvt-8cbk", box("the_geom"), "planimetric curb lines",            "NYC Open Data TOU (OTI)", "base", page=20000),
 D("roadbed",    "i36f-5ih7", box("the_geom"), "planimetric roadbed polygons",      "NYC Open Data TOU (OTI)", "base", page=20000),
 D("plazas",     "ue2e-9jm2", box("the_geom"), "public plazas",                     "NYC Open Data TOU (OTI)", "base", page=20000),
 D("bes",        "bsin-59hv", box("the_geom"), "building elevation and subgrade (stoops)", "NYC Open Data TOU", "base", page=20000),
 D("ramps",      "ufzp-rrqu", "borough='2'",   "pedestrian ramp geometry: width, slope, condition (2021; geometry source for crosswalk derivation)", "NYC Open Data TOU (DOT)", "base", page=20000),
 D("median",     "ees7-4ufv", box("the_geom"), "planimetric medians",               NYC_LIC, "base"),
 D("pavement_edge", "vs44-rznx", box("the_geom"), "planimetric pavement edge",      NYC_LIC, "base"),
 # ---- reference inventories
 D("pluto",      "64uk-42ks", "borough='BX'",  "lot use, floors, year built, retail area", "NYC Open Data TOU (DCP)", page=20000),
 D("trees_now",  "hn5i-inap", box("location"), "forestry tree points (current; supersedes 2015 street tree census uvpi-gqnh)", "NYC Open Data TOU (Parks)", page=20000,
   note="supersedes trees2015 (uvpi-gqnh)"),
 D("hydrants",   "5bgh-vtsn", "boro='2'",      "fire hydrants",                     "NYC Open Data TOU", page=20000),
 D("benches",    "esmy-s8q5", "borocode='2'",  "street seating",                    "NYC Open Data TOU", page=20000),
 D("linknyc",    "s4kf-3yrf", box("location"), "LinkNYC kiosks",                    "NYC Open Data TOU", page=20000),
 D("speedhumps", "jknp-skuy", box("the_geom"), "speed humps",                       "NYC Open Data TOU (DOT)", page=20000),
 D("bikeroutes", "mzxg-pwib", isect("the_geom"), "bike lanes and routes",           "NYC Open Data TOU (DOT)", page=20000,
   note="intersects() not within_box(): within_box count(*) flaps 6337/6341 and omits 9 empty-geometry rows that paging returns"),
 D("centerline", "inkn-q76z", "boroughcode='2'", "street centerline: width, speed, direction", "NYC Open Data TOU (DoITT/DCP)", page=20000),
 D("signs",      "nfid-uabd", "borough='Bronx'", "parking regulation signs",        "NYC Open Data TOU (DOT)", page=20000),
 D("parknyc_faces", "e7yp-wx55", "upper(borough)='BRONX'", "ParkNYC metered block faces", page=5000),
 D("meters",     "693u-uax6", "borough='Bronx'", "parking meter locations and status", page=10000),
 D("bus_stops",  "gkb8-hn5i", "boro='B'",      "bus stop assets (shelter/bench flags)", page=10000),
 D("bus_shelters", "t4f2-8md7", "boro_code='2'", "bus stop shelters", page=10000),
 D("planting_spaces", "82zj-84is", f"boroughcode='Bronx' OR (boroughcode IS NULL AND {box('location')})", "forestry planting spaces (tree pits)",
   page=2500, count_optional=True,
   note="small pages + retries (count query timed out earlier); ~423k rows citywide have null boroughcode so the Bronx box catches them"),
 D("floodnet",   "kb2e-tjy3", "borough='Bronx'", "FloodNet sensor deployment metadata", page=5000),
 D("address_points", "uf93-f8nk", "boroughcode='2'", "address points", page=20000),
 D("ramps_status", "e7gc-ub6z", "borough='BRONX'", "pedestrian ramp program progress (status layer; join to ramps geometry)", "NYC Open Data TOU (DOT)", "status", page=20000,
   note="borough='BRONX' = 25,280 rows; the 28,428 seen elsewhere is the Bronx bounding box, which also catches 1,183 Manhattan and 1,965 Queens ramps"),
 D("bus_lanes",  "ycrg-ses3", "boro in ('BX','BX, MN')", "bus lanes, local streets", NYC_LIC, "base", page=5000),
 # ---- live / event feeds: 2025-01-01 onward only
 D("dob_permits", "rbx6-tga4", f"borough='Bronx' AND issued_date>='{SINCE_TS}'", "DOB NOW approved permits", NYC_LIC, "event", ["issued_date"], page=10000, pii=True),
 D("dob_filings_sheds", "w9ak-ipjd", f"borough='Bronx' AND shed='YES' AND filing_date>='{SINCE_TS}'", "DOB NOW job filings with sidewalk sheds", NYC_LIC, "event", ["filing_date"], page=5000, pii=True),
 D("certificates_of_occupancy", "pkdm-hqz6", f"borough='Bronx' AND submitted_date>='{SINCE_TS}'", "DOB NOW certificates of occupancy", NYC_LIC, "event", ["submitted_date"], page=10000, pii=True,
   note="filtered on submitted_date: c_of_o_issuance_date is text (MM/DD/YY) and cannot be range-filtered server-side"),
 D("ramp_complaints", "jagj-gttd", f"borough='BRONX' AND complaint_date>='{SINCE_TS}'", "pedestrian ramp complaints", NYC_LIC, "event", ["complaint_date"], page=5000, pii=True),
 D("tree_inspections", "4pt5-3vv4", f"{box('location')} AND inspectiondate>='{SINCE_TS}'", "forestry inspections", NYC_LIC, "event", ["inspectiondate"], page=5000),
 D("crashes", "h9gi-nx95", f"borough='BRONX' AND crash_date>='{SINCE_TS}'", "motor vehicle collisions (crashes)", NYC_LIC, "event", ["crash_date"], page=10000,
   note="rows with null borough (unlocated crashes) are excluded by the borough filter"),
 D("street_closures", "i6b5-j7bu", f"borough_code='X' AND work_end_date>='{SINCE_TS}'", "street closures by block (overlap with 2025+; Bronx code 'X' verified)", NYC_LIC, "event", ["work_end_date"], page=5000),
 D("street_closure_history", "ezy6-djsf", f"boroughname='BRONX' AND workenddate>='{SINCE_TS}'", "street closures by block and intersection", NYC_LIC, "event", ["workenddate"], page=10000),
 D("resurfacing", "ffaf-8mrv", f"borough_code='X' AND (location_actual_milling_start_date>='{SINCE_TS}' OR location_actual_paving_start_date>='{SINCE_TS}')",
   "DOT in-house resurfacing (Bronx code 'X' verified)", NYC_LIC, "event", ["location_actual_milling_start_date", "location_actual_paving_start_date"], page=10000),
 D("street_construction_permits", "tqtj-sjs8", f"boroughname='BRONX' AND permitissuedate>='{SINCE_TS}'", "street construction permits", NYC_LIC, "event", ["permitissuedate"], page=10000, pii=True),
 D("events", "tvpp-9vvx", f"event_borough='Bronx' AND start_date_time>='{SINCE_TS}'", "permitted events", NYC_LIC, "event", ["start_date_time"], page=5000),
 # ---- aggregates only (parking violations FY2026; never row-level, never plate/vehicle/summons)
 D("parking_violation_agg", "9mwx-gamw", "violation_county in ('BX','Bronx') AND issue_date between '" + SINCE_TS + "' and '{today}T23:59:59'",
   "parking violations: counts by street, precinct, code, month (cells < 5 suppressed)", NYC_LIC, "agg", ["issue_date"], page=200000, order="agg", window_col="issue_date",
   note="county values 'BX' and 'Bronx' both used (BX 1,765,548 + Bronx 131,523 rows in FY2026); dataset is FY2026 only; junk dates clamped to 2025-01-01..today"),
 # slowest set last (1.57M rows; deep offsets are slow)
 D("311", "erm2-nwe9", f"borough='BRONX' AND created_date>='{SINCE_TS}'", "311 service requests (needed columns only, no personal fields)", NYC_LIC, "event", ["created_date"],
   select=[":id"] + CALL311, page=25000, window_col="created_date"),
]
SUPERSEDED = {"trees2015": "trees_now"}   # uvpi-gqnh (2015 census) replaced by hn5i-inap
MIN_CELL = 5
AGG_SELECT = "street_name,violation_precinct,violation_code,date_trunc_ym(issue_date) AS month,count(*) AS n"
AGG_GROUP = "street_name,violation_precinct,violation_code,date_trunc_ym(issue_date)"
AGG_ORDER = "street_name,violation_precinct,violation_code,month"
STRIP_SYS = (":created_at", ":updated_at", ":version")

# ---------------------------------------------------------------- helpers
def utcnow(): return dt.datetime.now(dt.timezone.utc)
def iso(t): return t.strftime("%Y-%m-%dT%H:%M:%SZ")

def get(url, tries=TRIES, timeout=None, sleep=time.sleep):
    """GET with per-request timeout and exponential backoff + jitter. Retries network errors, 408/425/429/5xx and bad JSON bodies."""
    last = None
    for i in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "bronx-curbwatch-datalake"})
            with urllib.request.urlopen(req, timeout=timeout or TIMEOUT) as r:
                return r.read()
        except urllib.error.HTTPError as e:
            last = e
            if e.code not in (408, 425, 429, 500, 502, 503, 504): raise
            ra = e.headers.get("Retry-After") if e.headers else None
            wait = float(ra) if ra and ra.isdigit() else None
        except (urllib.error.URLError, TimeoutError, ConnectionError, OSError, http_incomplete()) as e:
            last, wait = e, None
        if i == tries - 1: raise last
        sleep(min(BACKOFF_CAP, wait if wait is not None else BACKOFF_BASE * (2 ** i)) + random.uniform(0, 0.5))

def http_incomplete():
    import http.client
    return http.client.IncompleteRead

def get_json(url, tries=TRIES):
    """GET + parse; a truncated/garbled body counts as a retryable failure."""
    last = None
    for i in range(3):
        try: return json.loads(get(url, tries))
        except ValueError as e:
            last = e; time.sleep(BACKOFF_BASE * (i + 1))
    raise last

def q(id_, params):
    assert_not_banned(id_)
    return f"{HOST}/resource/{id_}.json?" + urllib.parse.urlencode(params)

def count_once(id_, where):
    return int(get_json(q(id_, {"$select": "count(*)", "$where": where}))[0]["count"])

def stable_count(id_, where, optional=False, reads=6):
    """Sample count(*) until two consecutive reads agree. Returns (value|None, samples). Spatial counts can flap between replicas."""
    samples = []
    try:
        for _ in range(reads):
            samples.append(count_once(id_, where))
            if len(samples) >= 2 and samples[-1] == samples[-2]: return samples[-1], samples
            time.sleep(1)
    except Exception as e:
        if not optional: raise
        samples.append(f"error: {type(e).__name__}")
        return None, samples
    nums = [s for s in samples if isinstance(s, int)]
    return (max(set(nums), key=nums.count) if nums else None), samples   # never agreed: report the mode, flagged by caller

def source_updated(id_):
    """Socrata rowsUpdatedAt as a UTC ISO string (None if unavailable)."""
    assert_not_banned(id_)
    try:
        v = get_json(f"{HOST}/api/views/{id_}.json").get("rowsUpdatedAt")
        return iso(dt.datetime.fromtimestamp(int(v), dt.timezone.utc)) if v else None
    except Exception:
        return None

def age_fields(up, now=None):
    if not up: return {"age_days": None, "age_label": "source date unknown"}
    d = ((now or utcnow()) - dt.datetime.strptime(up, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=dt.timezone.utc)).days
    return {"age_days": d, "age_label": f"source updated {up[:10]} ({d} days old at fetch)"}

def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""): h.update(b)
    return h.hexdigest()

def atomic_write(path, writer, mode="w"):
    """writer(fileobj); file appears at `path` only after a complete, fsynced write."""
    tmp = f"{path}.tmp.{os.getpid()}"
    try:
        with open(tmp, mode) as f:
            writer(f); f.flush(); os.fsync(f.fileno())
        os.replace(tmp, path)
    except BaseException:
        if os.path.exists(tmp): os.remove(tmp)
        raise

def write_json(path, obj, **kw): atomic_write(path, lambda f: json.dump(obj, f, **kw))

def resolve_where(ds, today=None):
    return ds["where"].replace("{today}", today or utcnow().strftime("%Y-%m-%d"))

def fingerprint(ds):
    """Stable definition hash (where template, select, page size, order) used for resume and definition-drift detection."""
    return hashlib.sha256(json.dumps([ds["id"], ds["where"], ds["select"], ds["order"], ds["kind"], ds["window_col"]], sort_keys=True).encode()).hexdigest()[:16]

def month_windows(today=None):
    """[start, next_start) month windows from SINCE through the current month (aggregates are fetched per month, never with deep offsets)."""
    t = dt.datetime.strptime(today or utcnow().strftime("%Y-%m-%d"), "%Y-%m-%d")
    y, m = int(SINCE[:4]), int(SINCE[5:7]); out = []
    while (y, m) <= (t.year, t.month):
        ny, nm = (y + 1, 1) if m == 12 else (y, m + 1)
        out.append((f"{y:04d}-{m:02d}-01T00:00:00", f"{ny:04d}-{nm:02d}-01T00:00:00")); y, m = ny, nm
    return out

def row_params(ds, where, limit, off):
    if ds["kind"] == "agg":
        assert not (FORBIDDEN_COLS & set(re.findall(r"[a-z_0-9]+", AGG_SELECT + AGG_GROUP))), "forbidden column in aggregate"
        return {"$select": AGG_SELECT, "$where": where, "$group": AGG_GROUP, "$having": f"count(*)>={MIN_CELL}", "$order": AGG_ORDER, "$limit": limit, "$offset": off}
    sel = ds["select"] or [":*", "*"]
    assert not (FORBIDDEN_COLS & set(sel)), "forbidden column requested"
    return {"$select": ",".join(sel), "$where": where, "$order": ":id", "$limit": limit, "$offset": off}

def clean_rows(ds, rows):
    out = []
    for r in rows:
        for k in STRIP_SYS: r.pop(k, None)
        if ds["pii"]:
            for k in [k for k in r if PII_RE.search(k)]: del r[k]
        bad = FORBIDDEN_COLS & set(r)
        if bad: raise RuntimeError(f"{ds['key']}: forbidden fields in response: {sorted(bad)}")
        if ds["kind"] == "agg":
            if int(r.get("n", 0)) < MIN_CELL: continue      # small-cell suppression (also enforced server-side)
            r["n"] = int(r["n"])
        out.append(r)
    return out

def fetch_pages(ds, where, parts_dir, fetch=None):
    """Page until a short page, checkpointing each page atomically. Resumes from existing pages of the same fingerprint.
    Datasets with a window_col (aggregates, 311) are split into month windows on that column so no query pages deep into
    the table; rows inside a window are still ordered by :id and paged by offset.
    Pages are cleaned (system fields, PII columns, small cells, forbidden-field check) BEFORE they touch disk, so raw
    personal/vehicle fields are never persisted, not even in the temporary checkpoint. Yields ((win, page), rows, n_raw, resumed)."""
    fetch = fetch or (lambda u: get_json(u))
    os.makedirs(parts_dir, exist_ok=True)
    stamp = os.path.join(parts_dir, "state.json"); fp = "v2|" + fingerprint(ds) + "|" + where + "|" + str(ds["page"])
    def stamp_ok():
        try:
            with open(stamp) as f: return json.load(f).get("fp") == fp
        except (OSError, ValueError): return False
    if not stamp_ok():
        for f in os.listdir(parts_dir): os.remove(os.path.join(parts_dir, f))
        write_json(stamp, {"fp": fp})
    page, resumed = ds["page"], 0
    wcol = ds["window_col"]
    wins = month_windows() if wcol else [None]
    for wi, win in enumerate(wins):
        wwhere = where if win is None else f"({where}) AND {wcol}>='{win[0]}' AND {wcol}<'{win[1]}'"
        i = 0
        while True:
            pp = os.path.join(parts_dir, f"w{wi:03d}_p{i:05d}.json"); cp = None
            if os.path.exists(pp):
                try:
                    with open(pp) as f: cp = json.load(f)
                    if not (isinstance(cp, dict) and "n_raw" in cp and "rows" in cp): cp = None
                    else: resumed += 1
                except ValueError: cp = None
            if cp is None:
                raw = fetch(q(ds["id"], row_params(ds, wwhere, page, 0 if ds["kind"] == "agg" else i * page)))
                if ds["kind"] == "agg" and len(raw) >= page: raise RuntimeError(f"{ds['key']}: window {win[0][:7]} returned {len(raw)} cells (>= page {page}); raise page")
                cp = {"n_raw": len(raw), "rows": clean_rows(ds, raw)}
                write_json(pp, cp, separators=(",", ":"))
            yield (wi, i), cp["rows"], cp["n_raw"], resumed
            if ds["kind"] == "agg" or cp["n_raw"] < page: break
            i += 1

def assemble(ds, where, parts_dir, fetch=None, log=print):
    """Returns (rows, stats). Rows are cleaned, de-duplicated by :id, in :id order."""
    rows, seen, dups, raw, resumed = [], set(), 0, 0, 0
    for i, pg, n_raw, resumed in fetch_pages(ds, where, parts_dir, fetch):
        raw += n_raw
        for r in pg:
            rid = r.get(":id")
            if rid is not None:
                if rid in seen: dups += 1; continue
                seen.add(rid)
            rows.append(r)
    return rows, {"rows_raw_paged": raw, "duplicates_dropped": dups, "pages_resumed": resumed}

def empty_geom_rows(rows):
    n = 0
    for r in rows:
        for v in r.values():
            if isinstance(v, dict) and "coordinates" in v and not v["coordinates"]: n += 1; break
    return n

def date_range(ds, rows):
    out = {}
    for c in ds["date_cols"]:
        vals = [r[c] for r in rows if r.get(c)]
        if vals: out[c] = [min(vals), max(vals)]
    return out

def fetch_dataset(ds, out_dir, man, log=print):
    key, id_ = ds["key"], ds["id"]; where = resolve_where(ds)
    parts = os.path.join(out_dir, ".parts", key); p = os.path.join(out_dir, key + ".json")
    expected, samples = (None, []) if ds["kind"] == "agg" else stable_count(id_, where, ds["count_optional"])
    for attempt in range(3):   # a live dataset can change while we page it; re-count and retry
        rows, st = assemble(ds, where, parts)
        if ds["kind"] == "agg" or expected is None or len(rows) == expected: break
        expected2, samples2 = stable_count(id_, where, True)
        samples += samples2
        if expected2 is not None and len(rows) == expected2: expected = expected2; break
        log(f"  {key}: paged {len(rows)} unique rows vs count(*) {expected}/{expected2}; retry {attempt + 1}")
        shutil.rmtree(parts, ignore_errors=True)
        if expected2 is not None: expected = expected2
    n = len(rows)
    def w(f):
        f.write("[")
        for i, r in enumerate(rows):
            if i: f.write(",")
            f.write(json.dumps(r, separators=(",", ":")))
        f.write("]")
    atomic_write(p, w)
    up = source_updated(id_); now = utcnow()
    ent = {"id": id_, "kind": ds["kind"], "role": ds["role"], "licence_note": ds["lic"], "where": where, "fingerprint": fingerprint(ds),
           "rows_expected": expected, "rows": n,
           "count_matches": (n == expected) if expected is not None else None,
           "count_samples": samples, **st,
           "empty_geometry_rows": empty_geom_rows(rows),
           "bytes": os.path.getsize(p), "sha256": sha(p), "url": f"{HOST}/d/{id_}",
           "source_updated_utc": up, "fetched_utc": iso(now)}
    if ds["kind"] in ("base", "static", "status"): ent.update(age_fields(up, now))
    if ds["date_cols"]: ent.update({"date_cols": ds["date_cols"], "since": SINCE, "date_range_observed": date_range(ds, rows)})
    if ds["kind"] == "agg": ent.update({"suppressed_below": MIN_CELL, "fields": ["street_name", "violation_precinct", "violation_code", "month", "n"], "total_violations": sum(r["n"] for r in rows)})
    if ds["note"]: ent["note"] = ds["note"]
    if ds["key"] in SUPERSEDED.values(): ent["supersedes"] = [k for k, v in SUPERSEDED.items() if v == ds["key"]]
    shutil.rmtree(parts, ignore_errors=True)
    return ent

def save_manifests(man, out_dir, repo_manifest=True):
    write_json(os.path.join(out_dir, "MANIFEST.json"), man, indent=1)
    if repo_manifest: write_json(REPO_MANIFEST, man, indent=1)

# ---------------------------------------------------------------- ASP holiday calendar (.ics)
# Official NYC DOT alternate-side-parking suspension calendars (holiday files only; weather/emergency suspensions are NOT in them).
ASP_KEY = "asp_calendar"
ASP_HOST, ASP_PATH = "www.nyc.gov", "/html/dot/downloads/misc/{year}-alternate-side.ics"
ASP_LIC = "NYC DOT public calendar download, terms not re-verified"
ASP_MAX_BYTES = 1 << 20   # a calendar is ~23 KB; refuse anything absurd

def asp_url(year):
    assert isinstance(year, int) and 2025 <= year <= 2100
    return f"https://{ASP_HOST}{ASP_PATH.format(year=year)}"

def asp_years(today=None):
    """SINCE year through next year (DOT publishes next year's file in the fall)."""
    y = int((today or utcnow().strftime("%Y-%m-%d"))[:4])
    return list(range(int(SINCE[:4]), y + 2))

def ics_unfold(text):
    out = []
    for ln in text.replace("\r\n", "\n").replace("\r", "\n").split("\n"):
        if ln[:1] in (" ", "\t") and out: out[-1] += ln[1:]
        else: out.append(ln)
    return out

def ics_unescape(v): return re.sub(r"\\([\\;,nN])", lambda m: "\n" if m.group(1) in "nN" else m.group(1), v)

def ics_date(v):
    """VALUE=DATE (YYYYMMDD) or date-time (YYYYMMDD[THHMMSS[Z]]) -> 'YYYY-MM-DD'; None if malformed."""
    m = re.match(r"^(\d{4})(\d{2})(\d{2})", v.strip())
    if not m: return None
    try: return dt.date(int(m[1]), int(m[2]), int(m[3])).isoformat()
    except ValueError: return None

def parse_asp_ics(text):
    """Parse VEVENTs into [{start, end_exclusive, summary, description, suspended}] sorted by date. Only the fields the app needs."""
    ev, cur = [], None
    for ln in ics_unfold(text):
        if ln == "BEGIN:VEVENT": cur = {}
        elif ln == "END:VEVENT":
            if cur is not None and cur.get("start"):
                s_ = cur.get("summary", "")
                ev.append({"start": cur["start"], "end_exclusive": cur.get("end") or cur["start"], "summary": s_,
                           "description": cur.get("description", ""), "suspended": "suspend" in s_.lower()})
            cur = None
        elif cur is not None and ":" in ln:
            name, _, val = ln.partition(":"); name = name.split(";")[0].upper()
            if name == "DTSTART": cur["start"] = ics_date(val)
            elif name == "DTEND": cur["end"] = ics_date(val)
            elif name == "SUMMARY": cur["summary"] = ics_unescape(val).strip()
            elif name == "DESCRIPTION": cur["description"] = ics_unescape(val).strip()
    return sorted(ev, key=lambda e: (e["start"], e["summary"]))

def fetch_ics_bytes(url):
    host = urllib.parse.urlsplit(url).netloc
    if host != ASP_HOST: raise RuntimeError(f"refusing non-allowlisted ICS host {host}")
    b = get(url)
    if len(b) > ASP_MAX_BYTES: raise RuntimeError(f"ICS too large: {len(b)} bytes")
    if b"BEGIN:VCALENDAR" not in b[:200]: raise RuntimeError("not an iCalendar file")
    return b

def fetch_asp_sources(today=None, fetch=None):
    """[(year, url, raw_bytes|None)]; a missing (404) file is tolerated only for a future year."""
    fetch = fetch or fetch_ics_bytes
    cur = int((today or utcnow().strftime("%Y-%m-%d"))[:4]); out = []
    for y in asp_years(today):
        u = asp_url(y)
        try: out.append((y, u, fetch(u)))
        except urllib.error.HTTPError as e:
            if e.code == 404 and y > cur: out.append((y, u, None))
            else: raise
    return out

def fetch_asp(out_dir, today=None, fetch=None, now=None):
    """Download, parse (events with start >= SINCE only), hash, write <out>/asp_calendar.json; returns the manifest entry."""
    srcs = fetch_asp_sources(today, fetch); rows, sources = [], []
    for y, u, b in srcs:
        if b is None: sources.append({"year": y, "url": u, "status": "not published"}); continue
        text = b.decode("utf-8", errors="replace")
        ev = [e for e in parse_asp_ics(text) if e["start"] >= SINCE]
        if not ev: raise RuntimeError(f"{u}: no events parsed")
        rows += [dict(e, source_year=y) for e in ev]
        sources.append({"year": y, "url": u, "status": "ok", "bytes": len(b), "raw_sha256": hashlib.sha256(b).hexdigest(), "events": len(ev)})
    rows.sort(key=lambda e: (e["start"], e["summary"]))
    p = os.path.join(out_dir, ASP_KEY + ".json"); write_json(p, rows, separators=(",", ":"))
    return {"id": "nyc-dot-asp-ics", "kind": "calendar", "role": "alternate side parking holiday suspensions (holiday .ics only; no weather/emergency suspensions)",
            "licence_note": ASP_LIC, "where": f"year in {asp_years(today)} AND start>={SINCE}", "sources": sources, "rows": len(rows),
            "date_range_observed": {"start": [rows[0]["start"], rows[-1]["start"]]}, "since": SINCE,
            "bytes": os.path.getsize(p), "sha256": sha(p), "url": f"https://{ASP_HOST}/html/dot/motorist/atworkparking.page",
            "fetched_utc": iso(now or utcnow())}

def check_asp(man, fetch=None, today=None, log=print):
    """Freshness of the ASP calendars by raw-content hash. Returns 'changed' | 'current' | 'unknown'."""
    m = man.get(ASP_KEY)
    if not m: log(f"NEW      {ASP_KEY} not in manifest"); return "changed"
    old = {s["year"]: s.get("raw_sha256") for s in m.get("sources", [])}
    try: srcs = fetch_asp_sources(today, fetch)
    except Exception as e: log(f"UNKNOWN  {ASP_KEY} ({type(e).__name__}: {e})"); return "unknown"
    new = {y: (hashlib.sha256(b).hexdigest() if b is not None else None) for y, u, b in srcs}
    if new != old: log(f"CHANGED  {ASP_KEY} calendar content or year set changed"); return "changed"
    log(f"current  {ASP_KEY}"); return "current"

def check(man, datasets, only=None, up_fn=source_updated, log=print, asp_fetch=None, with_asp=False, keys_out=None):
    """Freshness report. Returns exit code: 2 changes, 1 unreadable upstream, 0 current."""
    changed, unknown = [], 0
    for ds in datasets:
        key = ds["key"]
        if only and key not in only: continue
        m = man.get(key)
        if not m: changed.append(key); log(f"NEW      {key} ({ds['id']}) not in manifest"); continue
        drift = (m["fingerprint"] != fingerprint(ds)) if m.get("fingerprint") else (m.get("where") != resolve_where(ds))
        if drift:
            changed.append(key); log(f"DEFINITION {key} filter/definition differs from manifest"); continue
        up = up_fn(ds["id"]); old = m.get("source_updated_utc")
        if up is None: unknown += 1; log(f"UNKNOWN  {key} (could not read upstream date)"); continue
        if old is None: changed.append(key); log(f"BASELINE {key} upstream={up} (no stored date)"); continue
        age = age_fields(up)["age_days"]
        if up != old: changed.append(key); log(f"CHANGED  {key} {old} -> {up}")
        else: log(f"current  {key} {up} (age {age}d)")
    if with_asp and (not only or ASP_KEY in only):
        r = check_asp(man, asp_fetch, log=log)
        if r == "changed": changed.append(ASP_KEY)
        elif r == "unknown": unknown += 1
    keys = {d["key"] for d in datasets} | {ASP_KEY}
    for k in man:
        if k in SUPERSEDED: changed.append(k); log(f"SUPERSEDED {k} still in manifest (replaced by {SUPERSEDED[k]}); run --prune/--refresh")
        elif k not in keys: log(f"ORPHAN   {k} in manifest but not in DATASETS")
    if keys_out is not None: keys_out.extend(changed)
    log(f"summary: {len(changed)} changed, {unknown} unknown")
    return 2 if changed else (1 if unknown else 0)

def prune(man, out_dir, log=print):
    for old, new in SUPERSEDED.items():
        p = os.path.join(out_dir, old + ".json")
        if old in man or os.path.exists(p):
            man.pop(old, None)
            if os.path.exists(p): os.remove(p)
            log(f"pruned superseded {old} (replaced by {new})")

def lock_out_dir(out_dir):
    """Exclusive non-blocking lock on <out>/.lock: two runs sharing .parts/ clobber each other's checkpoints. Returns the open handle."""
    import fcntl
    fh = open(os.path.join(out_dir, ".lock"), "w")
    try: fcntl.flock(fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError: raise SystemExit(f"another secure_data.py run holds {out_dir}/.lock; refusing to run concurrently")
    return fh

def main(argv=None):
    ap = argparse.ArgumentParser()
    ap.add_argument("--out"); ap.add_argument("--only"); ap.add_argument("--count-only", action="store_true"); ap.add_argument("--verify", action="store_true")
    ap.add_argument("--check", action="store_true"); ap.add_argument("--refresh", action="store_true"); ap.add_argument("--force", action="store_true")
    ap.add_argument("--manifest", help="manifest for --check (default <out>/MANIFEST.json, else tools/data/MANIFEST.json)")
    ap.add_argument("--no-repo-manifest", action="store_true", help="do not mirror the manifest into tools/data/")
    a = ap.parse_args(argv)
    only = set(a.only.split(",")) if a.only else None
    if a.check:
        mp = a.manifest or (os.path.join(a.out, "MANIFEST.json") if a.out and os.path.exists(os.path.join(a.out, "MANIFEST.json")) else REPO_MANIFEST)
        man = json.load(open(mp)) if os.path.exists(mp) else {}
        return check(man, DATASETS, only, with_asp=True)
    if not a.out: ap.error("--out is required")
    os.makedirs(a.out, exist_ok=True)
    _lock = lock_out_dir(a.out) if not (a.verify or a.count_only) else None   # held until process exit
    mp = os.path.join(a.out, "MANIFEST.json")
    man = json.load(open(mp)) if os.path.exists(mp) else {}
    if a.refresh and not a.force and not a.verify and not a.count_only:
        ch = []; rc = check(man, DATASETS, only, with_asp=True, keys_out=ch)   # re-pull only what changed upstream
        ch = [k for k in ch if k not in SUPERSEDED]
        if not ch: print("refresh: nothing changed"); return 0 if rc != 1 else 1
        only = set(ch)
    if a.verify:
        bad = 0
        for k, m in man.items():
            p = os.path.join(a.out, k + ".json"); ok = os.path.exists(p) and sha(p) == m["sha256"]
            print(("OK  " if ok else "BAD ") + k); bad += (not ok)
        return 1 if bad else 0
    if not a.count_only:
        prune(man, a.out); save_manifests(man, a.out, not a.no_repo_manifest)
    fail = 0
    if not a.count_only and (not only or ASP_KEY in only):
        try:
            man[ASP_KEY] = fetch_asp(a.out); save_manifests(man, a.out, not a.no_repo_manifest)
            print(f"ok   {ASP_KEY:28s} rows={man[ASP_KEY]['rows']:>8} MB={man[ASP_KEY]['bytes']/1e6:7.1f}")
        except Exception as e:
            fail += 1; print(f"FAIL {ASP_KEY}: {type(e).__name__}: {e}", file=sys.stderr)
    for ds in DATASETS:
        key, id_ = ds["key"], ds["id"]
        if only and key not in only: continue
        try:
            if a.count_only:
                n, s = (None, []) if ds["kind"] == "agg" else stable_count(id_, resolve_where(ds), True)
                print(f"{key:28s} {id_} rows={n} samples={s}"); continue
            p = os.path.join(a.out, key + ".json"); m = man.get(key)
            if not a.force and m and os.path.exists(p) and sha(p) == m["sha256"] and m.get("where") == resolve_where(ds) and ds["kind"] != "agg":
                up = source_updated(id_)
                if up and m.get("fetched_utc") and up <= m["fetched_utc"]:
                    if "count_matches" not in m: m["count_matches"] = (m.get("rows") == m.get("rows_expected")); m.setdefault("backfilled_fields", []).append("count_matches")
                    if m.get("source_updated_utc") != up or m.get("fingerprint") != fingerprint(ds) or (ds["kind"] in ("base", "static", "status") and "age_days" not in m) or m.get("backfilled_fields"):
                        m.update({"source_updated_utc": up, "fingerprint": fingerprint(ds), "kind": ds["kind"], **(age_fields(up) if ds["kind"] in ("base", "static", "status") else {})})
                        if ds["note"]: m["note"] = ds["note"]
                        save_manifests(man, a.out, not a.no_repo_manifest)
                    print(f"skip {key} (verified, unchanged upstream since fetch; metadata backfilled)"); continue
            ent = fetch_dataset(ds, a.out, man)
            man[key] = ent; save_manifests(man, a.out, not a.no_repo_manifest)
            flag = "" if ent["count_matches"] in (True, None) else "  WARN count mismatch"
            print(f"ok   {key:28s} rows={ent['rows']:>8} MB={ent['bytes']/1e6:7.1f} count_matches={ent['count_matches']}{flag}"); sys.stdout.flush()
        except Exception as e:
            fail += 1; print(f"FAIL {key} {id_}: {type(e).__name__}: {e}", file=sys.stderr); sys.stderr.flush()
    return 1 if fail else 0

if __name__ == "__main__":
    sys.exit(main())
