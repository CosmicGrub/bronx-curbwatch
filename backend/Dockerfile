# Production image for the CurbWatch API. Build context is backend/.
#   docker build -t bronx-curbwatch-api backend
# Runtime dependencies only (requirements.txt); tests use requirements-dev.txt and are not shipped.
# Pinned by digest (multi-arch index digest of python:3.12.8-slim-bookworm, read from Docker Hub on 2026-12-02). The tag is kept for
# humans; the digest is what is pulled. To update: pull the new tag, copy its index digest, re-run the tests
# (tests/test_dockerfile_pin.py and `python scripts/check_dockerfile_pin.py` fail on an unpinned or placeholder base image).
FROM python:3.12.8-slim-bookworm@sha256:2199a62885a12290dc9c5be3ca0681d367576ab7bf037da120e564723292a2f0

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    CURBWATCH_PACKS_DIR=/data/packs \
    CURBWATCH_PULSE_DB=/data/pulse/pulse.db \
    CURBWATCH_ASP_CALENDAR_JSON=/app/data/asp_calendar.json

WORKDIR /app

COPY requirements.txt requirements.lock ./
RUN pip install --no-cache-dir --require-hashes -r requirements.lock

RUN groupadd --system --gid 10001 app \
 && useradd  --system --uid 10001 --gid app --home-dir /app --shell /usr/sbin/nologin app \
 && mkdir -p /data/packs /data/pulse \
 && chown -R app:app /data

COPY --chown=app:app etl ./etl
COPY --chown=app:app api ./api
COPY --chown=app:app data ./data
COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod 0755 /usr/local/bin/docker-entrypoint.sh

VOLUME ["/data"]
EXPOSE 8000

# Liveness only (/healthz). /readyz is for the load balancer: it is 503 until a pack exists, and a restart would not fix that.
HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
  CMD ["python", "-c", "import os,sys,urllib.request; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:%s/healthz' % os.environ.get('PORT','8000'), timeout=3).status == 200 else 1)"]

# The entrypoint starts as root only to fix ownership of a freshly mounted volume (Fly/Render mount volumes as root),
# then drops to uid 10001 before exec'ing the server. If the container is started with --user, it just execs.
# --no-proxy-headers: client IPs are handled by api/hardening.py (CURBWATCH_TRUST_PROXY), not uvicorn.
# --no-access-log: the default access log records client IPs; /metrics covers request counts.
ENTRYPOINT ["docker-entrypoint.sh"]
CMD ["sh", "-c", "exec uvicorn api.main:app --host 0.0.0.0 --port ${PORT:-8000} --workers ${UVICORN_WORKERS:-2} --no-proxy-headers --no-access-log"]
