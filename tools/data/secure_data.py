#!/usr/bin/env python3
"""Bronx CurbWatch: secure (download, hash, catalogue) every open dataset the app needs.

Usage:
  python3 tools/data/secure_data.py --out /path/lake            # fetch all
  python3 tools/data/secure_data.py --out /path/lake --count-only
  python3 tools/data/secure_data.py --out /path/lake --only sidewalk,curbs
  python3 tools/data/secure_data.py --out /path/lake --verify    # re-hash files against the manifest
  python3 tools/data/secure_data.py --out /path/lake --check     # which sources changed upstream since we fetched (exit 2 if any)
  python3 tools/data/secure_data.py --out /path/lake --refresh   # re-pull only the changed sources (use --force for all)

Writes <out>/<key>.json plus <out>/MANIFEST.json (rows, bytes, sha256, URL, filter, UTC time).
Resumable: a key whose file matches the manifest hash is skipped. Needs only the Python stdlib.
Set SSL_CERT_FILE if your network uses a proxy CA. The data is NOT committed to git; the manifest is.
"""
import argparse, hashlib, json, os, sys, time, urllib.parse, urllib.request

HOST = "https://data.cityofnewyork.us"
N, W, S, E = 40.9176, -73.9339, 40.7856, -73.7655   # Bronx bounding box
def box(col): return f"within_box({col},{N},{W},{S},{E})"

# key, id, where, role in the app, licence note
DATASETS = [
 ("footprints", "5zhs-2jue", box("the_geom"), "building footprints + height_roof", "NYC Open Data TOU"),
 ("sidewalk",   "52n9-sdep", box("the_geom"), "planimetric sidewalk polygons",     "NYC Open Data TOU (OTI)"),
 ("curbs",      "5xvt-8cbk", box("the_geom"), "planimetric curb lines",            "NYC Open Data TOU (OTI)"),
 ("roadbed",    "i36f-5ih7", box("the_geom"), "planimetric roadbed polygons",      "NYC Open Data TOU (OTI)"),
 ("plazas",     "ue2e-9jm2", box("the_geom"), "public plazas",                     "NYC Open Data TOU (OTI)"),
 ("pluto",      "64uk-42ks", "borough='BX'",  "lot use, floors, year built, retail area", "NYC Open Data TOU (DCP)"),
 ("bes",        "bsin-59hv", box("the_geom"), "building elevation and subgrade (stoops)", "NYC Open Data TOU"),
 ("trees2015",  "uvpi-gqnh", "borocode='2'",  "street trees: species, DBH, health", "NYC Open Data TOU (Parks)"),
 ("trees_now",  "hn5i-inap", box("location"), "forestry tree points (current)",  "NYC Open Data TOU (Parks)"),
 ("ramps",      "ufzp-rrqu", "borough='2'",   "pedestrian ramps: width, slope, condition", "NYC Open Data TOU (DOT)"),
 ("hydrants",   "5bgh-vtsn", "boro='2'",      "fire hydrants",                     "NYC Open Data TOU"),
 ("benches",    "esmy-s8q5", "borocode='2'",  "street seating",                    "NYC Open Data TOU"),
 ("linknyc",    "s4kf-3yrf", box("location"), "LinkNYC kiosks",                    "NYC Open Data TOU"),
 ("speedhumps", "jknp-skuy", box("the_geom"), "speed humps",                       "NYC Open Data TOU (DOT)"),
 ("bikeroutes", "mzxg-pwib", box("the_geom"), "bike lanes and routes",             "NYC Open Data TOU (DOT)"),
 ("centerline", "inkn-q76z", "boroughcode='2'", "street centerline: width, speed, direction", "NYC Open Data TOU (DoITT/DCP)"),
 ("signs",      "nfid-uabd", "borough='Bronx'", "parking regulation signs",        "NYC Open Data TOU (DOT)"),
]
PAGE = 20000

def get(url, tries=5):
    for i in range(tries):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "bronx-curbwatch-datalake"}), timeout=120) as r:
                return r.read()
        except Exception as e:
            if i == tries - 1: raise
            time.sleep(2 * (i + 1))

