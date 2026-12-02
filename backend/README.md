# CurbWatch backend

FastAPI service (`api/`) plus the pack ETL (`etl/`). The mobile app works fully offline; this service adds pack updates,
live overrides (ASP/holidays, NWS, stadium), anonymous departure pulses and crowd reports.

```
cd backend && pip install -r requirements-dev.txt && python -m pytest -q tests
uvicorn api.main:app --reload                       # local dev, packs from ./out, DB ./pulse.db
```

## Endpoints

| Endpoint | Behaviour |
|---|---|
| `GET /healthz` | liveness, always 200, exempt from rate limits (Fly/Render/Docker health checks use it) |
| `GET /readyz` | readiness, 200 or 503. Checks that the pulse DB opens **read-only** and its file + directory are writable by permission bits, and that the packs named in `CURBWATCH_REQUIRED_PACKS` exist and are non-empty. It takes **no SQLite write lock**, so it cannot contend with `post_departure` / `post_report`. It does not prove a write would succeed (a full disk still passes). The result is cached for 5 s per process and the endpoint is rate limited (60/min per client, bucket `ready`) |
| `GET /metrics` | Prometheus text, aggregate counters only. In production (`CURBWATCH_ENV` unset or `production`) it is **404 unless `CURBWATCH_METRICS_TOKEN` is set**, then bearer-protected; in `development` it is open unless a token is set. `/docs`, `/redoc`, `/openapi.json` exist only in development |
| `GET /v1/status/overrides` | ASP/holiday + meter suspensions, school-day flag, NWS snow/flood alerts, Yankee Stadium lockout. Carries `serial`, `valid_until` and `calendar_days_remaining`, and an Ed25519 `signature` when a signing key is configured (see below). Cached `OVERRIDES_TTL_SECONDS` |
| `GET /v1/packs/manifest` | packs present with size, SHA-256, `schema_version`, `built_at`; signed when a key is configured |
| `GET /v1/packs/download/{boro}` | the pack file (`B` Bronx ... `R` Staten Island), 404 if absent; own rate bucket (6/min, burst 4), a durable per-network daily cap (`CURBWATCH_DOWNLOADS_PER_IP_DAILY`, 20; resumed `Range` requests are not recounted) and a size cap (`CURBWATCH_MAX_PACK_BYTES`, 200 MB, else 503) |
| `GET /v1/curbs/delta` | **not supported: always `501`** with `{"supported": false, "detail": "delta sync is not supported; download the full pack", "use": "/v1/packs/manifest"}`. Packs stamp every row with the build time and hold no tombstones, so a delta could only be "everything"; the full pack is the only update path |
| `POST` / `GET /v1/pulse/departures` | anonymous (segment, 5-minute bucket) counters; the segment id must exist in a built pack (422 otherwise, 503 while no pack is built) |
| `POST /v1/installs` | issues the install token (`X-Install-Token`) that `POST /v1/reports` requires. Body `{install_id, attestation?}`. Per-network daily cap; attestation is a fail-closed placeholder (`CURBWATCH_ATTESTATION_MODE=required` rejects everything until a Play Integrity / App Attest verifier is written in `api/report_guard.py`) |
| `POST` / `GET /v1/reports` | crowd reports (kinds in `REPORT_KINDS`). POST needs `X-Install-Token` bound to `reporter`, a known segment id, and passes durable per-network and per-install daily caps. Stored: keyed segment-scoped reporter hash, hour-rounded time. Shown to others after 3 distinct reporters |
| `GET /v1/reports/flagged` | **admin only** (`CURBWATCH_ADMIN_TOKEN` bearer; 404 when unset). Paged (`limit` <= 100, `offset` <= 1000), segments only with >= 5 distinct reporters (k-anonymity), per-kind counts only when >= 5, day-rounded times |

## Environment variables

