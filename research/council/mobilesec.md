# Security Council: Mobile Security and Privacy Engineer review of IDEAS_BEYOND_THE_BOX.md

Reviewer role: Mobile Security and Privacy Engineer (defensive only). Date: 2026-12-03.
Scope read: `research/IDEAS_BEYOND_THE_BOX.md`, `mobile/android/app/src/main/AndroidManifest.xml`, `res/xml/*`, `app/build.gradle`, `proguard-rules.pro`, `MainActivity.kt`, `CarStopNotifier.kt`, `auto/AutomotiveState.kt`, `lib/core/storage/user_db_crypto.dart`, `device_profile_repository.dart`, `lib/core/privacy/{photo_vault,secure_screen}.dart`, `lib/core/notifications/{alarm_scheduler,prompt_notifier}.dart`, `lib/core/sync/plate_watch.dart`, `.github/workflows/*.yml`, `pubspec.yaml/.lock`, `docs/PRIVACY_POLICY.md`, `test/policy_matches_code_test.dart`.

Mutation testing: not applicable. Nothing in this list is built, so there is nothing to mutate and I report no scores. Every "verified" below means "read in the code or in official docs today". Nothing was device-tested; the code base itself says nothing has been device-tested (Masterfile L33).

Legend: V = verified in code or official docs. U = unverified (training knowledge or needs a device). Verdict: keep / change / drop / defer.

---

## 1. Top findings (ranked)

1. **A7 would amplify an existing leak, and the leak is already in the code.** `alarm_scheduler.dart` sets `NotificationVisibility.public` on the urgent channel (line 189) and on the ongoing "Parked car status" channel (line 307). `session_controller.dart` (line 920) fills the ongoing notification with `'Move by <time>'` and `'<street displayName>: <rule title>'`. So today a locked phone on a table shows which street the car is on and when it must move. This contradicts CHANGELOG line 278 ("Plate-watch and prompt notifications use private lock-screen visibility so street and curb side are not shown on a locked phone"), which covers only the prompt channel (`prompt_notifier.dart` line 161) and `CarStopNotifier` (VISIBILITY_PRIVATE). Android Live Updates (A7) are promoted to the lock screen, expanded and not collapsible (V, developer.android.com Live Update page). Fix first, before any A7 work: make the ongoing and urgent notifications private, add a `publicVersion` that says only "Parking reminder active" plus the countdown with no street, and add a test that every `AndroidNotificationDetails` in `lib/` sets an explicit visibility. A user-facing "Show street on lock screen" opt-in is acceptable, default off.
2. **C3 as written cannot work with the current architecture, and its scope is too small.** The WorkManager isolate opens the encrypted user DB with the Keystore key and no UI (`plate_watch.dart` line 196, `openExistingUserDb(dir, KeystoreSecretStore())`). A biometric-bound or auth-required DB key makes plate watch, the Bluetooth auto-pin drain and any cold-start path fail or prompt from the background. Also, the street/position leaks are outside the DB: `curbwatch_auto` SharedPreferences holds the parked session with `lat`/`lng`, street title and nearby curbs in plaintext (`AutomotiveState.kt`, `ParkedSession`), the widget shows street text, and notifications show it (finding 1). A vault lock protects photos, tickets and plates only. Recommended design: keep the DB key non-auth-bound; add an app-level biometric gate (BiometricPrompt, `BIOMETRIC_STRONG | DEVICE_CREDENTIAL`) in front of the vault screens only; optionally wrap only the photo key with an auth-bound key (photos are read only in the foreground, `PhotoVault`).
3. **flutter_secure_storage 9.2.4 uses `encryptedSharedPreferences: true`, which is deprecated upstream.** The 10.0.0 changelog says the option "is now deprecated due to Jetpack Crypto package deprecation", the Android side was rewritten to custom ciphers, minimum SDK is 23, and 11.0.0 removed the parameter (V, pub.dev changelog). Both the DB key and the photo key (`curbwatch.db_key.v1`, `curbwatch.photo_key.v1`) live in that store. An upgrade without a migration test would trigger the existing "key lost, data reset" path (`UserDbMigrator._resetUnreadable`), which silently erases the vault. Treat the upgrade as a migration with an on-device test, not a version bump. Any C3 work must land after or together with this decision.
4. **D1 (deep link `bronxcurbwatch://park`) and NFC are an attacker-triggerable entry point; C7 must precede them, not follow them.** Today the only exported components are `MainActivity` (MAIN/LAUNCHER plus the Health Connect rationale filter), the permission-guarded alias `ViewPermissionUsageActivity` (`START_VIEW_PERMISSION_USAGE`) and `CurbWatchCarAppService` (required export; it is bound by the Car App host). No VIEW/BROWSABLE filter exists (V). A custom scheme can be fired by any installed app and by a web page. The park action must therefore be "open a confirmation screen", never "record a parked position silently", must ignore all intent extras, and an NFC tag is a cloneable, rewritable URI, so it can only ever mean the same thing as the deep link. Also, the idea's premise is partly redundant: `BluetoothAclReceiver` already handles `ACL_DISCONNECTED` with `BLUETOOTH_CONNECT` (V, manifest).
5. **C4 receipts: the signature proves much less than the wording suggests, and it conflicts with the privacy stance.** Details in section 3. Short version: a device-held key signs whatever the app tells it to sign; the clock is the phone's; a hash chain is rewritable by anyone who can run the app; and a permanent, position-bearing, append-only log is a movement history that "Delete all my data" and the policy's "no location trail" language must account for.

