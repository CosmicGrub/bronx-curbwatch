# Backend security follow-ups (hand-off to the mobile engineer and ops)

Written 2026-12-02 alongside the backend fixes for research/SECURITY_PLAN.md findings 1, 4, 5, 6, 12, 13, 15, 16, 17.
The backend now signs and fails closed on its side; manifest/overrides **verification happens only in the app**, so the
items below are changes to make in `mobile/` (not edited by the backend pass). Paths are relative to the repo root.

## A. Fail-closed signature verification (finding 1)  -- mobile patch plan

Problem: `ManifestVerifier.verify()` in `mobile/lib/core/sync/manifest_signature.dart` is a no-op when no key is pinned
(`if (!enabled) { ...return; }`), and `FreshnessGuard.check()` in `mobile/lib/core/sync/freshness_guard.dart` returns
immediately when `!enabled`. A release build without `--dart-define=CURBWATCH_MANIFEST_PUBKEY` therefore accepts a swapped
manifest/pack and forged "no suspensions today" overrides.

1. `manifest_signature.dart`, `ManifestVerifier.verify`: add `static const bool allowUnsigned = bool.fromEnvironment('CURBWATCH_ALLOW_UNSIGNED_DEV')`
   (never set in release). Replace the `!enabled` branch with: `if (!enabled) { if (kReleaseMode || !allowUnsigned) throw ManifestSignatureException('no pinned signing key'); return; }`.
2. `freshness_guard.dart`, `check()`: remove the `if (!enabled) return` shortcut under the same condition (release always runs `_check`).
3. `CurbWatchApi.fetchManifest()` / the overrides fetch (`curbwatch_api.dart` ~line 225-240) already call `_fresh.check(...)`;
   no change, but make the overrides fallback on `ManifestSignatureException` show "rule overrides unavailable" and use the
   last verified cached document, never the unsigned one.
4. Release build gate (CI, `.github/workflows/build.yml` or `tools/verify_all.sh`): fail the release APK/AAB job when the
   `CURBWATCH_MANIFEST_PUBKEY` define is empty or not 32 base64 bytes.
5. Tests: unsigned manifest rejected when no key is pinned in release mode; unsigned accepted only with the dev define;
   existing vectors in `mobile/test/fixtures/manifest_vectors.json` still pass.
Server side this is already enforced: production start is refused without `CURBWATCH_MANIFEST_SIGNING_KEY`
(override `CURBWATCH_ALLOW_UNSIGNED=1`, logged), and the key is sign/verify self-checked at startup.

## B. Install token for reports (findings 4, 5)  -- BREAKING for the current app

`POST /v1/reports` now needs header `X-Install-Token`. Patch plan:
1. `mobile/lib/core/session/community_reports_service.dart`: after `installId()`, call `POST /v1/installs` with
   `{"install_id": <id>}` once (store the returned `token` next to `install_id` via `db.setSetting('install_token', ...)`).
   Add `attestation` (Play Integrity token / App Attest assertion) to that body when the platform verifier is added.
2. `mobile/lib/core/sync/curbwatch_api.dart`, `postReport` (~line 333): add `'X-Install-Token': token` to the headers; treat a 401 as
   "re-register once, retry once", then give up (no retry loops). 503 = server not configured: show the existing generic failure.
3. Rotate the reporter id daily (plan section 4 step 2): derive `reporter = base64url(HMAC(installSecret, utcDay))[0:32]` and
   register that value; the server never links days. Keep `installSecret` in the keystore.
4. Segment ids must come from the installed pack (the server now answers 422 for unknown ids and for pulses too).

## C. Still open on the backend (deferred, with reason)

* Real attestation: `api/report_guard.py::verify_attestation` is a fail-closed placeholder. Needs Play Integrity / App Attest
  server verification (credentials and a Google Cloud project). Until then tokens are not proof of a genuine app; the control is the
  durable per-network daily caps (installs 10/day, reports 100/day, per-install 20/day).
* k-anonymity "from different networks" (plan section 4 step 4) is not implemented; only distinct-reporter k >= 5 on the admin feed.
  The public `GET /v1/reports` still confirms at 3 and returns a `pending` count; raise `REPORT_CONFIRM_AT` and band `pending` before
  any public release of aggregates. No differential-privacy noise yet; no `public_aggregates` table yet.
