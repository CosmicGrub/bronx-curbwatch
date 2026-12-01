#!/usr/bin/env python3
"""Deep APK inspection used by verify_build.sh (Team R). Read-only: never writes into the repo or the APK.
Prints one result per line, prefixed PASS / WARN / FAIL / INFO. Exit code is always 0; the caller counts FAIL lines.
Usage: python3 -I apk_inspect.py --apk A.apk --abi arm64-v8a --repo /path/repo [--prev-apk P.apk] [--mapping-dir D]
"""
import argparse, hashlib, os, re, sqlite3, subprocess, sys, tempfile, zipfile
import xml.etree.ElementTree as ET

ANDROID = "{http://schemas.android.com/apk/res/android}"
SDK = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT") or "/opt/android/sdk"
APKANALYZER = os.path.join(SDK, "cmdline-tools", "latest", "bin", "apkanalyzer")

# Permissions whose arrival deserves an explicit callout in the report (user-visible or policy-sensitive).
SENSITIVE = ("ACTIVITY_RECOGNITION", "FOREGROUND_SERVICE", "ACCESS_BACKGROUND_LOCATION", "SCHEDULE_EXACT_ALARM",
             "USE_EXACT_ALARM", "READ_PHONE", "RECORD_AUDIO", "READ_CONTACTS", "SYSTEM_ALERT_WINDOW",
             "REQUEST_IGNORE_BATTERY_OPTIMIZATIONS", "POST_NOTIFICATIONS", "CAMERA", "BLUETOOTH_SCAN",
             "READ_MEDIA", "READ_EXTERNAL_STORAGE", "WRITE_EXTERNAL_STORAGE", "MANAGE_EXTERNAL_STORAGE")

# Classes that must exist unrenamed in a release build (reflective / manifest / WorkManager-by-name lookups).
MUST_KEEP = [
    "com.bronxcurbwatch.ActivityTransitionReceiver",
    "com.bronxcurbwatch.ActivityBootReceiver",
    "dev.fluttercommunity.workmanager.BackgroundWorker",
    "androidx.work.impl.foreground.SystemForegroundService",
]
# Dart entry points resolved BY NAME at runtime through PluginUtilities.getCallbackHandle (strings in libapp.so).
DART_ENTRY_POINTS = [b"plateWatchCallbackDispatcher"]
DART_ENTRY_LIBS = [b"core/sync/plate_watch.dart"]

# Strings that must never ship. FAIL list: test frameworks. WARN list: dev endpoints that might be intended.
TEST_ONLY_DEX = [b"Landroidx/test/", b"Lorg/junit/", b"Lio/flutter/plugins/integration_test", b"Lorg/mockito/",
                 b"Lcom/google/android/apps/common/testing/"]
TEST_ONLY_DART = [b"package:flutter_test/", b"package:integration_test/", b"package:mockito/", b"package:test_api/"]
DEV_HOST_WARN = [b"10.0.2.2", b"localhost:", b"127.0.0.1", b"example.com", b"ngrok"]


def out(level, msg):
    print(f"{level:4}  {msg}")


def run(cmd):
    r = subprocess.run(cmd, capture_output=True, text=True)
    return r.returncode, r.stdout, r.stderr


def manifest_xml(apk):
    rc, so, se = run([APKANALYZER, "manifest", "print", apk])
    if rc != 0 or "<manifest" not in so:
        return None
    return ET.fromstring(so[so.index("<manifest"):])


def perms(root):
    res = {}
    for e in root.findall("uses-permission") + root.findall("uses-permission-sdk-23"):
        n = e.get(ANDROID + "name")
        extra = []
        if e.get(ANDROID + "maxSdkVersion"):
            extra.append("maxSdk=" + e.get(ANDROID + "maxSdkVersion"))
        if e.get(ANDROID + "usesPermissionFlags"):
            extra.append("flags=" + e.get(ANDROID + "usesPermissionFlags"))
        res[n] = " ".join(extra)
    return res


