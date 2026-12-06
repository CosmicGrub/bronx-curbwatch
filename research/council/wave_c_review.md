# Council review: Wave C (stay-aware search, meter cost, wait-then-park)
Read-only review of the diff by a council agent; it ran no tests. Findings, ranked, with what was done.

1. HIGH wait freshness used `OverrideState.fetchedAt`, which is re-stamped at launch from cache. FIXED: gate on persisted `overridesCheckedAt`, `fromServer`, `!refreshFailed`, no future stamps.
2. HIGH back-to-back rule (grace/soft/no-standing right after) read as allowed at +1 min. FIXED: re-check at +1 and +6; refuse on grace, hard, or soft start within 30 min.
3. HIGH re-check estimator lacked paper signs beyond the stay/mission horizon. FIXED: `minHorizon` = max wait + 70 min.
4. MED invented 120-min limit; free time-limit signs labelled metered. FIXED: `MeterPlan.limitKnown`, `isPaid`.
5. MED single meter window; inverted window read as free; minute truncation. FIXED: unclear kind, "first meter period only" on next-day stays, round up.
6. MED `setStay` could drop a pending geocoding search; stale waits/costs shown. FIXED.
7. MED displayed minutes went stale; results waited on wait pass. FIXED: wall-clock time shown; results published first.
8. LOW second vault read per search. DOCUMENTED, not changed.
9. LOW subtitle overclaimed; limit text stated flatly. FIXED.
10. Privacy: stay not persisted or logged. No finding. Not verified: whether replay inputs of a later park record carry the stay.

Not verified by the reviewer: evaluator internals (overnight `windowEnd`, ASP). Nothing device-tested.
