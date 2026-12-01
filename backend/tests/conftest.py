"""Test defaults. The pre-existing API tests fire dozens of POSTs from one client within a second, which the production
rate limits would (correctly) reject, so the limiter is switched off for the shared app instance. Behaviour of the
limiter itself is covered in test_hardening.py with dedicated apps and a fake clock."""
import os

os.environ.setdefault("CURBWATCH_RATE_LIMIT_ENABLED", "0")
os.environ.pop("CURBWATCH_MANIFEST_SIGNING_KEY", None)
os.environ.pop("CURBWATCH_METRICS_TOKEN", None)