* Pack download is still unauthenticated by design (the app has no identity). Signed expiring URLs / CDN are deterrence only.
* Rate limits remain per process for the per-minute buckets; the daily caps are durable. Keep one machine/one worker on Fly.
* Hash-pinned `requirements.txt`, Dependabot and `pip-audit` (finding 16) are not done: they need network access and edits to
  `.github/` (outside the backend scope). Add `python backend/scripts/check_dockerfile_pin.py` to the backend CI job.
* The pinned base image digest was read from Docker Hub on 2026-12-02 but the image was not built or pulled here.
* Rotate `CURBWATCH_REPORT_SECRET` by listing `"new,old"`; stored report hashes use the first secret only, so a rotation lets a
  voter re-vote once per segment (dedupe restarts), which is acceptable.

## Done on mobile (2026-12-02)

Nothing below was run on a device or emulator; Dart is covered by unit/widget tests, Kotlin was only compiled, Swift was not
compiled (no Xcode here).

| Item | Status | Where |
|---|---|---|
| A. Fail-closed signatures (finding 1) | Done | `manifest_signature.dart`, `freshness_guard.dart`, `app/build.gradle` |
| B. Install token for reports (findings 4, 5) | Done, except daily reporter rotation (see below) | `curbwatch_api.dart`, `community_reports_service.dart` |
| Wipe must not report success while data remains (findings 7, 8) | Done | `data_wipe.dart`, `privacy_source.dart`, `automotive_bridge.dart`, Kotlin, `CarPlaySceneDelegate.swift` |
| Android FLAG_SECURE (finding 10) | Done for vault, 311 tracker and the plate sheet; iOS snapshot blur open | `secure_screen.dart`, `MainActivity.kt` |
| Obfuscation (finding 11) | Gradle warns and documents the flags; script/CI edit needed (see below) | `app/build.gradle` |
| Background location (finding 14) | Deferred on purpose (see below) | |
| On-device DB encryption (finding 2) | Deferred, plan below | |

### A. What changed
* `ManifestVerifier.verify` throws `ManifestSignatureException('no pinned signing key')` when no key is pinned. The only bypass is
  `--dart-define=CURBWATCH_ALLOW_UNSIGNED_DEV=true`, and `allowsUnsigned` is `!kReleaseMode && flag`, so it is dead code in release.
  `FreshnessGuard` is active unless that dev bypass is on. Unsigned and foreign-signed manifests and overrides are rejected (tests in
  `manifest_signature_test.dart`, `freshness_guard_test.dart`). Existing signed vectors still pass.
* Overrides: on any rejection `SessionController.refreshOverrides` already drops to the statutory calendar and says "Live overrides could
  not be verified". I kept that rather than falling back to the last cached document (step 3 of the plan above): a cached document is
  exactly what a replay would feed the phone, and the statutory calendar is the safe default.
* Release gate (plan step 4) lives in `mobile/android/app/build.gradle`: task `verifyReleaseDartDefines` is a dependency of every
  `package/assemble/bundle*Release` task. It FAILS when `CURBWATCH_API` is set and no `CURBWATCH_MANIFEST_PUBKEY(S)` entry decodes to 32
  bytes. A build without `CURBWATCH_API` (bundled data only) needs no key. Checked with `./gradlew :app:verifyReleaseDartDefines
  -Pdart-defines=...`: empty key fails, `AAAA` fails, a 32-byte key passes, no API passes.

### B. What changed
* `POST /v1/installs` once per install id. The token is stored in the secure store (Keystore/Keychain) under
  `curbwatch.install_token.v1` as `<install_id>|<token>`, never in SQLite; a token is used only with the id it was issued for.
  `X-Install-Token` is sent on `POST /v1/reports`. 401: re-register once, retry once, then give up (not queued, no loop).
* Offline: transient failures (network, timeout, 5xx incl. 503, cannot register) are queued in the settings table (`report_queue_v1`:
  segment id, kind, minute stamp; max 25, 7 days, deduplicated) and flushed after the next accepted report or a successful overrides
  refresh. 422/other 4xx are dropped; 429 keeps the old `limited` / `slow_down` results. `report()` now returns `'queued'` in the offline
  case; the inspector sheet shows its existing "could not send" text for it (no new strings were added; a "saved, will send later" string
  needs 7 translations).
