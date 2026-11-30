# Bronx CurbWatch: Changelog (canonical)

Amend in place; newest first. Each entry maps to a node in `curbwatch-architecture.svg` (tag in brackets).

## 0.1.0 · 2026-11-30 · Initial full build
- [ETL] Socrata ingest, sign parser, pack schema v3, fixture mode, manifest.
- [API] FastAPI overrides, packs, delta, pulse; TTL cache; 15 tests.
- [ENGINE] Pure rule evaluator with mission semantics, grace, fit, hydrant, truck rules, permits, stadium lockout.
- [STORAGE] Local curb DB; HMAC hardware-locked vehicle profile.
- [LOCATION] GPS + LinkNYC RSSI/RTT fusion with ambiguity flag and 1-tap flip; Bluetooth auto-pin; meter drift guard.
- [OCR] Receipt, paper-sign and summons parsing; 7-point defect audit; $350 boot/tow shield (configurable defaults).
- [SESSION] Orchestrator: alarms, car UI sync, departure pulse, pack sync.
- [UI] Lock sheet, map HUD, inspector, ASP shuffle assistant, vault, dispute PDF/CSV.
- [ANDROID] Car App Library service, screens, receivers (uncompiled).
- [IOS] CarPlay scene delegate (uncompiled).
- [TESTS] 56 Flutter tests; `flutter analyze` clean.
- Known limits: see Masterfile section 6.
