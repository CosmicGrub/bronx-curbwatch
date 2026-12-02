#!/usr/bin/env python3
"""Build the Bronx road graph the phone routes on, from the NYC street centerline (inkn-q76z, borough 2).

Input : <lake>/centerline.json  (fetched by tools/data/secure_data.py)
Output: mobile/assets/nav/nyc_roads.cwg  (binary, see write_cwg; + build report on stdout)

What it is: directed edges between segment endpoints, with posted speed, one-way direction, street name and house-number
ranges (so the app can find an address without any other dataset). What it is NOT: it has no turn restrictions, no lanes
and no signal data (NYC publishes none that we found). The app says so.

Direction rule (verified 2026-12-02): LION trafdir FT = traffic flows along the digitised direction, TF = against it.
Test: for 1,506 antiparallel carriageway pairs, the opposite carriageway lay on the LEFT of travel in 1,496 (99.3%), as
right-hand traffic requires, when FT is read as "along the digitised direction".

Usage: python3 tools/nav/build_road_graph.py --lake /home/claude/datalake --file centerline_nyc.json --out mobile/assets/nav/nyc_roads.cwg
"""
import argparse, collections, json, math, os, struct, sys

# LION rw_type values we treat as drivable. Meanings checked 2026-12-02 against the street names in each class:
# 1 street, 2 highway, 3 bridge (also holds pedestrian/bike paths on bridges), 4 tunnel, 5 boardwalk, 6 path or trail,
# 7 step street / pedestrian path, 8 driveway, 9 ramp, 10 alley, 12 unclear, 13 connector, 14 ferry route.
# Drivable: 1, 2, 3, 4, 9. Everything else (paths, boardwalk, steps, driveways, alleys, ferry, connectors) is left out.
DRIVABLE = {"1", "2", "3", "4", "9"}
DEFAULT_MPH = {"1": 25, "2": 40, "3": 30, "4": 35, "9": 25}   # NYC default limit is 25 mph; others are a guess, flagged
ABBR = {"AVE": "Avenue", "ST": "Street", "RD": "Road", "BLVD": "Boulevard", "PL": "Place", "DR": "Drive", "PKWY": "Parkway",
        "EXPY": "Expressway", "HWY": "Highway", "CT": "Court", "LN": "Lane", "TER": "Terrace", "SQ": "Square",
        "CONC": "Concourse", "BRG": "Bridge", "PLZ": "Plaza", "CIR": "Circle", "WAY": "Way", "TPKE": "Turnpike"}

# Walking mode (--mode walk): which segments a pedestrian may use. Ordinary streets, boardwalks, paths, step streets and the
# NV (no vehicles) paths on bridges; NOT highways, ramps, connectors, driveways, alleys, ferries. Bridges and tunnels that carry
# traffic are kept only when they are ordinary streets or marked as pedestrian paths: the big vehicle crossings are named below
# because their roadways have no sidewalk (their pedestrian paths are separate segments).
WALK_ALWAYS = {"1", "5", "6", "7"}
VEHICLE_ONLY_NAMES = ("EXPY", "EXPWY", "PKWY", "PY ", "QUEENSBORO", "WILLIAMSBURG", "MANHATTAN BRG", "BROOKLYN BRG",
                      "KENNEDY", "VERRAZZANO", "WHITESTONE", "THROGS", "GEORGE WASHINGTON BRG", "ALEXANDER HAMILTON",
                      "HENRY HUDSON", "TUNL", "TNNL", "UNDERPASS", "GOETHALS", "OUTERBRIDGE", "BAYONNE BRG")
PED_WORDS = ("PED", "BIKE", "PATH", "WALK", "FOOT", "GREENWAY")


def walkable(r):
    rw, td, name = str(r.get("rw_type")), r.get("trafdir"), (r.get("full_street_name") or "").upper()
    if rw in WALK_ALWAYS:
        return True
    if rw in ("3", "4"):
        if td == "NV" or any(w in name for w in PED_WORDS):
            return True
        return not any(v in name for v in VEHICLE_ONLY_NAMES) and rw == "3"
    return False


K = 111320.0


def num(v, default=None):
    try:
        return float(v)
    except (TypeError, ValueError):
        return default


def hn(v):
    """House number like '2501' or '2501-5' -> int of the leading digits, else None."""
    if not v:
        return None
    digits = ""
    for ch in str(v):
        if ch.isdigit():
            digits += ch
        else:
            break
    return int(digits) if digits else None


def line_of(row):
    pts = []
    for part in row["the_geom"]["coordinates"]:
        for p in part:
            if not pts or (abs(pts[-1][0] - p[0]) > 1e-9 or abs(pts[-1][1] - p[1]) > 1e-9):
                pts.append((p[0], p[1]))
    return pts


def length_m(pts):
    t = 0.0
    for a, b in zip(pts, pts[1:]):
        t += math.hypot((b[0] - a[0]) * K * math.cos(math.radians(a[1])), (b[1] - a[1]) * K)
    return t


