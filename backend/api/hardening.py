"""
Production hardening for the CurbWatch API (kept out of main.py so route work and ops work do not collide).

    from api import hardening
    hardening.install(app, packs_dir=lambda: PACKS_DIR, db_path=lambda: PULSE_DB)

What `install()` adds (all dependency-free):
    * per-client token-bucket rate limiting (in-memory, per process)
    * request body size cap (413)
    * CORS allowlist (default: localhost only; no browser origins in production unless configured)
    * security headers on every response
    * trusted-proxy aware client IP (X-Forwarded-For is ignored unless CURBWATCH_TRUST_PROXY=1); IPv6 clients are
      keyed by their /64 so one host cannot mint 2^64 rate-limit identities
    * GET /readyz   readiness: DB readable+writable-by-permission (no write lock) + required packs present (503 when not ready);
                    answers from a 5 s cache and is rate limited (bucket "ready", 60/min per client)
    * GET /metrics  Prometheus text: request counts, rate-limit hits. No per-user data. Bearer-token protected
                    when CURBWATCH_METRICS_TOKEN is set.

Privacy: client IPs live only in the in-memory bucket table (never logged, never written to disk, pruned when idle).
Request bodies (which carry install tokens) and query strings are never logged or exported as metric labels.

Limits are per process.  With UVICORN_WORKERS=2 a client can in the worst case get 2x the configured rate.  That is
acceptable for abuse control; if exact global limits are ever needed, enforce them at the edge (Fly / Cloudflare).

Environment (all optional)
    CURBWATCH_RATE_LIMIT_ENABLED      1|0                       default 1
    CURBWATCH_RATE_GET_PER_MIN        refill rate for GET/HEAD  default 120   (0 = unlimited)
    CURBWATCH_RATE_GET_BURST          bucket size               default 120
    CURBWATCH_RATE_PULSE_PER_MIN      POST /v1/pulse/departures default 6
    CURBWATCH_RATE_PULSE_BURST                                  default 6
    CURBWATCH_RATE_REPORTS_PER_MIN    POST /v1/reports          default 6
    CURBWATCH_RATE_REPORTS_BURST                                default 8
    CURBWATCH_RATE_POST_PER_MIN       any other POST/PUT/PATCH/DELETE default 20
    CURBWATCH_RATE_POST_BURST                                   default 20
    CURBWATCH_RATE_DOWNLOAD_PER_MIN   GET /v1/packs/download/*  default 10  (a pack is ~34 MB: bandwidth, not CPU)
    CURBWATCH_RATE_DOWNLOAD_BURST                               default 10
    CURBWATCH_RATE_READY_PER_MIN      GET /readyz               default 60
    CURBWATCH_RATE_READY_BURST                                  default 60
    CURBWATCH_READYZ_CACHE_SECONDS    /readyz result cache       default 5   (0 = recompute every call)
    CURBWATCH_REPORTS_PER_IP_DAILY    POST /v1/reports per client IP per UTC day, in memory only  default 100 (0 = off)
    CURBWATCH_MAX_BODY_BYTES          request body cap          default 8192
    CURBWATCH_CORS_ORIGINS            comma separated exact origins; default = localhost/127.0.0.1 any port only
    CURBWATCH_TRUST_PROXY             1 = trust X-Forwarded-For  default 0
    CURBWATCH_TRUSTED_PROXY_HOPS      proxies in front of us     default 1
    CURBWATCH_METRICS_TOKEN           if set, /metrics needs "Authorization: Bearer <token>"
    CURBWATCH_REQUIRED_PACKS          boro codes /readyz needs   default "B"
    CURBWATCH_ENV                     development | production   default production (fail safe). In production /docs,
                                      /redoc and /openapi.json do not exist, /metrics answers 404 unless
                                      CURBWATCH_METRICS_TOKEN is set, and startup refuses to run without a manifest signing
                                      key (override only with CURBWATCH_ALLOW_UNSIGNED=1, which is logged).
    CURBWATCH_RATE_REGISTER_PER_MIN   POST /v1/installs         default 5
    CURBWATCH_RATE_REGISTER_BURST                               default 5
"""
from __future__ import annotations