| Variable | Default | Meaning |
|---|---|---|
| `CURBWATCH_PACKS_DIR` | `out` (`/data/packs` in Docker) | where `*_curbs_seed.db` packs live |
| `CURBWATCH_PULSE_DB` | `pulse.db` (`/data/pulse/pulse.db`) | SQLite for pulses and reports |
| `CURBWATCH_ASP_CALENDAR_JSON` | `data/asp_calendar.json` | operator ASP/holiday calendar |
| `NYC_ASP_FEED_URL` | unset | optional JSON feed `[{date,type,name}]` merged into the calendar |
| `NWS_USER_AGENT` | generic | api.weather.gov requires a contact in the User-Agent |
| `OVERRIDES_TTL_SECONDS` | `300` | server cache TTL for `/v1/status/overrides` |
| `OVERRIDES_VALID_SECONDS` | `2 x TTL` | how long a client may trust one overrides document (`valid_until`); always capped at the next NYC midnight |
| `UVICORN_WORKERS` | `2` (Fly config: `1`) | worker processes; rate limits are per process |
| `PORT` | `8000` | listen port (Render sets it) |
| `CURBWATCH_RATE_LIMIT_ENABLED` | `1` | `0` disables rate limiting |
| `CURBWATCH_RATE_GET_PER_MIN` / `_BURST` | `120` / `120` | per client, GET/HEAD |
| `CURBWATCH_RATE_PULSE_PER_MIN` / `_BURST` | `6` / `6` | `POST /v1/pulse/departures` |
| `CURBWATCH_RATE_REPORTS_PER_MIN` / `_BURST` | `6` / `8` | `POST /v1/reports` |
| `CURBWATCH_RATE_POST_PER_MIN` / `_BURST` | `20` / `20` | any other write method |
| `CURBWATCH_RATE_DOWNLOAD_PER_MIN` / `_BURST` | `10` / `10` | `GET /v1/packs/download/*` |
| `CURBWATCH_RATE_READY_PER_MIN` / `_BURST` | `60` / `60` | `GET /readyz` |
| `CURBWATCH_READYZ_CACHE_SECONDS` | `5` | `/readyz` result cache (`0` = recompute every call) |
| `CURBWATCH_ENV` | `production` | `development` enables `/docs` and an open `/metrics`. Anything else is production: production start is **refused without `CURBWATCH_MANIFEST_SIGNING_KEY`** (unless `CURBWATCH_ALLOW_UNSIGNED=1`, logged) |
| `CURBWATCH_REPORT_SECRET` | unset | server secret for install tokens and keyed hashes; comma separated to rotate (first mints). Required in production, else installs/reports answer 503 |
| `CURBWATCH_REPORT_TOKEN_REQUIRED` | `1` | `0` accepts reports without a token (development only) |
| `CURBWATCH_ADMIN_TOKEN` | unset | bearer for `/v1/reports/flagged`; unset disables it |
| `CURBWATCH_PUBLIC_BASE_URL` | unset | base of manifest `download_path` links; unset = trust the Host header |
| `CURBWATCH_REPORTS_PER_IP_DAILY` / `CURBWATCH_INSTALLS_PER_IP_DAILY` | `100` / `10` | per client network per UTC day, durable in SQLite as keyed per-day hashes (no address stored) (`0` = off) |
| `CURBWATCH_REPORTS_MAX_ROWS` / `CURBWATCH_DEPARTURES_MAX_ROWS` | `200000` / `500000` | hard row ceilings on the two anonymous-input tables (reports expire after 14 days) |
| `CURBWATCH_CLEANUP_INTERVAL_SECONDS` | `3600` | TTL cleanup loop |
| `CURBWATCH_MAX_BODY_BYTES` | `8192` | request body cap, 413 above it (`0` disables) |
| `CURBWATCH_CORS_ORIGINS` | unset | comma-separated exact origins. Unset = only `localhost`/`127.0.0.1` (dev). The native app is not affected by CORS |
| `CURBWATCH_TRUST_PROXY` | `0` | `1` = take the client IP from `X-Forwarded-For` (and HSTS from `X-Forwarded-Proto`). Leave `0` unless behind a proxy that overwrites/appends the header, or clients can spoof it |
| `CURBWATCH_TRUSTED_PROXY_HOPS` | `1` | proxies in front of the app; client IP = Nth entry from the right |
| `CURBWATCH_METRICS_TOKEN` | unset | if set, `/metrics` requires `Authorization: Bearer <token>`; if unset it is open (no per-user data) |
| `CURBWATCH_REQUIRED_PACKS` | `B` | borough codes `/readyz` requires |
| `CURBWATCH_MANIFEST_SIGNING_KEY` | unset | Ed25519 private key (base64 32-byte seed or PEM). Signs **both** the manifest and the overrides payload. Unset = both served unsigned. A set but unusable key stops the server at startup |
| `SOCRATA_APP_TOKEN` | unset | ETL only; raises NYC Open Data rate limits |