* "Delete all my data" now deletes the token from the secure store too, and the queue goes with the settings rows.

### Deferred or not done, with reasons
* **Daily reporter-id rotation (plan B3, finding 5 mobile half).** Not done: it changes server-side vote dedupe (one vote per segment+kind
  per install becomes one per day) and needs a registration per day (cap 10 per network per day), so it needs a product decision first.
  The server already hashes per segment and floors time to the hour, which covers most of finding 5.
* **Attestation.** The client sends no `attestation` field yet; add it when `verify_attestation` has a real verifier.
* **ACCESS_BACKGROUND_LOCATION (finding 14): kept.** It is never requested at runtime (no `Permission.locationAlways`, geolocator asks
  When-In-Use only), so it can never be granted from inside the app. But it is not provably unused: `BluetoothAclReceiver` and
  `ActivityTransitionReceiver` read `getLastKnownLocation` from a background receiver, which on API 29+ only returns a fix if the user
  has granted "Allow all the time" by hand, and `docs/PRIVACY_POLICY.md` lists background location for the opt-in return-to-car
  features. Removing it silently changes documented behaviour. Decide: (a) remove it and the claim, accept that a Bluetooth-disconnect
  event carries no coordinates while the app is closed; or (b) keep it, add a real in-app request with a rationale screen, and file Play's
  declaration. iOS: `NSLocationAlwaysAndWhenInUseUsageDescription` is kept on purpose, because geolocator's iOS binary references the Always
  API and App Store validation wants the key; there is no `UIBackgroundModes` entry.
* **iOS snapshot blur / file protection** (rest of finding 10 and plan 7): needs Swift in the scene delegate (cover view in
  `sceneWillResignActive`) and `NSFileProtectionComplete` on the user database; not compilable here.
* **Photo fail-closed on keystore failure (finding 9)** was not in this pass.
* **Build script and CI** (`tools/release/build_release.sh`, `.github/workflows/build.yml`) are outside `mobile/` and were not edited.
  Required one-line edits so release builds are obfuscated and the symbols are archived:
  `flutter build apk --release --split-per-abi --obfuscate --split-debug-info=build/symbols ...` (both places), then archive
  `mobile/build/symbols` next to the R8 `mapping.txt` that `package.sh` already ships. Without the flags `verifyReleaseDartDefines` prints a warning.
  Also, CI should pass `--dart-define=CURBWATCH_MANIFEST_PUBKEY` from a repository variable (it already does); with the new Gradle gate an
  empty variable now fails the job when `CURBWATCH_API` is set.

### Finding 2: on-device database encryption -- concrete plan (not built)
Why not now: the repo uses plain `sqflite`; the encrypted option is a different plugin (`sqflite_sqlcipher`) with a data migration, a
second connection opened from the WorkManager isolate (`plate_watch.dart` line ~196), and native libraries that cannot be exercised
without a device. Doing it blind risks losing every user's vault.
1. Scope: encrypt only `curbwatch_user.db` (vault, sessions, profile, settings). The seed pack and transit pack are public data and stay plain.
2. Key: 32 random bytes from `Random.secure()` in the existing `SecretStore` (`curbwatch.db_key.v1`, same Keystore/Keychain wrapper as the
   photo key). The WorkManager isolate reads it from the same store.
3. Swap `package:sqflite` for `sqflite_sqlcipher` in `local_curb_db.dart`, `plate_watch.dart` and `device_profile_repository.dart`
   (same API, `openDatabase(path, password: hexKey)`). Keep `PRAGMA secure_delete=ON` (already set in the wipe).
4. Migration, run once at open: if the file opens without a password it is plaintext, so (a) open it, `ATTACH DATABASE 'user.enc' AS e KEY
   '<hex>'`, `SELECT sqlcipher_export('e')`, `DETACH`; (b) reopen the new file with the key, compare row counts of the four tables and
   `PRAGMA integrity_check`; (c) rename over the old file atomically, keeping `user.db.bak` until the next successful launch; (d) overwrite
   and delete the plaintext copy. Any failure keeps the plaintext file and retries next launch; never delete before verification.
