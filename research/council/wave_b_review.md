# Council review of Wave B (2026-12-06)

Read-only static review by the Security Council reviewer. Nothing was run by the reviewer; the main session ran the analyzer and the full test suite afterwards.

## Findings and what was done

| # | Severity | Finding | Resolution |
|---|---|---|---|
| 1 | High | "Shred this session" left the session row (exact position, plate) and so the data export still had it | Added `LocalCurbDb.deleteSession`; shred now deletes photo files, vault rows, then the session row |
| 2 | Medium | Shredding an active session left it half-deleted and a later Flip could re-save the record | Shred refuses while that car is still parked |
| 3 | Medium | Shred had no confirmation, failure mid-way left stale UI | Confirm dialog; files first; reload in `finally`; error snackbar |
| 4 | Medium | Mock-location flag was a global read for supplied positions too | Flag is reset and read only for the fix read in the same `resolve` call; supplied positions carry none |
| 5 | Medium | Untrusted fix still reported confident result; only opposite-curb pairs flagged | Confidence capped at 0.3 when untrusted. NOT done: skipping heading-based auto side when mocked, and mock handling on one-way streets (no opposite curb to flip to). Field check text no longer claims more than is built |
| 6 | Low-Medium | Shared copy still pinned the car by time and move-by | Parked-at and move-by times removed from the shared copy; note under the button says what is left out |
| 7 | Low | "Replay inputs" are save-time values, not a true replay (no engine version, anchor flag) | Documented as limit. Not fixed |
| 8 | Low | Test gaps | Added dataFor replay test, negative share tests, exact-limit and confidence tests, source-level shred wiring test. Still no widget test for the vault share/shred buttons |

## Checked and found fine
Share and shred are reachable only through the vault gate; relock closes open sheets; vault CSV has no coordinates; photo store is encrypted and delete removes the file.

## Not verified
Whether Android auto-backup copies the database, whether earlier export zips linger on disk, geolocator `isMocked` behaviour per Android version, Finding.detail contents.