Privacy: client IPs exist only in the in-memory limiter, the access log is disabled in Docker (`--no-access-log`), request
bodies and install tokens are never logged, and report ids are stored only as keyed, segment-scoped hashes.
Known gap: the install token is not yet backed by device attestation, so one person with many networks can still mint several
installs (bounded by the per-network caps). See `SECURITY_FOLLOWUPS.md`.

## Signing, freshness and what the app actually verifies

Two documents are signed with the same Ed25519 key (`api/manifest_signing.py`, canonical JSON, `signature: {alg, key_id, value}`):
the pack manifest and `GET /v1/status/overrides`. The overrides document drives the ASP / meter-suspension verdicts, so it is
the one that matters most.

```
python -m api.manifest_signing keygen          # prints private (secret) + public key + key_id
fly secrets set CURBWATCH_MANIFEST_SIGNING_KEY=<private>
python -m api.manifest_signing verify manifest.json <public>
python -m api.manifest_signing verify overrides.json <public> --require-fresh --state seen.json
```

**Without a key the API behaves exactly as before: both documents are served unsigned.** `serial` and `valid_until` are still
present in the overrides but are only informational then; unsigned data cannot be authenticated by anyone.

Freshness fields on the overrides (inside the signature): `serial` (integer seconds since the epoch at generation, so it
increases across restarts with no stored state) and `valid_until` (generation time + `OVERRIDES_VALID_SECONDS`, never past the
next NYC midnight). A verifier must reject a bad signature, `now > valid_until` (the tooling allows 10 minutes of clock skew),
and a `serial` lower than the highest one already accepted. `verify --require-fresh` checks the first two; `--min-serial N` or
`--state FILE` (keeps the highest accepted serial per `key_id`) adds the rollback check. Exit codes: 0 ok, 1 bad signature,
3 expired / missing freshness fields, 4 stale serial. The manifest has no `valid_until` / `serial` (it relies on the app
comparing `built_at`).

What the **app** does today (`mobile/lib/core/sync/manifest_signature.dart`, `curbwatch_api.dart`):
- It verifies the **manifest** signature **only if it was built with** `--dart-define=CURBWATCH_MANIFEST_PUBKEY=<public>`;
  with no key baked in, verification is off and signing protects nothing for installed apps.
- It then checks the downloaded pack's size and SHA-256 against the manifest (corruption, and with a pinned key also tampering).
- It does **not** yet verify the overrides signature, `valid_until` or `serial` (`fetchOverridesJson` parses the body as is).
  The server side and tooling are ready; the Dart side is a follow-up, as is the cross-language test vector (regenerate
  `mobile/test/fixtures/manifest_vectors.json` with `tests/gen_manifest_vectors.py`, which now includes an overrides sample).
- It does not call `/v1/curbs/delta` (and the server answers 501 anyway).

Serve over HTTPS regardless: a signature does not hide anything, and without a pinned key it proves nothing.

**Manifest hashing is cached.** The SHA-256 of each pack is kept in memory keyed on (resolved path, mtime, size, inode) and
recomputed only when one of those changes, so a replaced pack is picked up on the next request without a restart and a
34 MB pack is not re-read on every call. The cache holds at most 32 entries, per process.

## Deploy on Fly.io (nothing here has been run; there was no Fly account in the build environment)

```
cd backend
fly auth login
fly launch --copy-config --no-deploy --name <unique-app-name>   # reads fly.toml; edit NWS_USER_AGENT contact first
fly volumes create curbwatch_data --region iad --size 1
fly secrets set CURBWATCH_METRICS_TOKEN=$(openssl rand -hex 24)
# optional: fly secrets set CURBWATCH_MANIFEST_SIGNING_KEY=<private key from keygen>
fly deploy
# put a pack on the volume (from the etl-refresh artifact/release, or mobile/assets/db/bronx_curbs_seed.db)
fly ssh sftp shell        # then:  put bronx_curbs_seed.db /data/packs/bronx_curbs_seed.db
curl https://<app>.fly.dev/readyz         # 200 once the pack is present
curl https://<app>.fly.dev/v1/packs/manifest
```
Then build the app with `--dart-define=CURBWATCH_API=https://<app>.fly.dev` (or set the repo variable `CURBWATCH_API`).
Rotate packs by uploading a new file (it is re-hashed on the first manifest request after the file changes; no restart needed). Volume snapshots are on by
default in Fly (daily, 5 days): this DB holds only counters, so that is sufficient.

