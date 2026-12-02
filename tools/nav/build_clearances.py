#!/usr/bin/env python3
"""Build mobile/assets/nav/clearances.json: posted / measured vertical clearances for NYC road structures.

Sources (both free, no key, no login; checked 2026-12-02):
  1. FHWA National Bridge Inventory, New York, 2025 delimited file
       https://www.fhwa.dot.gov/bridge/nbi/2025/delimited/NY25.txt   (US federal data, public domain, no key)
     Used: items 54A/54B (minimum vertical underclearance, only where 54A = 'H', a highway passes beneath) and item 53
     (minimum clearance over the bridge roadway). NBI values are in METRES; 99.99 / 0 mean "not applicable".
     These are inspection measurements, not necessarily the height painted on the sign.
  2. NYC Open Data "New York City Truck Routes" (DOT), id jjja-shxy, rows updated 2026-03-02, free Socrata API with no key.
     Used: the 'restrictio' text (posted limits on the truck-network tunnels and bridges, e.g. Holland Tunnel 12'6").
     The record point is the middle of the row's centerline geometry, so it sits on the street segment itself.
Rejected: NYC Open Data "Citywide Low Bridges" (rn6h-i66u): the record is only a link to a KML file on nyc.gov, and nyc.gov answered
this automated client with HTTP 403 (Akamai "Access Denied"), so the build cannot fetch it. Not worked around.

Usage: python3 tools/nav/build_clearances.py --out mobile/assets/nav/clearances.json [--nbi /tmp/NY25.txt] [--truck /tmp/tr_restricted.json]
Matching to graph segments happens in the app (mobile/lib/core/nav/clearance.dart), so a rebuilt road graph never goes stale.
"""
import argparse, csv, io, json, math, os, re, ssl, sys, time, urllib.parse, urllib.request

NBI_URL = "https://www.fhwa.dot.gov/bridge/nbi/2025/delimited/NY25.txt"
TRUCK_URL = "https://data.cityofnewyork.us/resource/jjja-shxy.json"
NYC_COUNTIES = {"005": "Bronx", "047": "Brooklyn", "061": "Manhattan", "081": "Queens", "085": "Staten Island"}
M_TO_FT = 3.280839895
MAX_FT = 15.5          # anything taller never matters to a legal NY vehicle (13 ft 6 in limit) plus margin


def get(url, tries=4):
    ca = os.path.expanduser("~/.ccr/ca-bundle.crt")
    ctx = ssl.create_default_context(cafile=ca) if os.path.exists(ca) else None
    for i in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "bronx-curbwatch-build"})
            with urllib.request.urlopen(req, timeout=180, context=ctx) as r:
                return r.read()
        except Exception:
            if i == tries - 1:
                raise
            time.sleep(3 * (i + 1))


def dms(v, deg_digits):
    """NBI packs coordinates as DDMMSSss (latitude) / DDDMMSSss (longitude); ss are hundredths of a second."""
    v = v.strip()
    if len(v) != deg_digits + 6 or not v.isdigit():
        return None
    d = int(v[:deg_digits]); m = int(v[deg_digits:deg_digits + 2]); s = int(v[deg_digits + 2:]) / 100.0
    return d + m / 60.0 + s / 3600.0


def clean(s):
    return s.strip().strip("'").strip()


def first_field(s):
    """NBI text columns are fixed width and glued ('EAST TREMONT AVE  EAST T'): keep the part before a double space."""
    return re.split(r"\s{2,}", clean(s))[0].strip()


def nbi_records(text):
    rd = csv.DictReader(io.StringIO(text))
    out, seen = [], 0
    for r in rd:
        if r["COUNTY_CODE_003"].strip() not in NYC_COUNTIES:
            continue
        seen += 1
        la, lo = dms(r["LAT_016"], 2), dms(r["LONG_017"], 3)
        if la is None or lo is None:
            continue
        lo = -lo
        if not (40.4 < la < 41.0 and -74.3 < lo < -73.6):
            continue
        sid = r["STRUCTURE_NUMBER_008"].strip().lstrip("0")
        try:
            under = float(r["VERT_CLR_UND_054B"]); over = float(r["VERT_CLR_OVER_MT_053"])
        except ValueError:
            continue
        county = NYC_COUNTIES[r["COUNTY_CODE_003"].strip()]
        if r["VERT_CLR_UND_REF_054A"].strip() == "H" and 0 < under < 90:
            ft = under * M_TO_FT
            if ft < MAX_FT:
                out.append({"id": f"nbi:{sid}:u", "src": "nbi2025", "kind": "under", "name": first_field(r["FEATURES_DESC_006A"]),
                            "alt": first_field(r["FACILITY_CARRIED_007"]), "h": round(ft, 1), "lat": round(la, 6), "lng": round(lo, 6), "boro": county})
        if 0 < over < 90:
            ft = over * M_TO_FT
            if ft < MAX_FT:
                out.append({"id": f"nbi:{sid}:o", "src": "nbi2025", "kind": "over", "name": first_field(r["FACILITY_CARRIED_007"]),
                            "alt": first_field(r["FEATURES_DESC_006A"]), "h": round(ft, 1), "lat": round(la, 6), "lng": round(lo, 6), "boro": county})
    return out, seen