def speakable(name):
    parts = [ABBR.get(w, w) for w in name.title().split()] if name else []
    return " ".join(parts)


def scc_edges(n, edges):
    """Return the set of node ids in the largest strongly connected component (iterative Tarjan)."""
    adj = [[] for _ in range(n)]
    for e in edges:
        adj[e[0]].append(e[1])
    index = [0] * n; low = [0] * n; on = [False] * n; seen = [False] * n
    stack = []; comp = [-1] * n; counter = 1; ncomp = 0
    for s in range(n):
        if seen[s]:
            continue
        work = [(s, 0)]
        while work:
            v, i = work.pop()
            if i == 0:
                seen[v] = True; index[v] = low[v] = counter; counter += 1; stack.append(v); on[v] = True
            recurse = False
            while i < len(adj[v]):
                w = adj[v][i]; i += 1
                if not seen[w]:
                    work.append((v, i)); work.append((w, 0)); recurse = True; break
                elif on[w]:
                    low[v] = min(low[v], index[w])
            if recurse:
                continue
            if low[v] == index[v]:
                while True:
                    w = stack.pop(); on[w] = False; comp[w] = ncomp
                    if w == v:
                        break
                ncomp += 1
            if work:
                u = work[-1][0]
                low[u] = min(low[u], low[v])
    sizes = collections.Counter(comp)
    big = sizes.most_common(1)[0][0]
    return {i for i in range(n) if comp[i] == big}, len(sizes)


def components_at_least(n, pairs, segs, edges, min_segs):
    """Undirected components; keep every component that holds at least [min_segs] segments (walking has islands: Staten Island,
    the Rockaways, City Island are separate pieces and must stay)."""
    parent = list(range(n))
    def find(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]; x = parent[x]
        return x
    for u, v in pairs:
        ru, rv = find(u), find(v)
        if ru != rv:
            parent[ru] = rv
    count = collections.Counter(find(e[0]) for e in edges if e[3] == 0)
    keep_roots = {r for r, c in count.items() if c >= min_segs}
    return {i for i in range(n) if find(i) in keep_roots}, len(keep_roots)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lake", required=True)
    ap.add_argument("--file", default="centerline.json", help="centerline file inside --lake (centerline_nyc.json for all five boroughs)")
    ap.add_argument("--out", required=True)
    ap.add_argument("--mode", choices=("drive", "walk"), default="drive")
    ap.add_argument("--min-component", type=int, default=15, help="walk mode: drop disconnected pieces with fewer segments")
    a = ap.parse_args()
    walk = a.mode == "walk"
    rows = json.load(open(os.path.join(a.lake, a.file)))

    node_id = {}; nodes = []
    def nid(p):
        k = (round(p[0], 6), round(p[1], 6))
        if k not in node_id:
            node_id[k] = len(nodes); nodes.append(k)
        return node_id[k]

    names = []; name_idx = {}
    def nm(s):
        if s not in name_idx:
            name_idx[s] = len(names); names.append(s)
        return name_idx[s]

    segs = []  # one per drivable physical segment
    skipped = collections.Counter()
    for r in rows:
        if walk:
            if not walkable(r):
                skipped["not walkable"] += 1; continue
            td = "TW"          # a pedestrian may go either way on every segment
        else:
            if r.get("rw_type") not in DRIVABLE:
                skipped["not drivable type"] += 1; continue
            td = r.get("trafdir")
            if td not in ("TW", "FT", "TF"):
                skipped["NV or missing direction"] += 1; continue
        if not r.get("the_geom"):
            skipped["no geometry"] += 1; continue
        pts = line_of(r)
        if len(pts) < 2:
            skipped["degenerate"] += 1; continue
        mph = num(r.get("posted_speed"))
        guessed = mph is None
        if guessed:
            mph = DEFAULT_MPH.get(r["rw_type"], 25)
        segs.append(dict(pts=pts, td=td, mph=mph, guessed=guessed, rw=r["rw_type"], name=r.get("full_street_name") or "",
                         ll=hn(r.get("l_low_hn")), lh=hn(r.get("l_high_hn")), rl=hn(r.get("r_low_hn")), rh=hn(r.get("r_high_hn")),
                         zip=r.get("l_zip") or r.get("r_zip") or "", lanes=num(r.get("number_travel_lanes"), 0),
                         truck=int(num(r.get("truck_route_type"), 0) or 0) if str(r.get("truck_route_type") or "").isdigit() else 0,
                         width=int(min(255, num(r.get("streetwidth"), 0) or 0)),
                         boro=int(num(r.get("boroughcode"), 0) or 0),
                         snow={"C": 1, "S": 2, "H": 3, "V": 4}.get(str(r.get("snow_priority") or "").strip().upper(), 0),
                         lvl=(r.get("from_level_code"), r.get("to_level_code"))))

    # directed edges (from, to, seg index, reversed?)
    edges = []
    for si, s in enumerate(segs):
        s["a"] = nid(s["pts"][0]); s["b"] = nid(s["pts"][-1])
        if s["a"] == s["b"]:
            skipped["loop with identical endpoints"] += 1; s["dead"] = True; continue
        if s["td"] in ("TW", "FT"):
            edges.append((s["a"], s["b"], si, 0))
        if s["td"] in ("TW", "TF"):
            edges.append((s["b"], s["a"], si, 1))

    if walk:
        keep, ncomp = components_at_least(len(nodes), [(e[0], e[1]) for e in edges], segs, edges, a.min_component)
    else:
        keep, ncomp = scc_edges(len(nodes), edges)
    edges = [e for e in edges if e[0] in keep and e[1] in keep]
    used_nodes = sorted({e[0] for e in edges} | {e[1] for e in edges})
    remap = {old: new for new, old in enumerate(used_nodes)}
    used_segs = sorted({e[2] for e in edges})
    sremap = {old: new for new, old in enumerate(used_segs)}

    lonlat = lambda p: (int(round(p[0] * 1e6)), int(round(p[1] * 1e6)))
    out_nodes = [lonlat(nodes[o]) for o in used_nodes]
    out_segs = [segs[o] for o in used_segs]
    out_edges = [(remap[e[0]], remap[e[1]], sremap[e[2]], e[3]) for e in edges]
    name_list = []; name_of = {}
    for s_ in out_segs:
        s_["ni"] = name_of.setdefault(s_["name"], len(name_of))
    name_list = [n for n, _ in sorted(name_of.items(), key=lambda kv: kv[1])]
    size = write_cwg(a.out, name_list, out_nodes, out_segs, out_edges, lonlat)
    print(json.dumps({
        "rows": len(rows), "drivable_segments_before_scc": len(segs), "nodes": len(out_nodes), "segments_kept": len(out_segs),
        "mode": a.mode, "directed_edges": len(out_edges), "components_found": ncomp, "skipped": dict(skipped),
        "default_speed_segments": sum(1 for s in out_segs if s["guessed"]), "bytes": size}, indent=1))


