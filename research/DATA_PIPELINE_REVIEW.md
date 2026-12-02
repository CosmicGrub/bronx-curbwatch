# Data pipeline review (tools/data), 2026-12-02

Scope: MANIFEST.json, secure_data.py, test_secure_data.py, refresh.workflow.yml.draft (all uncommitted when reviewed).
Method: every claim below was re-checked against the live Socrata API or by running the code. Tests: `python3 -m pytest tools/data -q` = 30 passed.

## Known corrections (verified live, not trusted)
| # | Claim | Live result | Status |
|---|-------|-------------|--------|
| 1 | e7gc-ub6z geometry | Geometry column is `the_geom` (Point), 0 null geoms for Bronx. `borough` is upper-case text; BRONX = 25,280. A bounding box leaks Manhattan/Queens ramps. | Already correct (`borough='BRONX'`); regression test added |
| 2 | violation_county multi-spelling | BX 1,765,548 and Bronx 131,523 both present. `in ('BX','Bronx')` is in place; reproduced aggregate byte-identically (same sha256). | Already correct; test added |
| 3 | i6b5-j7bu 'X' | borough_code values Q,B,X,S,M. X = Bronx (276 rows since 2025), B = Brooklyn. ffaf-8mrv also uses X (52,558). | Already correct; test added |
| 4 | Keep ASP .ics ingest | No ingest existed anywhere in tools/data (only a note in tools/gaps/GAPS.md). nyc.gov .ics files for 2024-2027 return 200 with a normal User-Agent; 2028 returns 404. | **Implemented** |

## Findings
| Sev | Finding | Evidence | Fix |
|-----|---------|----------|-----|
| High | Banned datasets nc67-uf89 / qmh3-uvgq were excluded only by a unit test on the static list; nothing stopped a code path from requesting them. | secure_data.py had no guard in D(), q(), source_updated() | `BANNED_IDS` + `assert_not_banned()` in all three; test; workflow guard step |
| High | ASP .ics ingest missing (see 4). | grep | `fetch_asp`, `parse_asp_ics`, host allow-list (www.nyc.gov only), size cap, per-year raw sha256, freshness check, manifest entry `asp_calendar` |
| Medium | Raw pages were checkpointed to `.parts/` BEFORE `clean_rows`, so PII columns of pii=True sets (permit applicants/owners) sat on disk, and survived an interrupted run. Forbidden-field check ran only after the write. | old `fetch_pages` wrote `rows` then `assemble` cleaned | Clean before write; checkpoint stores `{n_raw, rows}`; test greps checkpoints for PII/plate strings |
| Medium | No run lock. Two concurrent runs shared `.parts/` and one crashed (FileNotFoundError on rename; reproduced by accident during my smoke test). | /tmp smoke log | `flock` on `<out>/.lock`; test |
| Medium | `--refresh` was parsed but never used. | grep `a.refresh` | Now re-pulls only keys flagged by `check()` (including asp_calendar) |
| Low | Checkpoint file handles leaked; resume tolerated corrupt state.json badly. | code | with-blocks, corrupt state treated as mismatch |
| Low | Weekly check always exits 2 because 311/crash/permit feeds update daily (live today: 311). | live `--check` | Documented in workflow header; not "fixed" because it is correct behaviour |

## Workflow draft (refresh.workflow.yml.draft)
- Secrets: none used; only the default GITHUB_TOKEN, passed through `env:` (not interpolated into scripts). Issue body contains only our own dataset keys and dates.
- Permissions: was workflow-level `issues: write`; now `permissions: {}` at top, job-level `contents: read` + `issues: write`. `persist-credentials: false` on checkout.
- Pinning: actions pinned to commit SHAs resolved via `git ls-remote` on 2026-12-02 (checkout v4 11d5960a..., setup-python v5 a26af69b..., upload-artifact v4 ea165f8d...). pytest pinned to 8.3.4. These are the current v4/v5 tag targets, which I could not cross-check with the GitHub API (no repo access in this session); re-resolve when bumping.
- Banned datasets: the workflow only runs `--check` (metadata `api/views` calls plus the .ics), never row downloads, and a "Banned-dataset guard" step fails the job if either ID appears in DATASETS or the manifest.
- Added: label creation so `gh issue create --label` cannot fail on a fresh repo.
- Still a draft: copy to `.github/workflows/` to enable (outside my scope).

## Verified reproducibility
Re-pulled live: ramps_status, dob_permits, street_closure_history, street_closures, resurfacing, parking_violation_agg. Row counts and sha256 match the committed MANIFEST.json exactly. Aggregate output has only street_name, violation_precinct, violation_code, month, n; min n = 5. dob_permits rows contain no applicant/owner/license columns.

## Remaining / caveats
- 398,664 FY2026 parking rows have NULL violation_county; about 11,000 of them carry Bronx precincts (40-52). They are excluded (about 0.6 percent). Including them would change the filter fingerprint and need a full aggregate refresh, so I left it as a decision for the lead.
- `job_filing_name` in pkdm-hqz6 looks like a filing ID in samples (not a person), so not stripped; re-check if the schema changes.
- ASP .ics covers holidays only; weather/emergency suspensions are not machine-readable (see tools/gaps/GAPS.md K9). 2027 file has a New Year's entry dated 2027-12-31 as published.
- Licence strings remain "terms not re-verified".
- Data lake files are not committed; only the manifest is. I did not run the full 311 / planimetric pulls.
- No PDF is required for this review (internal engineering note); the lead can build one if the doc set convention demands it.
