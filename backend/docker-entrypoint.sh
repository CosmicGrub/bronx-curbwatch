#!/bin/sh
set -e
if [ "$(id -u)" = "0" ]; then
  mkdir -p "${CURBWATCH_PACKS_DIR:-/data/packs}" "$(dirname "${CURBWATCH_PULSE_DB:-/data/pulse/pulse.db}")"
  chown -R app:app /data
  exec setpriv --reuid=10001 --regid=10001 --clear-groups "$@"
fi
exec "$@"