Honourable mentions: CI actions are pinned by tag, not commit (V, `uses: actions/checkout@v4`, `subosito/flutter-action@v2`, `reactivecircus/android-emulator-runner@v2`); the Gradle wrapper has no `distributionSha256Sum` and there is no `gradle/verification-metadata.xml` (V); no test pins `allowBackup="false"` or the data-extraction XML (V: grep over `test/` finds none).

---

## 2. Facts verified about the current app (security baseline)

| Area | Finding | Source |
|---|---|---|
| Backup | `allowBackup="false"`, `fullBackupContent="false"`, `dataExtractionRules` excludes `sharedpref` and `database` domains for both cloud-backup and device-transfer. The `file` domain (photo vault `files/vault/*.cwenc`, crash logs) is not listed, but `allowBackup=false` already disables backup. Belt and braces would exclude `file` and `root` too, so a future flip of `allowBackup` cannot back up ciphertext without its key (which is excluded). | manifest, `data_extraction_rules.xml` (V) |
| Backup test | No unit test asserts these flags. A manifest edit could re-enable backup unnoticed. | grep of `test/` (V) |
| DB at rest | SQLCipher via `sqflite_sqlcipher`; 32-byte random hex key in `flutter_secure_storage` (Android Keystore master key through EncryptedSharedPreferences). Not StrongBox, not auth-bound. Migration state machine is conservative and fails safe. | `user_db_crypto.dart`, `device_profile_repository.dart` (V) |
| Photos | AES-256-GCM, `CWP1` envelope, fail closed. Plaintext lives in memory and in the picker cache before encryption (stated in code comments). | `photo_vault.dart` (V) |
| FLAG_SECURE | Only three screens are wrapped: receipt vault, 311 tracker, profile lock sheet. Main map/verdict screen, the parked-car card and nav are not secure (by design). Native handler `setSecure` adds or clears `FLAG_SECURE` on the window. | `SecureScreen(` grep, `MainActivity.kt` (V) |
| Hand-off data | `curbwatch_auto` SharedPreferences (MODE_PRIVATE, plaintext): nearby curbs and last user position expire after 2 h; the parked session (`lat`, `lng`, title, side, status) is deliberately not time-limited. Also BT target and activity-transition queues in plaintext prefs. Policy discloses a hand-off copy. | `AutomotiveState.kt` (V) |
| Notifications | Prompt channel and car-stop: private. Urgent alarms and ongoing status: public, with street names. | see finding 1 (V) |
| Widget | Home-screen widget shows `WidgetModel` title/status (street and side text) plus a chronometer. Widget content is readable wherever the launcher or a lock-screen widget surface renders it. | `CurbWidgetProvider.kt`, `widget_curb.xml` (V for code; surface behaviour U) |
| Share and clipboard | Dispute PDF, CSV, ZIP export, diagnostics file go through `share_plus`; 311 text and settings JSON use `Clipboard.setData`. Policy test already checks the clipboard statement. | `policy_matches_code_test.dart` (V) |
| Release | Fail-closed signing, pinned Ed25519 manifest key at build time, R8 and resource shrinking on, Dart obfuscation recommended but only warned about. `targetSdk 36`, `minSdk 26`. | `app/build.gradle` (V) |
| CI | Top-level `permissions: contents: read`; exact Flutter version pin; `pip-audit --require-hashes`. | `build.yml` (V) |
| Policy/permission test | `policy_matches_code_test` checks every manifest permission is named in the policy, hand-off expiry (2 h), queue limit (30 min), clipboard and address-search statements. It does not check notification visibility, backup flags, exported components, or any new permission-free surface. | test file (V) |

---

## 3. Per-idea review

Format: verdict; strongest objection; concrete fix; V/U.

### Section 1 ranked list and section 2 (A)

**A1 Arrive-and-park.** Keep (after privacy wording). Objection: destination plus stay time is a stronger inference than a parked position (it reveals where you are going and for how long). If any destination text is sent to a geocoder, it leaves the phone; the policy says address search is text-only and tests that. Fix: destination stays on device, held in memory only for the trip, not stored in the vault; document it in the policy row for address search; if a geocoding host is used it must be in `host_exceptions.txt`. V for policy test; U for current geocoder behaviour (not read).

**A2, A3, A4, A5, A6.** Keep, no new security surface (pure rules evaluation). A5 (errand chain) stores several future locations and times: keep them in the encrypted DB, not in SharedPreferences, and never push them into the car hand-off store. A4 "notification says when to take it" must obey the lock-screen rule (generic public text). V for the principle, U for implementation.

