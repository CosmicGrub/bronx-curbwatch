# Team R: release engineering runbook

Owner: Team R (release engineering). Files here: `build_release.sh`, `verify_build.sh`, `apk_inspect.py`, `negative_signing_test.sh`,
`package.sh`. Team R never edits feature code, never commits, never pushes, never prints or copies the keystore or its passwords.

## 1. How an iteration is handed over
1. Feature teams finish, Team H re-runs `tools/verify_all.sh` and countersigns every changed domain on the board
   (`H-SIGNED <team> <date> <evidence>`).
2. Team F finalises `docs/CHANGELOG.md` (top entry names the version, no "Unreleased") and bumps nothing else; the lead (or X-E) bumps
   `mobile/pubspec.yaml` to `version: X.Y.Z+N` (N strictly greater than the last released build).
3. The lead posts on the board: `[RELEASE-REQUEST vX.Y.Z]` (build number N, and any `CURBWATCH_API` / `CURBWATCH_MANIFEST_PUBKEY` to bake in).
4. Team R runs the real release (section 3), hands back `/home/claude/out/` files and `BUILD_REPORT-X.Y.Z.md/.pdf`.
5. Failures are posted as `[R -> owner] file:line, exact error excerpt, suggested fix`. The owning team (or the matching X expert) fixes;
   Team R re-runs. Team R only fixes `tools/release/*` and clearly build-infrastructure files (Gradle properties, version catalogs,
   proguard syntax), always with a board note.
6. Pre-flights (`--preflight`) may run at any time to surface compile/R8/manifest problems early; their artifacts are labelled PREFLIGHT.

## 2. What each script does
| Script | Purpose |
|---|---|
| `build_release.sh` | Whole pipeline: preconditions, pub get, (gen-l10n), analyze, flutter test, backend pytest, split-per-abi release build, collect, verify, package, report |
| `verify_build.sh` | Read-only verification of built APKs (calls `apk_inspect.py` and `tools/signing/verify_apk.sh`); exit 1 on any FAIL |
| `apk_inspect.py` | Manifest, R8, Dart-entry-point, seed-DB, resource, ELF 16 KB, size checks (no network, never writes to the repo) |
| `negative_signing_test.sh` | Proves the signing guard fails closed, in a scratch copy; `--full` adds a real debug-signed build |
| `package.sh` | One-command packaging of a version (read from pubspec): 3 renamed APKs, R8 mapping, `git archive` source zip (secret-scanned), git bundle, README, MASTERFILE/CHANGELOG PDFs, BUILD_REPORT md+pdf, SHA256SUMS (self-checked) into `<out>/v<ver>/` |

### Preconditions (`build_release.sh`; fatal for a release, warnings for `--preflight`)
- pubspec version+build equal the request; CHANGELOG top `## ` entry names the version
- board has no `BLOCKED <team> <date>` entry without a LATER `H-SIGNED <team>` line (a fix is not accepted until H countersigns)
- `tools/verify_all.sh` full is green (preflight: `--quick` only; analyze/test run as build steps)
- always: `mobile/android/key.properties` complete, keystore exists, **keystore certificate SHA-256 equals `tools/signing/release-cert.sha256`**
  (read with keytool via `-storepass:env`, so the password is never on a command line)
- a real release refuses to overwrite an existing `<out>/v<version>/` release (APKs or SHA256SUMS) or a legacy flat `BronxCurbWatch-<version>-*.apk`
- warnings: dirty tree, empty `CURBWATCH_API`, empty `CURBWATCH_MANIFEST_PUBKEY` (manifest signature verification disabled)

### Verification (`verify_build.sh` + `apk_inspect.py`), per APK
apksigner verify (v2/v3), pinned certificate (`verify_apk.sh`), package id `com.bronxcurbwatch`, versionCode = build + ABI offset
(armeabi-v7a 1000, arm64-v8a 2000, x86 3000, x86_64 4000; universal = build), versionName exact (a `-debugsigned` suffix FAILS), minSdk 26 / targetSdk 36,
native-code ABI, permission list and **diff vs the previous release** (NEW PERMISSION lines; sensitive ones such as ACTIVITY_RECOGNITION,
FOREGROUND_SERVICE*, ACCESS_BACKGROUND_LOCATION are tagged), exported components without intent-filter = FAIL, debuggable/allowBackup/cleartext/testOnly flags,
R8 `mapping.txt` present, the four reflective classes (`ActivityTransitionReceiver`, `ActivityBootReceiver`, WorkManager `BackgroundWorker`,
`SystemForegroundService`) present and **unrenamed** in dex, every manifest component resolves to a class in dex, Dart entry point
`plateWatchCallbackDispatcher` present in `libapp.so` (it is Dart: R8 and `mapping.txt` cannot contain it), `bundledSeedRevision` compiled in,
seed DB identical to `mobile/assets/db/bronx_curbs_seed.db` with tables, row counts, schema_version 3, integrity_check,
kept resources (`ic_stat_parking`, `ic_launcher_vector`; `res/raw/keep.xml` itself is a build-time input and is not packaged),
size vs previous release with a WARN above +15% and the biggest growing entries, `zipalign -c -P 16` (reports honestly if this zipalign lacks `-P`),
ELF PT_LOAD alignment >= 16 KB for 64-bit libs, test-only classes/packages, dev-looking strings.

