"""Test defaults. The pre-existing API tests fire dozens of POSTs from one client within a second, which the production
rate limits would (correctly) reject, so the limiter is switched off for the shared app instance. Behaviour of the
limiter itself is covered in test_hardening.py with dedicated apps and a fake clock.

Production-safe defaults (CURBWATCH_ENV=production, install tokens required, segment ids validated against a pack) would break
the older tests that use made-up ids and no token, so an autouse fixture relaxes them for those tests only. Tests that exercise
the controls request the `strict_guard` and/or `strict_catalog` fixtures (see test_security_controls.py), which leave the real
production behaviour in place."""
import os

os.environ.setdefault("CURBWATCH_RATE_LIMIT_ENABLED", "0")
os.environ.setdefault("CURBWATCH_ENV", "development")
os.environ.pop("CURBWATCH_MANIFEST_SIGNING_KEY", None)
os.environ.pop("CURBWATCH_METRICS_TOKEN", None)
os.environ.pop("CURBWATCH_REPORT_SECRET", None)

import pytest  # noqa: E402


@pytest.fixture(autouse=True)
def _relaxed_report_controls(request, monkeypatch):
    import api.main as m
    from api import report_guard
    if "strict_guard" not in request.fixturenames:
        monkeypatch.setattr(m, "GUARD", report_guard.ReportGuard(secrets_list=["test-only-secret"], token_required=False))
    if "strict_catalog" not in request.fixturenames:
        monkeypatch.setattr(m, "SEGMENTS", report_guard.AllowAllCatalog())
    monkeypatch.setattr(m, "ADMIN_TOKEN", "test-admin-token")


@pytest.fixture
def strict_guard():
    """Request this to keep the real report guard (tokens required) instead of the relaxed test default."""


@pytest.fixture
def strict_catalog():
    """Request this to keep the real segment-id validation instead of the allow-all test default."""