**A7 Move-by on lock screen and watch.** Change (privacy first). Strongest objection: findings 1 and the Live Update guidance. Facts (V, Live Update page): needs `POST_PROMOTED_NOTIFICATIONS` (non-runtime) plus `setRequestPromotedOngoing(true)`, `setOngoing(true)`, a title, no custom views, not `IMPORTANCE_MIN`; promoted cards show on the lock screen, expanded and not collapsible; the page's guidance says use for ongoing, user-initiated, time-sensitive activities and not for "upcoming calendar events", alerts or ambient information. A car-parked countdown is borderline against that guidance: a deadline for a restriction is closer to an upcoming event than to a distinct start/end activity. Android may demote it and the user can disable it per app (`canPostPromotedNotifications()`), so it cannot be the only reminder. Also, the "watch mirrors it" claim: bridged notifications are copies of the phone notification, and they inherit the same text, so a wrist display shows the street to anyone looking at it (U on bridge behaviour).
Fix: (a) change the ongoing and urgent notifications to `NotificationVisibility.private` with a `publicVersion` showing "Parking reminder" and only a countdown; (b) the full street text only in the private version; (c) add the permission to the manifest only when the feature ships, and add it to the policy text in the same commit (the policy test will otherwise fail, which is the intended control); (d) feature-detect with `canPostPromotedNotifications()` and fall back to the ordinary ongoing notification; (e) test: every `AndroidNotificationDetails` has an explicit visibility and no public notification body contains the street string.

**A8 EV and special-use curbs.** Keep. No security surface. The existing "Not sure" bias must hold.

**A9 Sign scanner.** Defer. Objection: ML Kit network behaviour is an open item (M3) and the idea list itself says so; photographs of signs carry GPS Exif (the app keeps photo location by default in the vault, policy line 21). Fix: before extending, verify the model is bundled (check the Gradle dependency graph for `com.google.mlkit:text-recognition` bundled versus the Play-services unbundled variant, which downloads a model through Google Play services) and write the answer into the policy; strip Exif from any image that leaves the device. U (not verified in this review; `pubspec.lock` has `google_mlkit_text_recognition` 0.15.1, and the manifest has no ML Kit dependency meta-data).

### Section 3 (B)

**B1, B2 (film permits, snow routes, flood zones).** Keep. New hosts: each must be added to the host register and to the policy's third-party table. Flood and snow data are public. Nothing personal leaves the phone as long as the data is pulled as a whole dataset and filtered locally (never queried by the user's coordinates). Fix: forbid per-location queries in the fetcher (a query like `?lat=..&lng=..` leaks position to the open-data host); test it by asserting request URLs contain no coordinates. V for the principle (the app already follows pack download), U for each dataset.

**B3 Hydrant and bus stop geometry.** Keep, wording exact: "we cannot measure this".

**B4 Seasonal rules.** Keep.

**B5 Tow-risk note and photo.** Keep. The photo is a vault photo (encrypted). The prompt must not trigger on the lock screen with the street (see A7 fix).

### Section 4 (C)

**C1 Network ledger.** Keep, rank high. Objection: the ledger itself is a record of where you looked (tile requests reveal view area); it must store host, size, time and purpose only, never URL query strings, tile coordinates (x/y/z) or any coordinate, and it must be wiped by "Delete all my data" and be in the policy. Fix: log `host`, `purpose enum`, `bytes`, `time`; cap at N days; put it in the encrypted DB; add it to export; add to the wipe path (`wipeLocalData` list) and the policy. A coverage gap to note honestly: Dart's single HTTP client is auditable, but MapLibre's native tile fetcher and ML Kit/Play services do their own networking, and the Car App host does too, so a Dart-level ledger will not see them. State that limit on the Settings screen or the ledger over-promises. V for `tiles.openfreemap.org` usage (idea file), U for the plugin's native network path (standard behaviour of `maplibre_gl`, not read).

**C2 Offline basemap.** Keep. Security side effects are positive (removes the tile location leak). Fix for the file: verify an integrity hash (and a signature through the existing pinned Ed25519 manifest mechanism) before the file is opened by the renderer, because a malformed tile file is parsed by native code. Size and storage are owner decisions.