def components(root):
    app = root.find("application")
    pkg = root.get("package")
    comps = []
    if app is None:
        return comps
    for kind in ("activity", "activity-alias", "service", "receiver", "provider"):
        for e in app.findall(kind):
            name = e.get(ANDROID + "name") or ""
            if name.startswith("."):
                name = pkg + name
            elif name and "." not in name:
                name = pkg + "." + name
            comps.append(dict(kind=kind, name=name, exported=e.get(ANDROID + "exported"),
                              filters=[f for f in e.findall("intent-filter")],
                              permission=e.get(ANDROID + "permission"),
                              target=e.get(ANDROID + "targetActivity"), el=e))
    return comps


def filter_actions(c):
    acts = []
    for f in c["filters"]:
        for a in f.findall("action"):
            acts.append(a.get(ANDROID + "name"))
    return acts


def check_manifest(apk, abi, prev_apk, prev_manifest_apk=None):
    root = manifest_xml(apk)
    if root is None:
        out("FAIL", f"[{abi}] apkanalyzer could not print the merged manifest")
        return None
    app = root.find("application")
    # --- application flags
    dbg = app.get(ANDROID + "debuggable")
    out("FAIL" if dbg == "true" else "PASS", f"[{abi}] debuggable={dbg or 'absent (false)'}")
    ab = app.get(ANDROID + "allowBackup")
    out("PASS" if ab == "false" else "FAIL", f"[{abi}] allowBackup={ab or 'absent (defaults to TRUE)'} (policy: false)")
    ct = app.get(ANDROID + "usesCleartextTraffic")
    nsc = app.get(ANDROID + "networkSecurityConfig")
    if ct == "true":
        out("FAIL", f"[{abi}] usesCleartextTraffic=true (cleartext HTTP allowed): confirm intent with owner")
    else:
        out("PASS", f"[{abi}] usesCleartextTraffic={ct or 'absent (false on targetSdk>=28)'}"
                    + (f"; networkSecurityConfig={nsc} (inspect it)" if nsc else ""))
    if app.get(ANDROID + "testOnly") == "true":
        out("FAIL", f"[{abi}] application is testOnly=true (cannot be installed normally / not a release)")
    else:
        out("PASS", f"[{abi}] testOnly not set")
    # --- exported components
    comps = components(root)
    bad = 0
    for c in comps:
        if c["exported"] == "true":
            acts = filter_actions(c)
            if c["kind"] == "provider":
                out("WARN", f"[{abi}] exported provider {c['name']} (verify it is intended)")
            elif not c["filters"] and (c["permission"] or "").startswith("android.permission.BIND_"):
                out("INFO", f"[{abi}] exported {c['kind']} {c['name']} has no intent-filter but is protected by {c['permission']} "
                            f"(system-only bind permission: justified, standard WorkManager/JobScheduler pattern)")
            elif not c["filters"]:
                bad += 1
                out("FAIL", f"[{abi}] exported=true WITHOUT any intent-filter: {c['kind']} {c['name']} (no justification; "
                            f"set exported=false or add a permission)")
            else:
                prot = f", permission={c['permission']}" if c["permission"] else ", NO android:permission"
                lvl = "INFO"
                if c["kind"] in ("service", "receiver") and not c["permission"] and \
                        not any(a in ("android.intent.action.BOOT_COMPLETED", "android.intent.action.MY_PACKAGE_REPLACED",
                                      "androidx.car.app.CarAppService") for a in acts):
                    lvl = "WARN"
                out(lvl, f"[{abi}] exported {c['kind']} {c['name']} actions={','.join(a for a in acts if a)}{prot}")
    if not bad:
        out("PASS", f"[{abi}] no exported component lacks an intent-filter ({sum(1 for c in comps if c['exported']=='true')} exported of {len(comps)})")
    # components without explicit exported on targetSdk >= 31 would fail install; merged manifest always has it
    missing = [c["name"] for c in comps if c["exported"] is None and c["filters"]]
    if missing:
        out("FAIL", f"[{abi}] intent-filter components without android:exported: {', '.join(missing)}")
    # --- permissions
    cur = perms(root)
    out("INFO", f"[{abi}] {len(cur)} permissions: " + ", ".join(sorted(p.replace('android.permission.', '') + (f'({v})' if v else '') for p, v in cur.items())))
    if prev_apk or prev_manifest_apk:
        proot = manifest_xml(prev_apk or prev_manifest_apk)
        if proot is None:
            out("WARN", f"[{abi}] could not read previous manifest; permission diff skipped")
        else:
            prm = perms(proot)
            new = sorted(set(cur) - set(prm))
            gone = sorted(set(prm) - set(cur))
            changed = sorted(p for p in set(cur) & set(prm) if cur[p] != prm[p])
            for p in new:
                sens = any(s in p for s in SENSITIVE)
                out("WARN", f"[{abi}] NEW PERMISSION vs previous release: {p} {cur[p]}" + ("  <-- SENSITIVE: needs store declaration / user-facing rationale" if sens else ""))
            for p in gone:
                out("INFO", f"[{abi}] permission removed vs previous: {p}")
            for p in changed:
                out("INFO", f"[{abi}] permission attributes changed: {p}: '{prm[p]}' -> '{cur[p]}'")
            if not new:
                out("PASS", f"[{abi}] no new permissions vs previous release")
            pcomps = {(c["kind"], c["name"]) for c in components(proot)}
            ncomps = sorted(f"{c['kind']} {c['name']}" for c in comps if (c["kind"], c["name"]) not in pcomps)
            if ncomps:
                out("INFO", f"[{abi}] components new vs previous ({len(ncomps)}): " + "; ".join(ncomps))
    else:
        out("WARN", f"[{abi}] no previous release APK found: permission diff skipped")
    return root, comps