import hmac
import ipaddress
import json
import os
import sqlite3
import time
from collections import defaultdict
from contextlib import closing
from dataclasses import dataclass, field
from pathlib import Path
from typing import Callable, Optional

from fastapi import APIRouter, FastAPI, Request
from fastapi.responses import JSONResponse, PlainTextResponse
from starlette.middleware.cors import CORSMiddleware
from starlette.types import ASGIApp, Message, Receive, Scope, Send

from api.pack_manifest_sync import PACK_FILENAMES

LOCALHOST_ORIGIN_REGEX = r"^https?://(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$"
BODY_METHODS = {"POST", "PUT", "PATCH", "DELETE"}
MAX_TRACKED_CLIENTS = 50_000
KNOWN_METHODS = frozenset({"GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"})


def _clock() -> float:
    """Indirection so tests can monkeypatch `hardening._clock` for the app-level limiter."""
    return time.monotonic()


def _env_int(name: str, default: int) -> int:
    raw = os.environ.get(name)
    if raw is None or raw.strip() == "":
        return default
    try:
        return max(0, int(raw))
    except ValueError:
        print(f"[hardening] ignoring non-integer {name}={raw!r}")
        return default


def is_production() -> bool:
    """Fail safe: anything other than an explicit CURBWATCH_ENV=development|dev|test|local is production."""
    return os.environ.get("CURBWATCH_ENV", "production").strip().lower() not in ("development", "dev", "test", "local")


def _env_flag(name: str, default: bool) -> bool:
    raw = os.environ.get(name)
    if raw is None or raw.strip() == "":
        return default
    return raw.strip().lower() in ("1", "true", "yes", "on")


# --------------------------------------------------------------------------------------
# Settings
# --------------------------------------------------------------------------------------

@dataclass(frozen=True)
class Settings:
    rate_limit_enabled: bool = True
    # bucket name -> (refill per minute, burst).  per_min == 0 means unlimited.
    limits: dict = field(default_factory=lambda: {
        "get": (120, 120), "pulse": (6, 6), "reports": (6, 8), "post": (20, 20), "download": (6, 4),
        "ready": (60, 60), "register": (5, 5)})
    readyz_cache_seconds: float = 5.0   # /readyz answers from a cache this long (0 = always recompute)
    reports_per_ip_daily: int = 100   # 0 = off. Enforced durably in SQLite by api/report_guard.py (kept here for reference).
    max_body_bytes: int = 8192
    cors_origins: tuple = ()          # empty -> localhost regex only
    trust_proxy: bool = False
    proxy_hops: int = 1
    metrics_token: str = ""
    required_packs: tuple = ("B",)
    production: bool = False          # Settings() stays permissive for unit tests; from_env() defaults to production

    @classmethod
    def from_env(cls) -> "Settings":
        def pair(prefix: str, per_min: int, burst: int) -> tuple:
            return (_env_int(f"CURBWATCH_RATE_{prefix}_PER_MIN", per_min), _env_int(f"CURBWATCH_RATE_{prefix}_BURST", burst))

        origins = tuple(o.strip().rstrip("/") for o in os.environ.get("CURBWATCH_CORS_ORIGINS", "").split(",") if o.strip())
        packs = tuple(c.strip().upper() for c in os.environ.get("CURBWATCH_REQUIRED_PACKS", "B").split(",") if c.strip())
        return cls(
            rate_limit_enabled=_env_flag("CURBWATCH_RATE_LIMIT_ENABLED", True),
            limits={"get": pair("GET", 120, 120), "pulse": pair("PULSE", 6, 6),
                    "reports": pair("REPORTS", 6, 8), "post": pair("POST", 20, 20),
                    "download": pair("DOWNLOAD", 6, 4), "ready": pair("READY", 60, 60),
                    "register": pair("REGISTER", 5, 5)},
            readyz_cache_seconds=float(_env_int("CURBWATCH_READYZ_CACHE_SECONDS", 5)),
            reports_per_ip_daily=_env_int("CURBWATCH_REPORTS_PER_IP_DAILY", 100),
            max_body_bytes=_env_int("CURBWATCH_MAX_BODY_BYTES", 8192),
            cors_origins=origins,
            trust_proxy=_env_flag("CURBWATCH_TRUST_PROXY", False),
            proxy_hops=max(1, _env_int("CURBWATCH_TRUSTED_PROXY_HOPS", 1)),
            metrics_token=os.environ.get("CURBWATCH_METRICS_TOKEN", ""),
            required_packs=packs,
            production=is_production(),
        )