**C3 Vault lock and hardware key.** Change (see finding 2). Detailed feasibility, as asked:
- *From Flutter:* two honest options. (1) `local_auth` for the prompt gate: it only gates the UI and does not bind a key. (2) A small Kotlin method channel (the app already has one in `MainActivity`) that creates an AES-GCM key in AndroidKeyStore with `setUserAuthenticationRequired(true)` and uses `BiometricPrompt.CryptoObject`. `flutter_secure_storage` 10+ has an `enforceBiometrics` option (V, changelog mentions "graceful degradation when `enforceBiometrics=false`"), but it would apply to the whole store, including the DB key the background isolate needs. Do not use it for the DB key.
- *StrongBox and Knox Vault:* StrongBox is requested with `setIsStrongBoxBacked(true)` after checking `FEATURE_STRONGBOX_KEYSTORE`; unsupported combinations throw `StrongBoxUnavailableException` and the code must retry without it; StrongBox supports AES 128/256, ECDSA P-256, HMAC-SHA256 but is slower and has fewer concurrent operations (V, official Keystore page). Whether the Fold 5 and Tab S9 FE expose StrongBox (Samsung implements StrongBox on Knox Vault devices) is U: check `PackageManager.hasSystemFeature(FEATURE_STRONGBOX_KEYSTORE)` on both owner devices and record the result before promising "hardware-backed" in any user text. Use `KeyInfo.isInsideSecureHardware` and `isUserAuthenticationRequirementEnforcedBySecureHardware()` to display what is actually true instead of assuming. Do not write "Knox Vault" in the policy or UI: it is not a Keystore API and cannot be detected by the app.
- *Biometric binding and enrolment:* by default a biometric-only key is invalidated when new biometric enrolments are added; `setInvalidatedByBiometricEnrollment(false)` turns this off (V, official page). A key that also allows device credential (`AUTH_DEVICE_CREDENTIAL`) is not invalidated by fingerprint enrolment in the same way, and the exact interaction depends on API level (U). Decision for this app: choose "invalidate on new enrolment = false" plus `BIOMETRIC_STRONG | DEVICE_CREDENTIAL`, because an invalidating key turns a spouse adding a fingerprint, or a Samsung software update that re-enrols, into permanent data loss of the vault. The idea's own text says unrecoverable by design; that stance is correct only if the user is told before enabling and the loss is limited to the photo key.
- *Failure and recovery modes (must all have a test and a user string):* (1) `KeyPermanentlyInvalidatedException` after enrolment change or lock-screen removal (a key with auth required is also destroyed when the secure lock screen is removed, U on exact trigger); (2) `UserNotAuthenticatedException` and cancel; (3) no secure lock screen set at enable time: refuse to enable; (4) lockout after failed attempts (BiometricPrompt returns `ERROR_LOCKOUT`; fall back to device credential); (5) background access (WorkManager, Bluetooth receiver, Car service): they must never touch the auth-bound key; (6) device change or restore: key not transferable, ciphertext without key is garbage (already excluded from backup, V); (7) "Delete all my data" must delete the auth-bound key alias and the file, and be possible without authenticating, as the idea says.
- *Interaction with the existing reset path:* `UserDbMigrator` already treats an unreadable DB as "move aside and start empty"; an auth key must not feed that path, or a cancelled prompt would be read as "key lost" and erase data. Keep a separate state: "locked" is not "lost" (the code already distinguishes keystore-down from key-lost, V).
- *Task-switcher and screenshot:* the lock is moot if the vault screens are visible in the recents thumbnail; they are `FLAG_SECURE` (V). Add a re-lock timeout when the app goes to the background (for example 60 s) and when the screen turns off.
Scope fix: say plainly in the policy and settings that the lock protects the vault, not the parked position hand-off, notifications or widget.

**C4 Verdict receipts.** Change (defer the "signed" claim). Strongest objection and fixes:
- *Key choice:* Android Keystore supports ECDSA P-256 in StrongBox and TEE (V, official page). Ed25519 in Keystore is Android 13+ and not guaranteed on all devices (U); use P-256 ECDSA with SHA-256 (non-exportable key, `PURPOSE_SIGN`, no user-auth requirement because a receipt is written in the background or at the moment of parking). The pinned Ed25519 key in the build is for manifests, a different purpose; do not reuse or mix.
- *What it proves:* only that this installed app (or anything running as it, such as a rooted device or an instrumented process) signed this byte string with this key at a time the phone's clock reported. A user can set the clock, and the app can sign any content. The idea list states the "not legal proof" limit; add the clock limit and the "app instance" limit to the wording. Key attestation would let a third party check that the key lives in hardware, but nobody at the Department of Finance will verify it; do not promise it.
- *Chain integrity:* an append-only hash chain stored on the same phone proves nothing against its owner, who can rebuild the whole chain with a fresh key. Real tamper-evidence needs an external anchor; a free option is to let the user export the chain head hash into an email or note to self at park time (timestamped by the mail provider), and optionally OpenTimestamps (U, free, check terms). Make that an optional step.
- *Privacy conflict:* a permanent record of time, position and accuracy for every park is a movement history. This contradicts the app's "no location trail" language unless: it is stored in the encrypted DB (not prefs), has a retention cap (for example 90 days or the life of an open dispute), is included in "Export my data", is erased by "Delete all my data" together with the signing key alias, and is described in `PRIVACY_POLICY.md` and the policy test. Deleting a single record breaks the chain: use a tombstone design (hash of the deleted entry stays, content removed).
- *Dispute packet:* the packet leaves the phone with a precise position near the user's home or work. It must show a preview and an opt-in toggle "Include position receipt", defaulting to off or rounding to the block (the verdict uses a street segment id, which is enough for the dispute).
- *Lost key:* clearing app data, reinstalling or a new phone loses the key, so old receipts verify against nothing. Store the public key inside each receipt so verification does not need the device.
- *Do not include:* plate number, name, device id, Google or advertising id.