def read_dex(z):
    blobs = []
    for n in z.namelist():
        if re.fullmatch(r"classes\d*\.dex", n):
            blobs.append(z.read(n))
    return blobs


def parse_mapping(path):
    m = {}
    with open(path, errors="replace") as f:
        for line in f:
            if line.startswith("#") or line.startswith(" ") or "->" not in line:
                continue
            a, b = line.rstrip("\n").split(" -> ")
            m[a.strip()] = b.rstrip(":").strip()
    return m


def check_r8(z, abi, comps, mapping_dir):
    dex = read_dex(z)
    out("INFO", f"[{abi}] {len(dex)} dex files, {sum(len(d) for d in dex)} bytes")
    mp = os.path.join(mapping_dir, "mapping.txt") if mapping_dir else None
    mapping = None
    if mp and os.path.isfile(mp) and os.path.getsize(mp) > 0:
        mapping = parse_mapping(mp)
        out("PASS", f"[{abi}] R8 mapping.txt present ({os.path.getsize(mp)} bytes, {len(mapping)} classes) at {mp}")
        # the mapping must belong to THIS APK, not a stale earlier R8 run: R8 writes pg_map_id into both files
        mid = None
        with open(mp, errors="replace") as f:
            for line in f:
                if not line.startswith("#"):
                    break
                m = re.match(r"# pg_map_id: ([0-9a-f]+)", line)
                if m:
                    mid = m.group(1); break
        if not mid:
            out("WARN", f"[{abi}] mapping.txt has no pg_map_id header: cannot prove it matches this APK")
        elif any(('"pg-map-id":"%s"' % mid).encode() in d for d in dex):
            out("PASS", f"[{abi}] mapping.txt pg_map_id {mid[:12]}... equals the id embedded in this APK's dex (mapping belongs to this build)")
        else:
            out("FAIL", f"[{abi}] mapping.txt pg_map_id {mid[:12]}... NOT found in this APK's dex: stale/other-build mapping, crash traces would deobfuscate wrongly")
    else:
        out("FAIL", f"[{abi}] R8 mapping.txt missing/empty in {mapping_dir} (minifyEnabled must be on; crashes cannot be deobfuscated)")
    for cls in MUST_KEEP:
        desc = b"L" + cls.replace(".", "/").encode() + b";"
        in_dex = any(desc in d for d in dex)
        mapped = mapping.get(cls) if mapping is not None else None
        if in_dex and (mapped is None or mapped == cls):
            out("PASS", f"[{abi}] kept and unrenamed: {cls}" + (" (mapping: identity)" if mapped == cls else ""))
        elif in_dex:
            out("FAIL", f"[{abi}] {cls} is in dex but RENAMED to {mapped}: reflective lookups by name will break")
        else:
            where = f"mapping says -> {mapped}" if mapped else "absent from mapping.txt too (removed by R8)"
            out("FAIL", f"[{abi}] {cls} missing from dex ({where})")
    # every manifest component must be in dex
    lost = []
    for c in comps or []:
        if c["kind"] == "activity-alias" or c["name"].startswith("com.google.android.gms.metadata."):
            continue  # alias has no class; gms ModuleDependencies is a metadata-only marker service with no class
        desc = b"L" + c["name"].replace(".", "/").encode() + b";"
        if not any(desc in d for d in dex):
            lost.append(c["name"] + (f" (renamed to {mapping.get(c['name'])})" if mapping and mapping.get(c['name']) else ""))
    if lost:
        out("FAIL", f"[{abi}] manifest components not found in dex: {', '.join(lost)}")
    else:
        out("PASS", f"[{abi}] all {sum(1 for c in (comps or []) if c['kind']!='activity-alias')} manifest components resolve to classes in dex")
    for pat in TEST_ONLY_DEX:
        if any(pat in d for d in dex):
            out("FAIL", f"[{abi}] test-only classes in dex: {pat.decode()}")
    return dex