## 3. Commands
Pre-flight (any time, writes `*-PREFLIGHT-*` files, never touches a released file):
`tools/release/build_release.sh --preflight --version 0.6.0 --build 6`

Real release (after pubspec bump, CHANGELOG finalised, H countersigns, key.properties present on the machine):
`CURBWATCH_API=https://<host> CURBWATCH_MANIFEST_PUBKEY=<base64 pubkey> tools/release/build_release.sh --clean --version X.Y.Z --build N [--universal]`

Verify an existing APK: `tools/release/verify_build.sh --version X.Y.Z --build N path/to.apk`
Signing guard proof: `tools/release/negative_signing_test.sh` (about 1 min, stubbed tasks) or `--full` (two REAL Gradle runs of a key-less scratch copy:
no credentials must abort; `-PallowDebugSigning=true` must give a `-debugsigned` APK that `verify_apk.sh` and `verify_build.sh` reject; 10+ min, run it with `nohup` in the background; `--full-only` skips the fast probes; Gradle lintVital tasks are disabled in the copy because the sandbox cgroup OOM-killed the JVM in them).
Outputs go to `/home/claude/out/v<ver>/` (preflight: `v<ver>-PREFLIGHT/`), logs in `/home/claude/out/logs/<label>/`:
`bronx-curbwatch-<ver>-{arm64-v8a,armeabi-v7a,x86_64}.apk`, `bronx-curbwatch-<ver>-mapping.txt` (keep it: de-obfuscates crash traces of exactly these APKs),
`bronx-curbwatch-<ver>-source.zip` (`git archive` of committed HEAD + the public gradle-wrapper.jar), `bronx-curbwatch-<ver>.bundle`, `MASTERFILE.pdf`, `CHANGELOG.pdf`,
`BUILD_REPORT-<ver>.md/.pdf`, `README.txt`, `SHA256SUMS.txt`.

**v0.7.0 is one command** after the pubspec bump, CHANGELOG, H countersigns and `key.properties` are in place:
`tools/release/build_release.sh --clean` (version/build default to `mobile/pubspec.yaml`; builds, verifies, packages).
To package already-built APKs without rebuilding: `tools/release/package.sh` (version from pubspec; verifies the APKs itself, refuses stale or
debug-signed ones, exits 1 on any problem). The source zip contains the COMMITTED tree only: commit first (`tools/release_git.sh`), or the report
and README say how many uncommitted paths are missing from it.
Older releases: v0.6.0 was packaged by hand before this layout existed (same file names except the bundle is `bronx-curbwatch.bundle`); its mapping
was added afterwards. A previous release is found for the permission/size diff in `<out>/BronxCurbWatch-*.apk` (legacy) or `<out>/v*/bronx-curbwatch-*.apk`.
Sandbox only: Gradle uses `~/.gradle/init.d/mirror.gradle` (Maven mirror). It is not part of the repo; never commit it.

## 4. Troubleshooting (known issues)
- **Release signing is not configured (GradleException):** `key.properties` missing/incomplete or the `.jks` path wrong. Provide the file or the four
  `CURBWATCH_KEYSTORE_*` variables. `-PallowDebugSigning=true` gives a throwaway `-debugsigned` build that every check here FAILS on purpose.
- **Fingerprint mismatch:** wrong keystore, or a key rotation that was not recorded in `tools/signing/release-cert.sha256`. Installed apps cannot update across keys.
- **Missing class in dex / renamed class (R8):** a reflective or manifest class was shrunk. Add a narrow `-keep` for it in `mobile/android/app/proguard-rules.pro`
  (owner: B/G); do not use blanket `-dontshrink`. Check `build/app/outputs/mapping/release/{mapping,seeds,usage}.txt`.
- **`plateWatchCallbackDispatcher` absent from libapp.so:** the Dart function lost `@pragma('vm:entry-point')` (owner: B). R8 is not involved.
- **Manifest merger failure (workmanager, play-services-location, car app):** read `build/app/outputs/logs/manifest-merger-release-report.txt`; typical fix is a
  `tools:node`/`tools:replace` entry in `AndroidManifest.xml` or aligning the dependency version (owner: B/X-B).
