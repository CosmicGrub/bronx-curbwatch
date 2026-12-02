#!/usr/bin/env python3
"""Fetch the NYC street centerline (inkn-q76z) for one or more boroughs, only the fields the road graph uses.

python3 tools/nav/fetch_centerline.py --out /home/claude/datalake/centerline_nyc.json --boroughs 1,2,3,4,5
Borough codes: 1 Manhattan, 2 Bronx, 3 Brooklyn, 4 Queens, 5 Staten Island. Free, ungated NYC Open Data (no key).
"""
import argparse, json, os, ssl, sys, time, urllib.parse, urllib.request

FIELDS = ("the_geom,physicalid,l_low_hn,l_high_hn,r_low_hn,r_high_hn,l_zip,r_zip,trafdir,rw_type,boroughcode,posted_speed,"
          "segmentlength,streetwidth,from_level_code,to_level_code,number_travel_lanes,full_street_name,snow_priority,"
          "truck_route_type,bike_lane,nonped")
BASE = "https://data.cityofnewyork.us/resource/inkn-q76z.json"

def get(url, tries=4):
    ctx = ssl.create_default_context(cafile=os.path.expanduser("~/.ccr/ca-bundle.crt")) if os.path.exists(os.path.expanduser("~/.ccr/ca-bundle.crt")) else None
    for i in range(tries):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={"User-Agent": "bronx-curbwatch-build"}), timeout=120, context=ctx) as r:
                return json.load(r)
        except Exception as e:
            if i == tries - 1: raise
            time.sleep(3 * (i + 1))

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True); ap.add_argument("--boroughs", default="1,2,3,4,5")
    a = ap.parse_args(); rows = []
    for b in a.boroughs.split(","):
        off = 0
        while True:
            q = urllib.parse.urlencode({"$select": FIELDS, "$where": f"boroughcode='{b}'", "$order": "objectid", "$limit": 10000, "$offset": off})
            page = get(f"{BASE}?{q}")
            rows += page; off += len(page)
            print(f"borough {b}: {off}", flush=True)
            if len(page) < 10000: break
    json.dump(rows, open(a.out, "w"), separators=(",", ":"))
    print("total", len(rows))

if __name__ == "__main__":
    sys.exit(main())