FT_IN = re.compile(r"(\d{1,2})\s*'\s*-?\s*(\d{1,2})?")


LABELLED = re.compile(r"\b(Height(?: Limit)?|Ht|H|Up Rdwy|Low Rdwy|UpLevel|Upper Rdwy|Width(?: Limit)?|W)\b\s*[-:]?\s*(?:[A-Za-z ]+-\s*)?(\d{1,2})\s*'\s*-?\s*(\d{1,2})?", re.I)
HEIGHT_LABELS = {"height", "height limit", "ht", "h", "up rdwy", "low rdwy", "uplevel", "upper rdwy"}


def posted_height_ft(text):
    """Lowest height in a restriction string, or None. 'InRd- Ht-12'11" ... OutRd- Ht-13'4"' -> 12.92 (conservative: the lowest).
    Width clauses are skipped, and text that names no height ('No Through Trucks 11:00am') gives None."""
    low = None
    for m in LABELLED.finditer(text):
        if m.group(1).lower() not in HEIGHT_LABELS:
            continue
        ft = int(m.group(2)) + (int(m.group(3)) / 12.0 if m.group(3) else 0)
        if 8 <= ft <= 20 and (low is None or ft < low):
            low = ft
    return low


def mid_point(geom):
    pts = [p for part in geom["coordinates"] for p in part]
    if len(pts) < 2:
        return None
    seg = []
    tot = 0.0
    for a, b in zip(pts, pts[1:]):
        d = math.hypot((b[0] - a[0]) * math.cos(math.radians(a[1])), b[1] - a[1])
        seg.append(d); tot += d
    half = tot / 2
    for (a, b), d in zip(zip(pts, pts[1:]), seg):
        if half <= d or d == seg[-1]:
            t = 0 if d == 0 else min(1, half / d)
            return a[1] + (b[1] - a[1]) * t, a[0] + (b[0] - a[0]) * t
        half -= d
    return None


def truck_records(rows):
    out = []
    for r in rows:
        txt = (r.get("restrictio") or "").strip()
        if not txt or not r.get("the_geom"):
            continue
        h = posted_height_ft(txt)
        mp = mid_point(r["the_geom"])
        if h is None or mp is None:
            continue
        out.append({"id": f"tr:{r.get('segmentid')}", "src": "truckroutes2026", "kind": "posted", "name": (r.get("street") or "").strip(),
                    "h": round(h, 2), "lat": round(mp[0], 6), "lng": round(mp[1], 6), "boro": r.get("boroname", ""), "note": txt})
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True)
    ap.add_argument("--nbi", help="local NY25.txt (downloaded when omitted)")
    ap.add_argument("--truck", help="local JSON of jjja-shxy rows with restrictions (fetched when omitted)")
    a = ap.parse_args()
    nbi_text = open(a.nbi, encoding="latin-1").read() if a.nbi else get(NBI_URL).decode("latin-1")
    nbi, seen = nbi_records(nbi_text)
    if a.truck:
        rows = json.load(open(a.truck))
    else:
        q = urllib.parse.urlencode({"$where": "restrictio != ''", "$limit": 50000})
        rows = json.loads(get(f"{TRUCK_URL}?{q}"))
    tr = truck_records(rows)
    recs = tr + nbi
    doc = {"version": 1, "built": time.strftime("%Y-%m-%d"), "units": "feet",
           "sources": [
               {"id": "nbi2025", "name": "FHWA National Bridge Inventory 2025, New York (NY25.txt)", "url": NBI_URL, "licence": "US federal data, public domain", "key": False},
               {"id": "truckroutes2026", "name": "NYC DOT New York City Truck Routes (jjja-shxy), restriction text", "url": "https://data.cityofnewyork.us/d/jjja-shxy",
                "updated": "2026-03-02", "licence": "NYC Open Data terms (none stated on the record)", "key": False}],
           "caveat": "Guidance only. Clearances are measured or posted values that can be missing, stale or wrong. Never a guarantee for a real truck.",
           "records": recs}
    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    json.dump(doc, open(a.out, "w"), separators=(",", ":"))
    print(json.dumps({"nbi_nyc_structures": seen, "nbi_records": len(nbi), "truck_restriction_rows": len(rows), "truck_height_records": len(tr),
                      "total": len(recs), "bytes": os.path.getsize(a.out)}, indent=1))


if __name__ == "__main__":
    sys.exit(main())