- **Duplicate class / dependency resolution errors:** check `mobile/android/app/build.gradle` dependencies against the plugin's transitive versions
  (`./gradlew :app:dependencies --configuration releaseRuntimeClasspath`); in the sandbox also confirm the Maven mirror init script is present.
- **Kotlin/AGP/Gradle mismatch:** versions are pinned in `settings.gradle` (AGP 9.3.1, Kotlin 2.4.20) and `gradle-wrapper.properties` (Gradle 9.5.0). Flutter's tool may print
  migration warnings; do not bump one alone.
- **Gradle wrapper missing:** `gradle-wrapper.jar` is git-ignored; `flutter build apk` restores it. `package.sh` ships it inside the project zip.
- **versionCode did not increase:** Flutter adds the ABI offset; the build number must be larger than the last release's number (0.5.0 shipped build 5, arm64 versionCode 2005).
- **Size warning > +15%:** see the "biggest growth by entry" line; usual causes are a bigger seed DB, a new native library, or R8 shrinking disabled.
- **16 KB alignment FAIL:** a native library from a dependency is built for 4 KB pages; upgrade that dependency (Play requires 16 KB support for targetSdk 35+).
- **Stale outputs:** the build step deletes old `app-*-release.apk` and the mapping directory before building, so an old APK can never be mistaken for the new one.
- **Tree mid-edit by other teams:** wait about 3 minutes and re-run once; if it still fails, post `[R -> owner]` with the excerpt.
- **Not verifiable here:** device install, runtime behaviour, Android Auto, any backend; the report states this every time.

## 5. What the pipeline verifies, and what it cannot
**Verified mechanically (a FAIL line stops the release; WARN lines are listed in BUILD_REPORT):**
- Signature: `apksigner verify` (v2/v3, single signer) and equality of the signer certificate with `tools/signing/release-cert.sha256`; the keystore fingerprint
  is checked against the same pin BEFORE building. Debug-signed or tampered APKs are rejected (`negative_signing_test.sh`, `tools/signing/selftest.sh`).
- Identity: package id, versionCode (= build + ABI offset), exact versionName, minSdk/targetSdk, single native ABI per split.
- Manifest hygiene: debuggable/testOnly/allowBackup/cleartext, exported components without intent-filter, every manifest component present in dex,
  permission list and a diff against the previous release (new permissions are WARN; ACTIVITY_RECOGNITION, FOREGROUND_SERVICE*, background location etc. are tagged).
- R8: `mapping.txt` exists, its `pg_map_id` equals the id embedded in the APK's dex (so the saved mapping really belongs to these APKs, not an older R8 run),
  the reflective classes are kept unrenamed, test-only classes are absent. Dart entry point `plateWatchCallbackDispatcher` is present in `libapp.so`.
- Content: seed DB byte-identical to the repo asset with tables, row counts, schema_version and `integrity_check`; kept resources; launcher icons.
- 16 KB pages: `zipalign -c -P 16` (stored `.so` files zip-aligned) AND ELF `PT_LOAD p_align >= 16 KB` for the 64-bit libs. Both are structural checks.
- Size: delta per ABI against the previous release (WARN above +15%).
- Packaging: source zip and bundle exist and are verified; the zip is scanned for key files, JKS magic, private keys and the actual keystore password values;
  SHA256SUMS passes `sha256sum -c`.
- Preconditions of `build_release.sh`: pubspec/CHANGELOG match the version, no open BLOCKED on the board, `verify_all.sh` green, analyze, Flutter and backend tests.

**Not verifiable by this pipeline (the report prints this every time):**
- Installing or launching on any device or emulator; runtime behaviour (motion detection, WorkManager plate-watch, notifications, Android Auto, TalkBack, TTS, haptics).
  `PT_LOAD`/zipalign prove layout, not that the app runs on a 16 KB-page device.
- Whether R8 broke something reached only by reflection beyond the four classes listed; missing `-keep` rules for other plugins show up only at runtime.
- Whether the release key is safe: the keystore is sandbox-generated, has no backup/escrow check, and a lost key means installed users cannot update.
- Reproducibility: two builds are not guaranteed to be byte-identical (APK timestamps, signing, toolchain drift); only the recorded commands and tool versions are reproducible.
- Play Console requirements (AAB, Play App Signing, data-safety form, permission declarations); iOS (never built); any backend (none deployed); `CURBWATCH_*` defines are reported as set/unset only.
- A dirty tree: the build uses the working tree, the source zip/bundle only the committed state; the report prints the fingerprint and dirty-path count.
- Fail-closed signing is proven for the Gradle guard in a COPY of the project; the real project is not rebuilt without credentials.