def check_libapp(z, abi, repo):
    name = f"lib/{abi}/libapp.so"
    if name not in z.namelist():
        out("WARN", f"[{abi}] {name} not found (universal or non-Flutter AOT?); Dart string checks skipped")
        return
    so = z.read(name)
    for ep in DART_ENTRY_POINTS:
        if ep in so:
            out("PASS", f"[{abi}] Dart entry point '{ep.decode()}' present in libapp.so (not tree-shaken; resolved by name at runtime)")
        else:
            out("FAIL", f"[{abi}] Dart entry point '{ep.decode()}' NOT in libapp.so: check @pragma('vm:entry-point'); WorkManager/ "
                        f"notifications callbacks would fail at runtime. (R8 cannot touch Dart; mapping.txt never lists it)")
    for lib in DART_ENTRY_LIBS:
        if lib not in so:
            out("WARN", f"[{abi}] library path '{lib.decode()}' not found in libapp.so strings")
    for pat in TEST_ONLY_DART:
        if pat in so:
            out("FAIL", f"[{abi}] test-only Dart package linked into libapp.so: {pat.decode()}")
    hits = [p.decode() for p in DEV_HOST_WARN if p in so]
    if hits:
        out("WARN", f"[{abi}] dev-looking strings in libapp.so (may be legitimate defaults): {', '.join(hits)}")
    # bundledSeedRevision
    src = os.path.join(repo, "mobile/lib/core/storage/local_curb_db.dart")
    rev = None
    if os.path.isfile(src):
        mm = re.search(r"bundledSeedRevision\s*=\s*'([^']+)'", open(src).read())
        rev = mm.group(1) if mm else None
    if not rev:
        out("FAIL", f"[{abi}] could not read bundledSeedRevision from local_curb_db.dart")
    elif rev.encode() in so:
        out("PASS", f"[{abi}] bundledSeedRevision '{rev}' compiled into libapp.so")
    else:
        out("FAIL", f"[{abi}] bundledSeedRevision '{rev}' not found in libapp.so (stale AOT build?)")
    return rev


