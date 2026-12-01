# CurbWatch backend

FastAPI service (`api/`) plus the pack ETL (`etl/`). The mobile app works fully offline; this service adds pack updates,
live overrides (ASP/holidays, NWS, stadium), anonymous departure pulses and crowd reports.

```
cd backend && pip install -r requirements-dev.txt && python -m pytest -q tests
uvicorn api.main:app --reload                       # local dev, packs from ./out, DB ./pulse.db
```

## Endpoints

`GET /healthz` (liveness) - `GET /readyz` (DB writable + required packs present, 503 otherwise) - `GET /metrics`
(Prometheus text; aggregate counters only) - `GET /v1/status/overrides` - `GET /v1/packs/manifest` -
`GET /v1/packs/download/{boro}` - `GET /v1/curbs/delta` - `POST|GET /v1/pulse/departures` - `POST|GET /v1/reports`.

## Environment variables

| Variable | Default | Meaning |
|---|---|---|
| `CURBWATCH_PACKS_DIR` | `out` (`/data/packs` in Docker) | where `*_curbs_seed.db` packs live |
| `CURBWATCH_PULSE_DB` | `pulse.db` (`/data/pulse/pulse.db`) | SQLite for pulses and reports |
| `CURBWATCH_ASP_CALENDAR_JSON` | `data/asp_calendar.json` | operator ASP/holiday calendar |
| `NYC_ASP_FEED_URL` | unset | optional JSON feed `[{date,type,name}]` merged into the calendar |
| `NWS_USER_AGENT` | generic | api.weather.gov requires a contact in the User-Agent |
| `OVERRIDES_TTL_SECONDS` | `300` | cache TTL for `/v1/status/overrides` |
| `UVICORN_WORKERS` | `2` (Fly config: `1`) | worker processes; rate limits are per process |
| `PORT` | `8000` | listen port (Render sets it) |
| `CURBWATCH_RATE_LIMIT_ENABLED` | `1` | `0` disables rate limiting |
| `CURBWATCH_RATE_GET_PER_MIN` / `_BURST` | `120` / `120` | per client, GET/HEAD |
| `CURBWATCH_RATE_PULSE_PER_MIN` / `_BURST` | `6` / `6` | `POST /v1/pulse/departures` |
| `CURBWATCH_RATE_REPORTS_PER_MIN` / `_BURST` | `6` / `8` | `POST /v1/reports` |
| `CURBWATCH_RATE_POST_PER_MIN` / `_BURST` | `20` / `20` | any other write method |
| `CURBWATCH_MAX_BODY_BYTES` | `8192` | request body cap, 413 above it (`0` disables) |
| `CURBWATCH_CORS_ORIGINS` | unset | comma-separated exact origins. Unset = only `localhost`/`127.0.0.1` (dev). The native app is not affected by CORS |
| `CURBWATCH_TRUST_PROXY` | `0` | `1` = take the client IP from `X-Forwarded-For` (and HSTS from `X-Forwarded-Proto`). Leave `0` unless behind a proxy that overwrites/appends the header, or clients can spoof it |
| `CURBWATCH_TRUSTED_PROXY_HOPS` | `1` | proxies in front of the app; client IP = Nth entry from the right |
| `CURBWATCH_METRICS_TOKEN` | unset | if set, `/metrics` requires `Authorization: Bearer <token>`; if unset it is open (no per-user data) |
| `CURBWATCH_REQUIRED_PACKS` | `B` | borough codes `/readyz` requires |
| `CURBWATCH_MANIFEST_SIGNING_KEY` | unset | Ed25519 private key (base64 32-byte seed or PEM); unset = unsigned manifest |
| `SOCRATA_APP_TOKEN` | unset | ETL only; raises NYC Open Data rate limits |

Privacy: client IPs exist only in the in-memory limiter, the access log is disabled in Docker (`--no-access-log`), request
bodies and install tokens are never logged, and report tokens are SHA-256 hashed before storage.
Known gap: the limiter slows a single IP but cannot stop one person with many IPs/install ids from faking the 3-reporter
confirmation threshold on `/v1/reports`; that needs a trust model (follow-up).

## Pack integrity and manifest signing

The app downloads a pack and checks size and SHA-256 against `/v1/packs/manifest` (`PackIntegrityException`). That
protects against corruption, not against an attacker who controls the manifest (e.g. plain HTTP). Serve over HTTPS, and
optionally sign the manifest:

```
python -m api.manifest_signing keygen          # prints private (secret) + public key
fly secrets set CURBWATCH_MANIFEST_SIGNING_KEY=<private>
python -m api.manifest_signing verify manifest.json <public>
```

The manifest then carries `signature: {alg, key_id, value}` over the canonical JSON (see the module docstring).
**The app does not verify signatures yet.** That is a Dart follow-up: pin the public key in the app, re-serialize the parsed
manifest with sorted keys and compact separators, verify Ed25519 before trusting any `sha256`. Until then signing adds
nothing for installed apps.

Note: `/v1/packs/manifest` re-hashes every pack on each request (about 34 MB for the Bronx pack). It is fine at current
traffic, and the GET rate limit bounds abuse; cache by (mtime, size) if it ever shows up in the metrics.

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
Rotate packs by uploading a new file (the server hashes it on request, no restart needed). Volume snapshots are on by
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

## Scheduled ETL

`.github/workflows/etl-refresh.yml`: Mondays 06:17 UTC and on manual dispatch. Runs tests, ingest, ticket risk (about 2 min
live), verifies the pack is not truncated, writes `manifest.json` (SHA-256, signed if the `CURBWATCH_MANIFEST_SIGNING_KEY`
secret exists), uploads artifact `bronx-curbs-pack`, and optionally publishes a GitHub Release (`ETL_PUBLISH_RELEASE=true`
repo variable, or the `publish_release` dispatch input). It never deploys: copy the pack to the server as above.