**C5 Supply-chain gate.** Keep, with these verified specifics:
- *Pinned Actions:* currently tag-pinned (V: `actions/checkout@v4`, `actions/setup-python@v5`, `actions/setup-java@v4`, `subosito/flutter-action@v2`, `actions/cache@v4`, `actions/upload-artifact@v4`, `actions/download-artifact@v4`, `reactivecircus/android-emulator-runner@v2`, in `build.yml` and `etl-refresh.yml`). Pin each by full commit SHA with the tag in a comment and add a `tools/verify_all.sh` check that fails on any `uses:` without a 40-hex SHA (the script already enforces an exact Flutter pin, V).
- *Gradle:* add `distributionSha256Sum` to `gradle-wrapper.properties` (absent, V; the wrapper URL is `gradle-9.5.0-all.zip`), commit `gradle/verification-metadata.xml` (Gradle dependency verification) and, if wanted, dependency locking. The `gradle-wrapper.jar` itself should be validated with the official wrapper-validation action (pinned by SHA) (U for the action's current name).
- *osv-scanner:* it reads lockfiles; support for `pubspec.lock` is expected (U: confirm with the current osv-scanner docs before relying on it). Maven/Gradle artifacts are covered through a Gradle lockfile or an SBOM input. Add a policy for what failure means (block on high/critical with a documented waiver file).
- *SBOM (CycloneDX):* Gradle plugin for the Android side, a Dart/Flutter generator for pub packages (U on which tool is current). The SBOM cannot describe closed-source Play services (`play-services-location 21.3.0`, V in `build.gradle`), ML Kit or the Health Connect client, so state that in the file.
- *Reproducible build:* Flutter/AGP builds are not bit-identical by default and the signed APK differs per signature; compare unsigned contents (or APK content hashes after stripping `META-INF`), with `--obfuscate --split-debug-info` and a fixed Flutter version (the repo already pins 3.50.1). The owner decision "how is the APK distributed" matters: Play App Signing re-signs; sideload does not. The idea list notes the signing-key decision comes first; agreed. Until then, call it "build provenance" (a CI build attestation) rather than "reproducible", to avoid an unverified claim.
- *Obfuscation currently only warns:* `verifyReleaseDartDefines` logs a warning if `--obfuscate` is absent. Make it a failure for tagged releases.
- *Secrets:* `build.yml` reads signing credentials from secrets on tags (V comment in header). Fork pull requests must never receive them (the file notes `allowDebugSigning` for forks; keep it).

**C6 Rules-engine hardening.** Keep. Out of my lens except that mutation testing here is a future build step; nothing was run for this review.

**C7 Exported-component audit test.** Keep, highest-value cheap item; move to the front of Wave A, before D1/D2. What to assert (all verifiable from the merged manifest):
- exported components exactly equal an allow-list with a reason each (currently `MainActivity`, `ViewPermissionUsageActivity`, `CurbWatchCarAppService`; V);
- every `<intent-filter>` data scheme/host/path on an exported component is in the allow-list, and any `BROWSABLE` category fails the test unless listed;
- `allowBackup=false`, `fullBackupContent=false`, `dataExtractionRules` present and still excluding `sharedpref` and `database` (and, recommended, `file`);
- no `android:usesCleartextTraffic="true"` and no `networkSecurityConfig` allowing cleartext (V: neither appears in the manifest today);
- `PendingIntent` flags: grep Kotlin and Dart plugin options for mutability (existing `CarStopNotifier` uses `FLAG_IMMUTABLE`, V);
- no `ContentProvider` with `exported=true`, and `share_plus` file sharing goes through its own FileProvider (merged-manifest check, U on exact provider names);
- run it against the merged manifest from the built APK (`aapt2 dump xmlstree` or the Gradle merged-manifest output), not only the source manifest, because libraries (health connect, workmanager, share_plus, image_picker) add components.
Also extend the policy test: a notification-visibility check and a "permissions equal policy" check already exist for permissions (V).

**C8 Anonymous contribution design.** Defer (blocked on backend). Notes: a contribution that arrives over the network has the user's IP address; random delay and batching help but the server sees the IP unless sent through a relay. The policy already admits the server sees the IP for rate limiting (V, policy line 32). k>=5 "enforced server-side" is a promise the user cannot verify; C9 is the check. Randomised response on sensitive fields should be specified with the epsilon before any claim of privacy is made. No device-side work now.

**C9 Transparency log.** Defer (blocked on signing key). Use the existing Ed25519 pinned-key mechanism design; do not invent a second key scheme. Keep the signing key off CI runners that build pull requests.

**C10 Fake-location and sensor sanity.** Keep. Add: a verdict at "location may be unreliable" must be visibly lower confidence and must not be written into a C4 receipt as if accurate (record the flag in the receipt).

**C11 No biased data.** Keep. Privacy angle: also never infer a user's neighbourhood demographics from their parked positions.

### Section 5 (D)

**D1 Zero-permission auto-park.** Change. Objections and fixes:
- Deep link `bronxcurbwatch://park`: add a VIEW + BROWSABLE + DEFAULT filter only on a dedicated, tiny trampoline activity (not `MainActivity`), `exported=true`, which accepts no extras, shows a confirmation card ("Save where you are now as your parked spot?"), and then asks the existing session flow. Any app or web page can fire a custom scheme; a link that silently starts a session would let a web page write a false parked position (a poisoning attack on the user's own evidence, and on C4 receipts).
- Do not put position or session data in the URI. Only a fixed action name.
- Android App Links (verified HTTPS domain) would restrict who opens it, but need a domain (owner decision); not required.
- NFC sticker: an NDEF URI is world-writable unless the tag is locked; a stranger can write a different URI onto a tag, and a tag in a car can be tapped by anyone with the phone unlocked. Same confirmation rule makes this safe. Do not use NFC to carry a "which car" id.
- Samsung Modes and Routines "when Bluetooth disconnects, open link" is a user-built recipe, so the app's security does not depend on it, but background-launch restrictions on Android 10+ can block an app launched from the background: routine actions run from a system app and are generally allowed, but this is U and must be tested on the Fold 5.
- The Settings page that shows the recipe must say clearly the app records nothing until the user confirms.
- The "zero-permission" claim is true for location only; the app already holds `BLUETOOTH_CONNECT`, which the existing receiver uses (V). Keep the policy wording exact.

**D2 Quick Settings tile and shortcuts.** Change. Objections:
- A `TileService` is bound by the system through `android.permission.BIND_QUICK_SETTINGS_TILE` (system-only), exported with that permission (U exact manifest attributes, standard pattern). The tile's label, subtitle or state must never carry the street, because tiles are visible with the shade pulled down on a locked phone (U on per-device behaviour). Use `isLocked()` and `unlockAndRun` for any action that reveals or records a position; a locked phone must not let a passer-by tap "Where's my car" and see the answer.
- Static and dynamic launcher shortcuts: intents are readable by the default launcher; never include coordinates, street names or ids in shortcut intents or labels. Shortcut labels are plain text ("Where's my car"), the answer is shown in the app after authentication if C3 lock is on. Dynamic shortcuts must be removed by "Delete all my data" (ShortcutManager `removeAllDynamicShortcuts`) if any are created.
- "I parked here" from a tile or shortcut uses the same confirm-first rule as D1.
- C7 test must run after adding these (new exported service, new activity filters).

**D3 Voice (Bixby/Assistant).** Defer. App Actions or Bixby capabilities send the spoken phrase to a vendor cloud, which does not match the "nothing leaves the phone" posture, and the answer may be spoken aloud on a locked phone. If done, speak only a non-identifying answer on a locked device ("Open CurbWatch to see") and disclose in the policy that the assistant vendor processes the spoken request. U on vendor behaviour.

**D4 Share to passenger or valet.** Change. A link with a position and a move-by time is a live location disclosure to whoever receives it, and chat apps preview and store links. Fix: prefer plain text over a map link; round to the street, not the pin, unless the user explicitly chooses "exact pin"; no persistent link; show a preview of what will be sent; no pre-selected recipient; clear the Android clipboard if the text was copied (Android 13+ marks clipboard content with `EXTRA_IS_SENSITIVE` to hide previews; U on the Flutter API surface, would need a native call). The valet card (printable) must exclude plate unless the user adds it.

**D5 Eyes-free verdict.** Keep. TalkBack and haptics are local. Spoken text must follow the lock-screen rule (no street read aloud when locked); the existing TTS speech policy test (`speech_policy_test.dart`) is the right place.

### Section 6 (E)

**E1 Flex mode.** Keep. Security side effects: low. Note `MainActivity` handles `smallestScreenSize|screenLayout|orientation` in `configChanges` (V), so folding does not recreate the Activity; any FLAG_SECURE state must survive config changes (the reference-counted `ScreenSecurity` is process-wide, V, good). With `targetSdk 36` the Android 16 rule that ignores orientation and resizability restrictions on large screens applies (U exact behaviour; check on the Tab S9 FE). On the cover screen the app can be started on a small display: make sure the lock gate (C3) triggers there too. When folded and unfolded mid-vault-view, the vault window keeps FLAG_SECURE (window flag, U to confirm after display change on device).

**E2 S Pen on the Tab.** Keep. Hover preview shows the verdict card. Fix: a hover card must not show the vault or plate info; S Pen Air Command and screen capture features ("Smart select", "Screen write") capture the screen; FLAG_SECURE blocks them on vault screens, but not on the map screen where a parked pin and street are visible. That is acceptable by current design; state it. Pen drawing of a search area stores a polygon: keep in memory only.

**E3 DeX and keyboard/mouse.** Change. Objection: in DeX the app can appear on an external monitor or TV, a shared screen that may be recorded or cast. `FLAG_SECURE` windows are not shown on non-secure displays (the window renders blank or protected, U: confirm on the owner's Fold 5 with DeX on a monitor and with Smart View mirroring). Fixes: (1) test the vault screens on an external display and in Smart View; (2) confirm the C3 lock re-prompts when the display configuration changes; (3) keyboard shortcuts must not include a "copy vault entry" or "export" shortcut that bypasses the lock; (4) resizable windows mean `onConfigurationChanged` frequency goes up: do not let the lock gate reset or skip on resize; (5) mouse hover tooltips must not show plates.

**E4 Edge panel and multi-window; drag card out as text.** Change. A Samsung Edge panel entry is a launcher-like surface that other apps and the user's launcher can read; keep the entry label static. Drag-and-drop of a "parked-car card" as text into another app puts the position into that app (and its clipboard/drag-shadow) with no confirmation: show the text in the drag shadow as "Parked car", send the data only on drop, use `ClipData` with the sensitive-content flag where available (U), and never offer drag from vault screens. Multi-window next to another app: `FLAG_SECURE` applies to the whole window, so the vault stays protected.

**E5 Tab dashboard.** Keep, with a rule: always-on display of "Move by" plus street on a docked tablet in a garage is acceptable only if the user chooses it (default is countdown without street). The screen is on, so it must not cause a lock-screen leak; use `setKeepOn` only in that mode (the app already has `setKeepOn`, V).

**E6 Watch complication.** Defer (agreed). If done later, the Wear OS module is a new app with its own manifest, permissions, policy row and data path (Wearable Data Layer sends the street text to the watch). Same lock-screen rule as A7.

### Section 7 (F)

**F1 Open curb-data export.** Keep. Privacy: export only the public pack; never include user data, sessions, or Local Knowledge Layer notes; add a test that the export builder takes no `UserDb` handle (a type-level separation).

**F2 Local Knowledge Layer.** Defer (backend). Notes are free text: they can contain plates, names and addresses. Fix: a free-text note that is ever shared needs a local scrub (the app already has coordinate scrubbing for crash text, `scrub_coordinates_test.dart`, V) and an explicit preview; k>=5 matching cannot work on free text without normalisation, so only structured tags can ever be shared.

**F3 "Why was I ticketed?" explainer.** Change. A photographed ticket holds plate, name, address, violation location and time. Fix: process on device only, store the photo as a vault (encrypted) photo, `FLAG_SECURE` on the explainer screen (it must be wrapped in `SecureScreen` like the vault, V that only three screens are wrapped today), strip Exif before any share, no upload to any service.

**F4 311 loop.** Keep. The 311 report sheet puts text on the clipboard (V) and opens 311 through a link; the report photo and its GPS go to a city site only on the user's action. The prefilled report must show exactly what is sent; Exif GPS stripping on the attached photo should be a choice with a default of strip.

**F5 Open data health page.** Keep. Publishes only pack metadata; no per-install telemetry.

### Section 8 (bigger bets)

1. **Federated rules checking.** Defer. Match/mismatch bits per block under k>=5 still link to a position unless the server only receives block-level counts through a relay; needs a threat model before design.
2. **On-device availability model.** Keep as research; the model is a location history. Store in the encrypted DB with a retention cap; never in prefs; erased by the wipe path; not exported by default unless the user chooses.
3. **Digital twin.** Keep (public data only).
4. **Car as sensor.** Agree with "build last, if ever". Android Auto speed/heading is live sensor data; a consented local-only signal must not be persisted.
5. **Shared privacy ledger with the sister app.** Change. A shared on-device ledger across two apps means a shared store, which in Android implies either a shared user ID (deprecated), a ContentProvider (an exported attack surface) or an exported intent. Keep the two ledgers separate and show similar screens; do not cross-link.

### Section 9 (not recommended)

All five are correct; add them to the policy's "never" list where they are privacy commitments (no accounts, no selling). The "car moved without me" alarm is correctly rejected: it needs background location, and the policy says the permission was removed (V, policy line 87).

---

## 4. MISSING items (add these)

| ID | Item | Why | Effort |
|---|---|---|---|
| M-S1 | **Notification privacy sweep and test** | Finding 1. Make ongoing and urgent notifications private with a public stand-in, and test every `AndroidNotificationDetails` and the native `CarStopNotifier` for explicit visibility and no street text in the public version. | S |
| M-S2 | **Widget lock-screen and recents exposure** | The home widget shows street and side text (V). Samsung supports widgets on the lock screen; decide the default: the widget shows only the countdown and "Parked" unless the user turns "Show street on widget" on. Also state it in the policy. | S |
| M-S3 | **Backup and extraction guard test** | No test pins `allowBackup`, `fullBackupContent` or the extraction rules (V). Add to C7 and extend the XML to exclude `file` and `root` domains too. | S |
| M-S4 | **Secure-storage migration plan** | Finding 3: `flutter_secure_storage` 9.2.4 with deprecated EncryptedSharedPreferences. Plan the upgrade with a real-device migration test and a guard so a failed read never reaches the "reset" path (a throw already goes to memory-only, V; a successful read of nothing resets). Also back up nothing: a migration failure must not look like a lost key. | M |
| M-S5 | **Plaintext hand-off prefs review** | `curbwatch_auto` holds `lat`/`lng` of the parked car in plaintext SharedPreferences (V). It is app-private and not backed up, so the risk is rooted-device or forensic extraction, and it is disclosed. Options: leave it (documented), or keep only a segment id and re-derive the position from the pack, or encrypt with a non-auth key. At minimum list it in the Masterfile as an accepted risk. Add the wipe-verified check already in `wipeLocalData` (V) to the C3 notes. | S |
| M-S6 | **Screenshot/recents policy for the verdict and map screens** | Only three screens are secure. The parked pin and street appear in the recents thumbnail. Offer a setting "Hide app preview in recents" (sets FLAG_SECURE on the whole window, or `setRecentsScreenshotEnabled(false)` on Android 13+, U on the API level and Flutter exposure) default off, and document the choice. | S |
| M-S7 | **Play policy claims** | `policy_matches_code_test` covers permissions, hand-off expiry, queue, clipboard and address search (V), but not: Data Safety form answers, foreground-service type declaration for location (the manifest uses `FOREGROUND_SERVICE_LOCATION`, which needs a Play declaration video/justification), Health Connect permission declaration (`READ_STEPS`), exact alarm permission (`SCHEDULE_EXACT_ALARM`, requires a core-function justification on Play for targetSdk 33+ and is denied by default for new installs on Android 14, U on current wording), `POST_PROMOTED_NOTIFICATIONS` if A7 ships. Add a `docs/PLAY_DECLARATIONS.md` check list tested by the same pattern as the policy test (each declared permission appears in a declarations table). | S |
| M-S8 | **Crash and diagnostics export** | Diagnostics file is shared with `share_plus` (V, `crash_log.dart` line 122). Scrubbing exists (V). Add: a preview before share, and a test that the file contains no plate, street or vault text (a canary-string test). | S |
| M-S9 | **Photo Exif handling** | Vault photos keep location by default (policy line 21). Any photo shared in a dispute packet, 311 report or A9 flow must have Exif stripped or an explicit choice. Test the exporter output. | S |
| M-S10 | **Auth gate for "Export my data" and dispute packet** | These write plain files to the cache and to a share sheet (V in `photo_vault.dart` comments: exports are deliberately plain). If C3 lands, export must also require the gate; delete the temp export file after the share completes or after a short time. | S |
| M-S11 | **Release hardening switches** | Make `--obfuscate` a hard failure on tagged builds (currently a warning, V), keep R8 `mapping.txt` and `build/symbols` as private CI artifacts, never as public release assets. | S |
| M-S12 | **`FLAG_SECURE` documentation correction** | `MainActivity.kt` and `secure_screen.dart` comments mention "saved places", and no saved-places screen exists (grep, V). Keep comments true, as the policy test spirit requires. Also check what "Settings > Privacy" says about screenshots. | S |
| M-S13 | **Device checks to do before any claim** | On the Fold 5 and Tab S9 FE: `FEATURE_STRONGBOX_KEYSTORE`, `KeyInfo.isInsideSecureHardware`, whether Android 16 Live Updates exist on the installed firmware (the idea list already lists this), FLAG_SECURE behaviour in DeX and Smart View, lock-screen behaviour of tiles and widgets, background launch from Modes and Routines. Record results in the Masterfile; until then every hardware claim is U. | S |

---

## 5. Privacy policy impact table (docs/PRIVACY_POLICY.md must stay true)

| Idea | Policy change needed before shipping |
|---|---|
| A7 | Notification content and lock-screen behaviour (new section: what shows publicly, what shows privately); `POST_PROMOTED_NOTIFICATIONS` named in the permissions list (the policy test will force this). |
| A1, A5 | Destination and stay-time are held in memory only (if true); errand chain is stored in the encrypted DB with the same deletion path. |
| A9, F3, F4, M-S9 | Where photos and OCR text go (on device only), Exif handling, and what 311 receives. |
| B1, B2 | New hosts in the third-party table; statement that no coordinates are sent to open-data hosts. |
| C1 | Ledger content, retention, deletion; the limits of what it can see (native tile fetcher, Play services). |
| C2 | Download host for the basemap file; no user data sent. |
| C3 | What the lock protects and does not (hand-off prefs, widget, notifications); loss of data on key invalidation; no biometric data leaves the system's BiometricPrompt. |
| C4 | Retention, content (time, position, accuracy, side, verdict, rule ids), erased by wipe, included in export, optional inclusion in a dispute packet. |
| C5 | None for users, except the build provenance statement if offered. |
| C8, C9, F2 | Only after the backend decision; each needs a "what the server sees" row. |
| D1, D2, D3, E4 | Entry points do not record anything without confirmation; assistant vendor processing for D3; Edge panel and drag data handling for E4. |
| D4 | What a share contains, and that links are not tracked. |
| E3 | Behaviour on external displays (what is hidden). |
| E6 | A second app and its data path, if built. |

---

## 6. Recommended re-ordering (security view)

Wave A should be: **C7 (with M-S3), M-S1, M-S2** first (all S, no new surface, close real gaps), then D1/D2 (with the confirm-first rule), then A7 (after M-S1), then C3 (after M-S4 decision and the redesign in finding 2), A3.
Wave B: C1, C6, B5, then C4 (with the privacy conflict resolved) and C5.
Defer without owner decisions: C8, C9, F2, D3, E6, A9.

Report written by the Mobile Security and Privacy Engineer. Only this file was created; no other file was edited.