5. Wipe becomes cryptographic: delete the database file and the key, then recreate empty. This also removes the VACUUM step.
6. If the keystore key is lost (OS restore, key invalidation) the database cannot be opened: detect it, tell the user, and start empty
   rather than crash-looping.
7. Native queues (`curbwatch_auto`, `curbwatch_bt`, `curbwatch_motion` on Android; the four `cw.*` keys on iOS) hold coordinates:
   move them to `androidx.security:security-crypto` EncryptedSharedPreferences and to the Keychain (or an `NSFileProtectionComplete` file).
   They already have a 30-minute TTL and are wiped and verified by "Delete all my data".
8. Tests: unit tests with a fake opener for the migration state machine (plaintext, half-migrated, wrong key, lost key); one instrumented
   test on a real device/emulator for the SQLCipher round trip; check APK size (+3 to 4 MB per ABI) and 16 KB page-size support.

## Mobile hardening, second pass (2026-12-02, later the same day)

This section supersedes the "Deferred" entries above for findings 2, 9, 10 (iOS blur), 14 and the finding 5 mobile half. Same caveat as above: nothing here ran on a device or emulator. Dart is covered by unit/widget tests (full `flutter test` green, `flutter analyze` clean),
the debug APK (arm64) was built with Gradle and contains `libsqlcipher.so` (16 KB-aligned, LOAD align 0x4000), Swift was NOT compiled.

| Item | Status |
|---|---|
| Finding 14, background location | Done: `ACCESS_BACKGROUND_LOCATION` removed; both receivers record time only; foreground fix on resume / notification tap |
| Finding 2, DB encryption | Done in code (SQLCipher via `sqflite_sqlcipher` 3.4.1), device round trip NOT run |
| Finding 9, photo fail-closed | Done |
| Finding 10, iOS snapshot blur | Written (`SceneDelegate.swift`), not compiled |
| Finding 5 mobile half, daily reporter id | Design note below, no code, server unchanged |

### Finding 14: what changed and what was lost
* `BluetoothAclReceiver` / `ActivityTransitionReceiver` no longer call `getLastKnownLocation`; the event is `{type|activity, transition, address, timestampMs}`.
  A stereo disconnect posts a high-priority notification (`CarStopNotifier`, 30 min timeout, no coordinates) that opens the app.
* Dart: `SessionController.deferCarStop` stores only an epoch-ms in settings (`pending_car_stop_v1`); `resolvePendingCarStop` runs on resume / after boot with ONE
  foreground fix: cue <= 3 min old pins the spot, 3-30 min only shows the "Park here?" prompt, > 30 min is dropped. `GeolocatorGps.currentFix()` returns null unless the app is `resumed`.
* Lost capability: the position at the instant of disconnect / end of driving; reconnect auto-end of a session and the motion "Park here?" prompt wait until the app is on screen.
  Old queued events that still carry coordinates (written by the previous build) are honoured once.