# --------------------------------------------------------------------------------------
# Token bucket
# --------------------------------------------------------------------------------------

class RateLimiter:
    """Classic token bucket per (client, bucket-name). Not thread-safe by design: it runs on the event loop only."""

    def __init__(self, limits: dict, clock: Optional[Callable[[], float]] = None) -> None:
        self.limits = limits
        self._clock = clock
        self._state: dict[tuple[str, str], list[float]] = {}   # key -> [tokens, last_ts]

    def _now(self) -> float:
        return self._clock() if self._clock else _clock()

    def check(self, client: str, bucket: str) -> tuple[bool, float]:
        """Returns (allowed, retry_after_seconds)."""
        per_min, burst = self.limits.get(bucket, (0, 0))
        if per_min <= 0:
            return True, 0.0
        burst = max(1, burst)
        rate = per_min / 60.0
        now = self._now()
        key = (client, bucket)
        st = self._state.get(key)
        if st is None:
            if len(self._state) >= MAX_TRACKED_CLIENTS:
                self._prune(now)
            st = self._state[key] = [float(burst), now]
        else:
            st[0] = min(float(burst), st[0] + max(0.0, now - st[1]) * rate)
            st[1] = now
        if st[0] >= 1.0:
            st[0] -= 1.0
            return True, 0.0
        return False, (1.0 - st[0]) / rate

    def _prune(self, now: float) -> None:
        """Drop buckets that have refilled completely (they are indistinguishable from a new client)."""
        for key in [k for k, (tok, ts) in self._state.items()
                    if tok + (now - ts) * (self.limits[k[1]][0] / 60.0) >= self.limits[k[1]][1]]:
            del self._state[key]
        if len(self._state) >= MAX_TRACKED_CLIENTS:      # still full of active clients: shed the oldest half
            for key, _ in sorted(self._state.items(), key=lambda kv: kv[1][1])[: MAX_TRACKED_CLIENTS // 2]:
                del self._state[key]


class DailyCounter:
    """Legacy in-memory counter, no longer used for reports (it reset on every restart; see api/report_guard.py for the durable
    SQLite counters). Kept because it is a tested utility.
    Per-client count per UTC day, in memory only (never written to disk, like the bucket table).
    Bounded: stale-day entries are dropped first, then the table is cleared if it is still over the cap."""

    def __init__(self, limit: int, clock: Optional[Callable[[], float]] = None, max_clients: int = MAX_TRACKED_CLIENTS) -> None:
        self.limit, self._clock, self.max_clients = limit, clock or time.time, max_clients
        self._d: dict[str, list[int]] = {}      # client -> [day, count]

    def hit(self, client: str) -> bool:
        """Count one event. False when `client` already used its allowance today (the event is NOT counted)."""
        if self.limit <= 0:
            return True
        day = int(self._clock() // 86400)
        st = self._d.get(client)
        if st is None or st[0] != day:
            if st is None and len(self._d) >= self.max_clients:
                self._d = {k: v for k, v in self._d.items() if v[0] == day}
                if len(self._d) >= self.max_clients:
                    self._d.clear()
            st = self._d[client] = [day, 0]
        if st[1] >= self.limit:
            return False
        st[1] += 1
        return True


def classify(method: str, path: str) -> str:
    if method in ("GET", "HEAD"):
        if path.rstrip("/") == "/readyz":
            return "ready"
        return "download" if path.startswith("/v1/packs/download/") else "get"
    if method == "POST" and path.rstrip("/") == "/v1/pulse/departures":
        return "pulse"
    if method == "POST" and path.rstrip("/") == "/v1/reports":
        return "reports"
    if method == "POST" and path.rstrip("/") == "/v1/installs":
        return "register"
    return "post"


# --------------------------------------------------------------------------------------
# Metrics (aggregate counters only)
# --------------------------------------------------------------------------------------

class Metrics:
    def __init__(self) -> None:
        self.started = time.time()
        self.requests: dict[tuple[str, str, int], int] = defaultdict(int)
        self.duration_sum: dict[str, float] = defaultdict(float)
        self.duration_count: dict[str, int] = defaultdict(int)
        self.rate_limited: dict[str, int] = defaultdict(int)
        self.body_too_large = 0

    def render(self) -> str:
        out: list[str] = []

        def esc(v: str) -> str:
            return v.replace("\\", "\\\\").replace('"', '\\"').replace("\n", " ")

        out += ["# HELP curbwatch_http_requests_total HTTP requests by method, route template and status.",
                "# TYPE curbwatch_http_requests_total counter"]
        for (m, r, s), n in sorted(self.requests.items()):
            out.append(f'curbwatch_http_requests_total{{method="{esc(m)}",route="{esc(r)}",status="{s}"}} {n}')
        out += ["# HELP curbwatch_http_request_duration_seconds Request latency (sum and count) by route template.",
                "# TYPE curbwatch_http_request_duration_seconds summary"]
        for r in sorted(self.duration_count):
            out.append(f'curbwatch_http_request_duration_seconds_sum{{route="{esc(r)}"}} {self.duration_sum[r]:.6f}')
            out.append(f'curbwatch_http_request_duration_seconds_count{{route="{esc(r)}"}} {self.duration_count[r]}')
        out += ["# HELP curbwatch_rate_limited_total Requests rejected with 429 by the rate limiter.",
                "# TYPE curbwatch_rate_limited_total counter"]
        for b in ("get", "download", "pulse", "reports", "post", "ready", "register"):
            out.append(f'curbwatch_rate_limited_total{{bucket="{b}"}} {self.rate_limited.get(b, 0)}')
        out += ["# HELP curbwatch_body_too_large_total Requests rejected with 413.",
                "# TYPE curbwatch_body_too_large_total counter",
                f"curbwatch_body_too_large_total {self.body_too_large}",
                "# HELP curbwatch_uptime_seconds Seconds since process start.",
                "# TYPE curbwatch_uptime_seconds gauge",
                f"curbwatch_uptime_seconds {time.time() - self.started:.0f}"]
        return "\n".join(out) + "\n"


# --------------------------------------------------------------------------------------
# Client IP
# --------------------------------------------------------------------------------------

def normalize_ip(raw: str) -> str:
    """Canonical rate-limit identity: IPv4 as is, IPv4-mapped IPv6 as IPv4, other IPv6 collapsed to its /64
    (a single host normally owns a whole /64, so per-address keys would let it dodge every limit). Non-IPs pass through."""
    try:
        ip = ipaddress.ip_address(raw)
    except ValueError:
        return raw
    if isinstance(ip, ipaddress.IPv6Address):
        if ip.ipv4_mapped is not None:
            return str(ip.ipv4_mapped)
        return str(ipaddress.ip_network(f"{ip}/64", strict=False).network_address) + "/64"
    return str(ip)


def client_ip(scope: Scope, settings: Settings) -> str:
    peer = normalize_ip((scope.get("client") or ("unknown", 0))[0])
    if not settings.trust_proxy:
        return peer
    # Several X-Forwarded-For header lines are equivalent to one comma-joined line (RFC 9110 5.3). Use ALL of them, in
    # order: a proxy appends to the end, so the client-supplied lines can only sit to the left of what the proxy added.
    xff = b",".join(v for k, v in scope.get("headers", []) if k == b"x-forwarded-for")
    parts = [p.strip() for p in xff.decode("latin-1").split(",") if p.strip()]
    # With N trusted proxies each appending the address it saw, the client is the Nth entry from the right.
    # Anything further left is attacker-controlled and ignored.
    if len(parts) >= settings.proxy_hops:
        cand = parts[-settings.proxy_hops]
        try:
            return normalize_ip(str(ipaddress.ip_address(cand)))
        except ValueError:
            pass
    return peer


# --------------------------------------------------------------------------------------
# ASGI middleware
# --------------------------------------------------------------------------------------

async def _send_json(send: Send, status: int, body: dict, extra: Optional[list] = None) -> None:
    raw = json.dumps(body).encode()
    headers = [(b"content-type", b"application/json"), (b"content-length", str(len(raw)).encode())] + (extra or [])
    await send({"type": "http.response.start", "status": status, "headers": headers})
    await send({"type": "http.response.body", "body": raw})


class LimitsMiddleware:
    """Inner layer: body size cap, then rate limit. Pure ASGI so the body is checked before any route runs."""

    def __init__(self, app: ASGIApp, settings: Settings, limiter: RateLimiter, metrics: Metrics) -> None:
        self.app, self.s, self.limiter, self.metrics = app, settings, limiter, metrics
        self._warned_xff = False

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return
        method, path = scope["method"], scope["path"]
        if not self.s.trust_proxy and not self._warned_xff and any(k == b"x-forwarded-for" for k, _ in scope["headers"]):
            self._warned_xff = True    # once per process, no addresses logged
            print("[hardening] WARNING: X-Forwarded-For seen but CURBWATCH_TRUST_PROXY=0. Behind a proxy every client "
                  "shares one rate-limit bucket. Set CURBWATCH_TRUST_PROXY=1 (and CURBWATCH_TRUSTED_PROXY_HOPS).")

        if self.s.rate_limit_enabled and method != "OPTIONS" and path != "/healthz":
            bucket = classify(method, path)
            ok, retry = self.limiter.check(client_ip(scope, self.s), bucket)
            if not ok:
                self.metrics.rate_limited[bucket] += 1
                secs = max(1, int(retry + 0.999))
                await _send_json(send, 429, {"detail": "rate limit exceeded", "retry_after_seconds": secs},
                                 [(b"retry-after", str(secs).encode())])
                return

        if method in BODY_METHODS and self.s.max_body_bytes > 0:
            cap = self.s.max_body_bytes
            declared = dict(scope["headers"]).get(b"content-length")
            if declared is not None:
                try:
                    too_big = int(declared) > cap
                except ValueError:
                    too_big = True
                if too_big:
                    self.metrics.body_too_large += 1
                    await _send_json(send, 413, {"detail": f"request body exceeds {cap} bytes"})
                    return
            # Chunked / undeclared bodies: buffer up to cap+1 bytes, reject if exceeded, otherwise replay.
            buffered: list[Message] = []
            total = 0
            while True:
                msg = await receive()
                buffered.append(msg)
                if msg["type"] == "http.disconnect":
                    break
                total += len(msg.get("body", b""))
                if total > cap:
                    self.metrics.body_too_large += 1
                    await _send_json(send, 413, {"detail": f"request body exceeds {cap} bytes"})
                    return
                if not msg.get("more_body", False):
                    break
            it = iter(buffered)

            async def replay() -> Message:
                try:
                    return next(it)
                except StopIteration:
                    return await receive()

            await self.app(scope, replay, send)
            return

        await self.app(scope, receive, send)


SECURITY_HEADERS = [
    (b"x-content-type-options", b"nosniff"),
    (b"x-frame-options", b"DENY"),
    (b"referrer-policy", b"no-referrer"),
    (b"permissions-policy", b"geolocation=(), camera=(), microphone=(), payment=()"),
    (b"cross-origin-opener-policy", b"same-origin"),
]
CSP = (b"content-security-policy", b"default-src 'none'; frame-ancestors 'none'")
DOC_PATHS = ("/docs", "/redoc", "/openapi.json")   # Swagger UI loads scripts from a CDN, so no CSP there
HSTS = (b"strict-transport-security", b"max-age=31536000; includeSubDomains")


class OuterMiddleware:
    """Outermost layer: security headers on every response (including 413/429/CORS preflight) and metrics."""

    def __init__(self, app: ASGIApp, settings: Settings, metrics: Metrics) -> None:
        self.app, self.s, self.metrics = app, settings, metrics

    def _is_https(self, scope: Scope) -> bool:
        if scope.get("scheme") == "https":
            return True
        if self.s.trust_proxy:
            for k, v in scope.get("headers", []):
                if k == b"x-forwarded-proto":
                    return v.decode("latin-1").split(",")[-1].strip().lower() == "https"
        return False

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return
        started = time.perf_counter()
        status_holder = {"code": 500}
        https = self._is_https(scope)
        path = scope["path"]

        async def send_wrapper(message: Message) -> None:
            if message["type"] == "http.response.start":
                status_holder["code"] = message["status"]
                existing = {k.lower() for k, _ in message.get("headers", [])}
                extra = [h for h in SECURITY_HEADERS if h[0] not in existing]
                if not path.startswith(DOC_PATHS) and CSP[0] not in existing:
                    extra.append(CSP)
                if https and HSTS[0] not in existing:
                    extra.append(HSTS)
                message = {**message, "headers": list(message.get("headers", [])) + extra}
            await send(message)

        try:
            await self.app(scope, receive, send_wrapper)
        finally:
            route = scope.get("route")
            template = getattr(route, "path", None) or "unmatched"   # never the raw path: no id-based label cardinality
            method = scope["method"] if scope["method"] in KNOWN_METHODS else "OTHER"   # clients choose this string
            self.metrics.requests[(method, template, status_holder["code"])] += 1
            self.metrics.duration_sum[template] += time.perf_counter() - started
            self.metrics.duration_count[template] += 1


# --------------------------------------------------------------------------------------
# Readiness / metrics routes
# --------------------------------------------------------------------------------------

def check_db_writable(db_path: Path) -> tuple[bool, str]:
    """Lock-free readiness probe. Never takes a SQLite write lock (the old BEGIN IMMEDIATE probe contended with the real
    writers: pulse and report inserts).  Proves: the file opens read-only through SQLite and answers a query, and the file
    and its directory are writable by permission bits (WAL needs both).  It does NOT prove a write would succeed (a full
    disk or a read-only mount that still reports write bits passes); the first real write surfaces that."""
    try:
        if not db_path.is_file():
            return False, "missing"
        with closing(sqlite3.connect(f"file:{db_path}?mode=ro", uri=True, timeout=1)) as con:
            con.execute("SELECT COUNT(*) FROM sqlite_master").fetchone()
        if not (os.access(db_path, os.W_OK) and os.access(db_path.parent, os.W_OK)):
            return False, "not_writable"
        return True, "ok"
    except (sqlite3.Error, OSError) as e:
        return False, type(e).__name__


def check_packs(packs_dir: Path, required: tuple) -> tuple[bool, str]:
    missing = []
    for code in required:
        fname = PACK_FILENAMES.get(code)
        p = packs_dir / fname if fname else None
        if p is None or not p.is_file() or p.stat().st_size == 0:
            missing.append(code)
    return (not missing), ("ok" if not missing else "missing: " + ",".join(missing))


def build_router(settings: Settings, metrics: Metrics, packs_dir: Callable[[], Path], db_path: Callable[[], Path],
                 clock: Optional[Callable[[], float]] = None) -> APIRouter:
    router = APIRouter()
    now = clock or time.monotonic
    cached: list = []      # [(expires_at, status_code, body)]; one slot per process, so a flood costs one check per TTL

    @router.get("/readyz", include_in_schema=False)
    def readyz() -> JSONResponse:    # sync handler: sqlite/file checks run in the threadpool
        t = now()
        if cached and cached[0][0] > t:
            return JSONResponse(cached[0][2], status_code=cached[0][1], headers={"Cache-Control": "no-store"})
        db_ok, db_msg = check_db_writable(Path(db_path()))
        pk_ok, pk_msg = check_packs(Path(packs_dir()), settings.required_packs)
        ready = db_ok and pk_ok
        body = {"status": "ready" if ready else "not_ready",
                "checks": {"db_writable": {"ok": db_ok, "detail": db_msg},
                           "packs_present": {"ok": pk_ok, "detail": pk_msg}}}
        code = 200 if ready else 503
        if settings.readyz_cache_seconds > 0:
            cached[:] = [(t + settings.readyz_cache_seconds, code, body)]
        return JSONResponse(body, status_code=code, headers={"Cache-Control": "no-store"})

    @router.get("/metrics", include_in_schema=False)
    async def prometheus(request: Request) -> PlainTextResponse:
        if settings.production and not settings.metrics_token:
            return PlainTextResponse("not found\n", status_code=404)      # not exposed in production without a token
        if settings.metrics_token:
            got = request.headers.get("authorization", "")
            want = f"Bearer {settings.metrics_token}"
            if not hmac.compare_digest(got.encode(), want.encode()):
                return PlainTextResponse("unauthorized\n", status_code=401, headers={"WWW-Authenticate": "Bearer"})
        return PlainTextResponse(metrics.render(), media_type="text/plain; version=0.0.4; charset=utf-8",
                                 headers={"Cache-Control": "no-store"})

    return router


# --------------------------------------------------------------------------------------
# Install
# --------------------------------------------------------------------------------------

def install(app: FastAPI, *, packs_dir: Callable[[], Path], db_path: Callable[[], Path],
            settings: Optional[Settings] = None, clock: Optional[Callable[[], float]] = None) -> Settings:
    """Wire everything onto `app`. Call once, right after `app = FastAPI(...)` and before serving.

    Stack, outermost first:  security headers + metrics -> CORS -> body cap + rate limit -> routes.
    CORS sits outside the limiter so 413/429 replies still carry CORS headers and preflights are never throttled.
    """
    s = settings or Settings.from_env()
    if os.environ.get("CURBWATCH_MANIFEST_SIGNING_KEY", "").strip():
        from api.manifest_signing import configured_key, self_check
        self_check(configured_key())   # fail at startup (unusable key, or sign/verify round trip broken), not on the first request
    elif s.production:
        # Fail closed: an unsigned manifest/overrides document is unauthenticated, and clients that pin a key reject it anyway.
        if _env_flag("CURBWATCH_ALLOW_UNSIGNED", False):
            print("[hardening] WARNING: production without CURBWATCH_MANIFEST_SIGNING_KEY (CURBWATCH_ALLOW_UNSIGNED=1): "
                  "manifest and overrides are served UNSIGNED.")
        else:
            raise RuntimeError("production start refused: CURBWATCH_MANIFEST_SIGNING_KEY is not set. Generate one with "
                               "`python -m api.manifest_signing keygen`, or set CURBWATCH_ALLOW_UNSIGNED=1 to accept unsigned documents.")
    metrics = Metrics()
    limiter = RateLimiter(s.limits, clock)
    app.state.hardening = {"settings": s, "metrics": metrics, "limiter": limiter}

    app.include_router(build_router(s, metrics, packs_dir, db_path, clock))
    app.add_middleware(LimitsMiddleware, settings=s, limiter=limiter, metrics=metrics)
    cors_kwargs: dict = dict(allow_methods=["GET", "HEAD", "POST", "OPTIONS"],
                             allow_headers=["Content-Type", "Authorization", "Range", "If-None-Match"],
                             expose_headers=["Retry-After", "Content-Range", "ETag"], max_age=600)
    if s.cors_origins:
        app.add_middleware(CORSMiddleware, allow_origins=list(s.cors_origins), **cors_kwargs)
    else:
        app.add_middleware(CORSMiddleware, allow_origins=[], allow_origin_regex=LOCALHOST_ORIGIN_REGEX, **cors_kwargs)
    app.add_middleware(OuterMiddleware, settings=s, metrics=metrics)
    return s
