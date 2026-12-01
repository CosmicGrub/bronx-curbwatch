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
| `package.sh` | Project zip (secret-scanned), git bundle, SHA256SUMS, BUILD_REPORT md+pdf |

### Preconditions (`build_release.sh`; fatal for a release, warnings for `--preflight`)
- pubspec version+build equal the request; CHANGELOG top `## ` entry names the version
- board has no `BLOCKED <team> <date>` entry without a LATER `H-SIGNED <team>` line (a fix is not accepted until H countersigns)
- `tools/verify_all.sh` full is green (preflight: `--quick` only; analyze/test run as build steps)
- always: `mobile/android/key.properties` complete, keystore exists, **keystore certificate SHA-256 equals `tools/signing/release-cert.sha256`**
  (read with keytool via `-storepass:env`, so the password is never on a command line)
- a real release refuses to overwrite an existing `BronxCurbWatch-<version>-*.apk`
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
Signing guard proof: `tools/release/negative_signing_test.sh` (about 1 min) or `--full` (about 6 min more).
Outputs go to `/home/claude/out/`: `BronxCurbWatch-<ver>-<abi>.apk`, `-mapping.txt` (keep it: needed to de-obfuscate crash traces),
`bronx-curbwatch-project.zip`, `bronx-curbwatch.bundle`, `SHA256SUMS.txt`, `BUILD_REPORT-<ver>.md/.pdf`, logs in `logs/<ver>/`.
Plain-named files from an older release are moved to `out/previous/`, never deleted.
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