## Deploy on Render

Dashboard: New > Blueprint > select the repo and `backend/render.yaml`. Requires a paid plan for the persistent disk.
Upload the pack with Render's shell (`curl -L -o /data/packs/bronx_curbs_seed.db <release asset url>`).

## Docker locally

```
docker compose up --build api                         # http://localhost:8000
docker compose --profile etl run --rm etl             # builds the Bronx pack into the packs volume
```
The container starts as root only to fix volume ownership, then runs as uid 10001.

## Pack tooling

`python etl/verify_pack.py <pack> [--manifest manifest.json] [--expect-boro B] [--min-built-at <installed built_at>] [--json]`
is the one validation entry point (the app team can port the same list or call it from tests). It checks: `PRAGMA
integrity_check` (`--quick` for `quick_check`), required tables and columns, `meta.schema_version` inside
`SUPPORTED_SCHEMA_MIN..MAX` (currently 3..3; a pack with a newer schema is refused), `built_at` valid, not in the future and not
older than `--min-built-at`, borough code, row-count floors, `rows_<table>` in `meta.stats` equal to the real counts (catches
a truncated copy that still opens), no orphan `sign_rules`, and with `--manifest` the file's size / SHA-256 / schema /
`built_at` against the manifest entry. It also **warns** (never fails) when `data/asp_calendar.json` has under 90 days left.
Exit 0 ok, 1 failed. In Python: `verify_pack.verify(path, ...)` returns the list of problems (empty = valid) and
`verify_pack.inspect_pack(path)` returns the facts.

**ETL guards.** `etl/add_ticket_risk.py` no longer hard-codes a fiscal year: the dataset id and window come from today's date
(`etl/ticket_sources.json`, then a catalog lookup; fiscal year N = July 1 of N-1 to June 30 of N; the window is the fiscal year to
date but at least 150 days, so early July reaches into the previous year's dataset). It exits non-zero and leaves the pack
untouched when the dataset id is unknown, the newest ticket is more than 45 days old, no rows come back, there are fewer than
50,000 tickets or 5,000 cells, or under 50% of tickets match a pack street. Add each new fiscal year's id to
`ticket_sources.json` every July (or rely on the catalog lookup). `etl/ingest_and_parse.py` raises `TruncatedFetchError`
instead of returning the first 600,000 rows when a dataset is larger than `max_rows`. The ASP calendar
(`data/asp_calendar.json`, currently through 2027-12-31) is checked three ways: a startup warning in the API log,
`calendar_days_remaining` in the overrides payload, and a warning from `verify_pack.py` and `sync_asp_calendar.py`.
Re-run `etl/sync_asp_calendar.py` each autumn when DOT publishes next year's table.

**Pack compression (information only; the app asset is stored raw and must stay raw).** Measured on the shipped
`bronx_curbs_seed.db` (33,882,112 bytes): `gzip -9` 7,287,971 bytes (4.6x), `xz -9` 3,806,460 bytes (8.9x). SQLite has to open the
file in place, so the APK asset needs an app-side decompress step before anything could use these numbers; compression only
helps transfer and APK size. If the server ever serves a compressed pack, the manifest must carry the SHA-256 of the compressed
bytes and of the decompressed pack (both inside the signature), and the client must verify both and then run the checks above.

## Scheduled ETL

`.github/workflows/etl-refresh.yml`: Mondays 06:17 UTC and on manual dispatch. Runs tests, ingest, ticket risk (about 2 min
live; fails the job when the data is thin, see Pack tooling), verifies the pack with `etl/verify_pack.py`, writes `manifest.json` (SHA-256, signed if the `CURBWATCH_MANIFEST_SIGNING_KEY`
secret exists), uploads artifact `bronx-curbs-pack`, and optionally publishes a GitHub Release (`ETL_PUBLISH_RELEASE=true`
repo variable, or the `publish_release` dispatch input). It never deploys: copy the pack to the server as above.
