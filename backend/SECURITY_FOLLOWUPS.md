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