def check_seed_db(z, abi, repo):
    name = "assets/flutter_assets/assets/db/bronx_curbs_seed.db"
    if name not in z.namelist():
        out("FAIL", f"[{abi}] {name} missing from APK")
        return
    data = z.read(name)
    sha = hashlib.sha256(data).hexdigest()
    repo_db = os.path.join(repo, "mobile/assets/db/bronx_curbs_seed.db")
    if os.path.isfile(repo_db):
        rsha = hashlib.sha256(open(repo_db, "rb").read()).hexdigest()
        out("PASS" if rsha == sha else "FAIL",
            f"[{abi}] seed DB in APK {'==' if rsha == sha else '!='} repo asset (sha256 {sha[:16]}..., {len(data)} bytes)")
    with tempfile.TemporaryDirectory() as t:
        p = os.path.join(t, "seed.db")
        open(p, "wb").write(data)
        try:
            c = sqlite3.connect(f"file:{p}?mode=ro", uri=True)
            tables = {r[0] for r in c.execute("select name from sqlite_master where type='table'")}
            need = {"curb_segments", "sign_rules", "ticket_risk", "street_risk", "meta", "hydrants", "meter_zones"}
            miss = sorted(need - tables)
            out("FAIL" if miss else "PASS", f"[{abi}] seed DB tables: {'MISSING ' + ', '.join(miss) if miss else 'all required present'} ({len(tables)} tables)")
            counts = {t_: c.execute(f"select count(*) from {t_}").fetchone()[0] for t_ in ("curb_segments", "sign_rules", "ticket_risk", "street_risk") if t_ in tables}
            empty = [k for k, v in counts.items() if v == 0]
            out("FAIL" if empty else "PASS", f"[{abi}] seed DB row counts {counts}" + (f"; EMPTY: {empty}" if empty else ""))
            meta = dict(c.execute("select key, value from meta").fetchall()) if "meta" in tables else {}
            sv = meta.get("schema_version")
            out("PASS" if sv == "3" else "FAIL", f"[{abi}] seed meta schema_version={sv} (expected 3), ticket_risk_window={meta.get('ticket_risk_window')}, built_at={meta.get('built_at')}")
            ic = c.execute("pragma integrity_check").fetchone()[0]
            out("PASS" if ic == "ok" else "FAIL", f"[{abi}] seed DB integrity_check={ic}")
            c.close()
        except Exception as e:  # noqa
            out("FAIL", f"[{abi}] seed DB unreadable: {type(e).__name__}")


def check_resources(apk, abi):
    aapt2 = os.path.join(SDK, "build-tools")
    bts = sorted(os.listdir(aapt2), key=lambda s: [int(x) for x in re.findall(r"\d+", s)])
    exe = os.path.join(aapt2, bts[-1], "aapt2")
    rc, so, se = run([exe, "dump", "resources", apk])
    names = so
    for r in ("drawable/ic_launcher_vector", "drawable/ic_stat_parking"):
        out("PASS" if r in names else "FAIL", f"[{abi}] resource kept by res/raw/keep.xml present in resources table: {r}")
    out("PASS" if re.search(r"mipmap/\w*launcher", names) or "mipmap/" in names else "FAIL", f"[{abi}] mipmap launcher icons present")
    z = zipfile.ZipFile(apk)
    raw = [n for n in z.namelist() if n.endswith("keep.xml")]
    out("INFO", f"[{abi}] note: res/raw/keep.xml itself is a build-time input; it is not packaged ({'found ' + str(raw) if raw else 'absent from APK, as expected'}). "
                f"The check above verifies what it protects.")