def q(id_, params): return f"{HOST}/resource/{id_}.json?" + urllib.parse.urlencode(params)
def count(id_, where):
    r = json.loads(get(q(id_, {"$select": "count(*)", "$where": where})))
    return int(r[0]["count"])

def source_updated(id_):
    """Socrata rowsUpdatedAt as a UTC ISO string (None if unavailable)."""
    try:
        v = json.loads(get(f"{HOST}/api/views/{id_}.json")).get("rowsUpdatedAt")
        return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(int(v))) if v else None
    except Exception:
        return None

def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""): h.update(b)
    return h.hexdigest()

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True); ap.add_argument("--only"); ap.add_argument("--count-only", action="store_true"); ap.add_argument("--verify", action="store_true"); ap.add_argument("--check", action="store_true"); ap.add_argument("--refresh", action="store_true"); ap.add_argument("--force", action="store_true")
    a = ap.parse_args(); os.makedirs(a.out, exist_ok=True)
    mp = os.path.join(a.out, "MANIFEST.json")
    man = json.load(open(mp)) if os.path.exists(mp) else {}
    if a.verify:
        bad = 0
        for k, m in man.items():
            p = os.path.join(a.out, k + ".json"); ok = os.path.exists(p) and sha(p) == m["sha256"]
            print(("OK  " if ok else "BAD ") + k); bad += (not ok)
        sys.exit(1 if bad else 0)
    only = set(a.only.split(",")) if a.only else None
    if a.check or a.refresh:
        changed = []
        for key, id_, where, role, lic in DATASETS:
            if only and key not in only: continue
            if key not in man: changed.append(key); print(f"NEW      {key}"); continue
            up = source_updated(id_); old = man[key].get("source_updated_utc")
            if up is None: print(f"UNKNOWN  {key} (could not read upstream date)"); continue
            if old is None: print(f"BASELINE {key} upstream={up} (no stored date; refresh to record)"); changed.append(key); continue
            if up != old: changed.append(key); print(f"CHANGED  {key} {old} -> {up}")
            else: print(f"current  {key} {up}")
        if a.check: sys.exit(2 if changed else 0)
        only = set(changed) if not a.force else only
        if not only and not a.force: print("nothing to refresh"); sys.exit(0)
    fail = 0
    for key, id_, where, role, lic in DATASETS:
        if only and key not in only: continue
        try:
            n = count(id_, where)
            if a.count_only: print(f"{key:11s} {id_} rows={n}"); continue
            p = os.path.join(a.out, key + ".json")
            if not a.force and not a.refresh and key in man and os.path.exists(p) and sha(p) == man[key]["sha256"] and man[key]["rows_expected"] == n:
                print(f"skip {key} (verified)"); continue
            for attempt in range(3):   # a live dataset can change while we page it; re-count and retry
                rows = []
                for off in range(0, n, PAGE):
                    rows += json.loads(get(q(id_, {"$where": where, "$order": ":id", "$limit": PAGE, "$offset": off})))
                n2 = count(id_, where)
                if len(rows) == n2: n = n2; break
                n = n2
            else:   # count(*) and paging disagree (seen on bike routes); keep the rows, record it
                print(f"WARN {key}: paged {len(rows)} rows but count(*) says {n}; recorded in manifest")
            with open(p, "w") as f: json.dump(rows, f, separators=(",", ":"))
            man[key] = {"id": id_, "role": role, "licence_note": lic, "where": where, "rows_expected": n, "rows": len(rows), "count_matches": len(rows) == n,
                        "bytes": os.path.getsize(p), "sha256": sha(p), "url": f"{HOST}/d/{id_}",
                        "source_updated_utc": source_updated(id_), "fetched_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
            json.dump(man, open(mp, "w"), indent=1)
            print(f"ok   {key:11s} rows={len(rows):>8} MB={os.path.getsize(p)/1e6:7.1f}")
        except Exception as e:
            fail += 1; print(f"FAIL {key} {id_}: {e}", file=sys.stderr)
    sys.exit(1 if fail else 0)
main()