def write_cwg(path, names, nodes, segs, edges, lonlat):
    """CWG1 binary, little endian, columnar so the phone can map it straight into typed arrays.

    magic 'CWG1' | u32 counts: names, nodes, segs, edges, verts
    names: (u16 len, utf8)*  | nodes: i32 lon1e6, i32 lat1e6 each
    per segment columns: u32 nameIdx, f32 lengthM, u8 mph, u8 flags(bit0 speed guessed), u8 rwType, u8 lanes, u8 truckRoute,
      u8 widthFt, u8 borough(1 Manhattan..5 Staten Island), u8 snowClass(0 none, 1 C, 2 S, 3 H, 4 V; meanings of the letters unverified), u32 zip, i32 x4 house ranges (-1 none), u32 vertStart[n+1], then i32 lon[], i32 lat[] (vertices)
    edges: u32 from, u32 to, u32 seg, u8 reversed
    """
    out = bytearray(b"CWG1")
    verts = [[lonlat(p) for p in s["pts"]] for s in segs]
    nv = sum(len(v) for v in verts)
    out += struct.pack("<5I", len(names), len(nodes), len(segs), len(edges), nv)
    for n in names:
        b = n.encode(); out += struct.pack("<H", len(b)) + b
    for lon, lat in nodes:
        out += struct.pack("<ii", lon, lat)
    n = len(segs)
    out += struct.pack(f"<{n}I", *[s["ni"] for s in segs])
    out += struct.pack(f"<{n}f", *[length_m(s["pts"]) for s in segs])
    for key in ("mph",):
        out += bytes(int(s[key]) for s in segs)
    out += bytes(1 if s["guessed"] else 0 for s in segs)
    out += bytes(int(s["rw"]) for s in segs)
    out += bytes(min(255, int(s["lanes"])) for s in segs)
    out += bytes(min(255, s["truck"]) for s in segs)
    out += bytes(s["width"] for s in segs)
    out += bytes(s["boro"] for s in segs)
    out += bytes(s["snow"] for s in segs)
    out += struct.pack(f"<{n}I", *[int(s["zip"]) if str(s["zip"]).isdigit() else 0 for s in segs])
    hn = []
    for s in segs:
        for k in ("ll", "lh", "rl", "rh"):
            hn.append(-1 if s[k] is None else s[k])
    out += struct.pack(f"<{4 * n}i", *hn)
    start = [0]
    for v in verts:
        start.append(start[-1] + len(v))
    out += struct.pack(f"<{n + 1}I", *start)
    out += struct.pack(f"<{nv}i", *[p[0] for v in verts for p in v])
    out += struct.pack(f"<{nv}i", *[p[1] for v in verts for p in v])
    ne = len(edges)
    out += struct.pack(f"<{ne}I", *[e[0] for e in edges])
    out += struct.pack(f"<{ne}I", *[e[1] for e in edges])
    out += struct.pack(f"<{ne}I", *[e[2] for e in edges])
    out += bytes(e[3] for e in edges)
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    open(path, "wb").write(out)
    return len(out)


if __name__ == "__main__":
    sys.exit(main())