def check_elf_16k(z, abi):
    """16 KB page-size readiness: every PT_LOAD segment of each 64-bit .so must have p_align >= 0x4000.
    (zipalign -P 16 only proves the .so files are stored 16 KB aligned inside the zip; this proves the ELF itself.)"""
    import struct
    if abi not in ("arm64-v8a", "x86_64"):
        out("INFO", f"[{abi}] ELF 16 KB segment alignment not applicable to 32-bit ABIs")
        return
    bad, n = [], 0
    for name in z.namelist():
        if not (name.startswith(f"lib/{abi}/") and name.endswith(".so")):
            continue
        d = z.read(name)
        if d[:4] != b"\x7fELF" or d[4] != 2:
            continue
        n += 1
        phoff, = struct.unpack_from("<Q", d, 0x20)
        phentsize, phnum = struct.unpack_from("<HH", d, 0x36)
        for i in range(phnum):
            o = phoff + i * phentsize
            ptype, = struct.unpack_from("<I", d, o)
            align, = struct.unpack_from("<Q", d, o + 48)
            if ptype == 1 and align < 0x4000:
                bad.append(f"{os.path.basename(name)}(align={align:#x})")
                break
    if bad:
        out("FAIL", f"[{abi}] ELF LOAD segments not 16 KB aligned in {len(bad)} of {n} libs: {', '.join(bad[:8])} "
                    f"(blocks Android 15+ 16 KB devices / Play policy for targetSdk 35+)")
    else:
        out("PASS", f"[{abi}] all {n} native libs have PT_LOAD p_align >= 16 KB")


def sizes(apk, abi, prev_apk):
    cur = os.path.getsize(apk)
    if not prev_apk:
        out("INFO", f"[{abi}] size {cur} bytes ({cur/1048576:.1f} MiB); no previous APK for a delta")
        return
    prv = os.path.getsize(prev_apk)
    d = cur - prv
    pct = 100.0 * d / prv if prv else 0.0
    lvl = "WARN" if pct > 15.0 else "PASS"
    out(lvl, f"[{abi}] size {cur/1048576:.1f} MiB vs previous {prv/1048576:.1f} MiB ({os.path.basename(prev_apk)}): {d/1048576:+.2f} MiB ({pct:+.1f}%)"
             + ("  <-- above the +15% budget" if pct > 15.0 else ""))
    zc, zp = zipfile.ZipFile(apk), zipfile.ZipFile(prev_apk)
    sc = {i.filename: i.compress_size for i in zc.infolist()}
    sp = {i.filename: i.compress_size for i in zp.infolist()}
    grow = sorted(((sc.get(k, 0) - sp.get(k, 0), k) for k in set(sc) | set(sp)), reverse=True)[:5]
    out("INFO", f"[{abi}] biggest growth by entry (compressed): " + "; ".join(f"{k} {v/1024:+.0f} KiB" for v, k in grow if v))
    big = sorted(((i.compress_size, i.filename) for i in zc.infolist()), reverse=True)[:4]
    out("INFO", f"[{abi}] largest entries now: " + "; ".join(f"{k} {v/1048576:.1f} MiB" for v, k in big))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--apk", required=True)
    ap.add_argument("--abi", required=True)
    ap.add_argument("--repo", required=True)
    ap.add_argument("--prev-apk")
    ap.add_argument("--prev-manifest-apk", help="previous release of ANOTHER ABI: the manifest is identical across ABIs, so it serves the permission diff")
    ap.add_argument("--mapping-dir")
    a = ap.parse_args()
    abi = a.abi
    z = zipfile.ZipFile(a.apk)
    res = check_manifest(a.apk, abi, a.prev_apk, a.prev_manifest_apk)
    comps = res[1] if res else None
    check_r8(z, abi, comps, a.mapping_dir)
    check_libapp(z, abi, a.repo)
    check_seed_db(z, abi, a.repo)
    check_resources(a.apk, abi)
    check_elf_16k(z, abi)
    sizes(a.apk, abi, a.prev_apk)


if __name__ == "__main__":
    main()