* Not verified: notification delivery on Android 13+ (POST_NOTIFICATIONS) and OEM battery killers, the cold start from a notification tap; `ForegroundGate` relies on Flutter's lifecycle state at that moment.
* iOS: `NSLocationAlwaysAndWhenInUseUsageDescription` kept (geolocator's binary references the Always API, App Store validation wants the key); its text now says the app only uses location while open.

### Finding 2: database encryption, what was built
* `mobile/lib/core/storage/user_db_crypto.dart` (state machine, no plugin import), `sqlcipher_gateway.dart` (real SQLCipher gateway and `openExistingUserDb` for the WorkManager isolate),
  `LocalCurbDb.open` now asks the migrator for a plan. Key: 32 random bytes as 64 hex chars in the existing `SecretStore` under `curbwatch.db_key.v1`.
* Migration (once, at open): plaintext found -> `ATTACH ... KEY`, `sqlcipher_export`, copy `user_version` -> row count of EVERY table compared plaintext vs encrypted -> `integrity_check`
  -> rename plaintext to `.bak`, encrypted into place -> reopen with the key and compare counts again. Any failure before the end restores the untouched plaintext and the app runs on it;
  retried next launch. The plaintext `.bak` is erased (zero-overwrite + delete) at the next launch that opens the encrypted file; "Delete all my data" erases `.bak`, `.enc.tmp`, `.unreadable` and sidecars and counts leftovers as data remaining.
* Key lost / wrong key: the file is moved to `.unreadable` (single slot), a new key is created, the app starts empty and `statusMessage` says so. A keystore that THROWS never deletes anything:
  plaintext file -> keeps using it; encrypted file -> in-memory database for the session with a "locked" notice, file untouched.
* Tests: `test/user_db_crypto_test.dart` (23 cases, fake gateway: fresh install, migration, row-count skew, integrity failure, export failure, post-swap failure, keystore refuses/throws/drops writes, key lost, wrong key, malformed key, WAL present, residue) and the wipe test in `security_hardening_test.dart`.
* NOT done / NOT verified:
  - A real SQLCipher round trip on a device (ATTACH + `sqlcipher_export` with `sqflite_sqlcipher` 3.4.1, passphrase mode keys, `PRAGMA user_version` copy, behaviour of `readOnly:true` opens on an encrypted file). This is the first thing to run on a phone: install the previous build, create a session + vault entry, upgrade, check the data and `.bak` lifecycle.
  - iOS (CocoaPods `SQLCipher 4.10.0` / `FMDB/SQLCipher`): not built. Check for a duplicate-symbol clash with the system SQLite used by `sqflite_darwin` for the seed pack.
  - Plan step 5 (wipe as key + file deletion) was NOT done: the wipe still deletes rows with `secure_delete`, `VACUUM` and a WAL truncate, now on the encrypted file, and additionally removes the migration leftovers. Rotating the key after a wipe is a cheap follow-up (`PRAGMA rekey`).
  - Plan step 7 (native queues): the Android Bluetooth / motion queues now hold only times and the device address (no coordinates). `curbwatch_auto` (Android Auto) and the iOS `cw.*` keys still hold coordinates in plain preferences with a 30 minute TTL.
  - APK size: `libsqlcipher.so` is 3.6 MB (armeabi-v7a), 5.2 MB (arm64-v8a), 5.7 MB (x86_64) in the debug APK; release size not measured.
  - A WorkManager run racing the first-launch migration is theoretically possible (the worker opens the file read/write without migrating); the swap is a rename, so the worst case is the worker failing and WorkManager retrying.

### Finding 5, mobile half: daily reporter-id rotation, design note (no code, server semantics unchanged)
Today (read from `api/report_guard.py`): one stable random `install_id` plus an install token. The stored reporter value is `HMAC(pepper, segment|install_id)`, so rows for DIFFERENT segments cannot be joined without the
pepper, but rows for the SAME segment on different days share one value; that is exactly the "one vote per segment+kind per install" dedupe. The daily-limit key is `HMAC(pepper, utc-day|install_id)` in a separate counters table purged after the day. Time is floored to the hour.
Goal: reports on different days must not be linkable to one device.
Options:
1. **Client rotates the id daily** (`HMAC(installSecret, utcDay)`), registering each day. `POST /v1/installs` is capped at 10/day per network, so a shared network (campus, CGNAT, a household with several phones) exhausts it; dedupe becomes per day (up to 14 votes per segment from one person while reports live 14 days); every registration is a new token that attestation must vouch for. Product change plus server semantics change.
2. **Add the UTC day to the stored hash** (`HMAC(pepper, day|segment|install_id)`). No client change and no extra registrations; a stolen database cannot link even same-segment rows across days. Same dedupe change as option 1 (per day), and no protection against the operator, who sees the stable id on the wire.
3. **Blind tokens** (Privacy Pass / RSA blind signatures): register once with attestation, receive a batch of unlinkable one-use tokens, spend one per report. Unlinkable even from the operator and the rate limits stay meaningful. Needs server issuance code and a client crypto dependency; only worth it once real attestation exists.
4. **Leave as is** until public aggregates (k-anonymity, banding) exist.
Recommendation: do not rotate on the client (option 1 spends the registration cap, changes dedupe and adds little for a database-leak threat that the pepper already covers across segments). Decide the threat model first: if it is "a leaked database", option 2 is a one-line server change you can take together with the dedupe decision; if it is "the operator must not be able to link days", only option 3 does that, and it should follow real attestation. Until then option 4 is acceptable.
