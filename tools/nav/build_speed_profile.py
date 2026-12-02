#!/usr/bin/env python3
"""Time-of-day congestion factors per borough from the live NYC DOT traffic-speeds feed (i4gi-tjb9).

For each borough, day-of-week and hour: factor = (best-hour speed) / (that hour's speed), clamped to 1.0..3.0.
The feed covers arterial and highway sensor links only (no local streets), and Bronx coverage is thin (about two dozen
links), so these are borough-wide estimates, applied with damping on local streets. Output: mobile/assets/nav/speed_profile.json.

python3 tools/nav/build_speed_profile.py --from 2026-11-02 --to 2026-11-23 --out mobile/assets/nav/speed_profile.json
"""
import argparse, collections, json, os, ssl, sys, urllib.parse, urllib.request

U = "https://data.cityofnewyork.us/resource/i4gi-tjb9.json"
BORO = {"Manhattan": 1, "Bronx": 2, "Brooklyn": 3, "Queens": 4, "Staten Island": 5}

def get(params):
    cafile = os.path.expanduser("~/.ccr/ca-bundle.crt")
    ctx = ssl.create_default_context(cafile=cafile) if os.path.exists(cafile) else None
    url = U + "?" + urllib.parse.urlencode(params)
    with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "bronx-curbwatch-build"}), timeout=120, context=ctx) as r:
        return json.load(r)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--from", dest="frm", required=True); ap.add_argument("--to", required=True); ap.add_argument("--out", required=True)
    a = ap.parse_args()
    rows = get({
        "$select": "borough,date_extract_dow(data_as_of) as dow,date_extract_hh(data_as_of) as h,avg(speed::number) as mph,count(*) as n",
        "$where": f"data_as_of >= '{a.frm}T00:00:00' AND data_as_of < '{a.to}T00:00:00'",
        "$group": "borough,dow,h", "$limit": 2000})
    prof = collections.defaultdict(lambda: collections.defaultdict(dict)); n = 0
    for r in rows:
        b = BORO.get(r["borough"])
        if not b: continue
        prof[b][int(r["dow"])][int(r["h"])] = (float(r["mph"]), int(r["n"])); n += int(r["n"])
    out = {"source": "NYC DOT Traffic Speeds i4gi-tjb9, live aggregate", "window": [a.frm, a.to], "readings": n,
           "note": "arterial and highway sensor links only; factor 1.0 = best hour; local streets use a damped version", "boroughs": {}}
    for b, days in prof.items():
        table = {}
        for d in range(7):
            hrs = days.get(d, {})
            good = [v[0] for v in hrs.values() if v[1] >= 50]
            if len(good) < 12: continue
            best = sorted(good)[-max(1, len(good) // 6)]  # a high percentile, not the single noisiest hour
            table[str(d)] = [round(min(3.0, max(1.0, best / hrs[h][0])), 3) if h in hrs and hrs[h][1] >= 50 and hrs[h][0] > 0 else None for h in range(24)]
        out["boroughs"][str(b)] = table
    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    json.dump(out, open(a.out, "w"), separators=(",", ":"))
    print("readings", n, {k: len(v) for k, v in out["boroughs"].items()})

if __name__ == "__main__":
    sys.exit(main())
