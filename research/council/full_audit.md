# Council full-app audit (2026-12-06)

Five read-only reviewers (rules, security/privacy, navigation/car, UI/devices, data/backend/quality) read the code and the shipped pack. None ran the app or a device. "Fixed" means changed in this commit with a test; everything else is open and listed in Masterfile 41i.

## Fixed in this commit
| # | Finding | Fix |
|---|---|---|
| R-H1 | Parked-car verdict followed the selected mission chip, so Quick drop-off hid ASP and overnight rules | `_refreshSessionVerdict` always judges as unattended (`unattended: true`) |
| R-H3 | A meter zone with no metered sign rule was silent; a block with only a meter and no sign rules read plain "OK" | information finding "Meter on this block, hours not in the app's data"; such a block is now "Not sure: no sign data" |
| R-H5 | Ranking treated allowed-but-unsure curbs as equal to checked ones | within a verdict, sure curbs rank before not-sure curbs |
| U-H1 | Disclaimers drawn in white54/white70 on the off-white light surface | palette ink at 78-85% opacity |
| U-H3 | TalkBack could not tell which check a Pass/Fail/Skip button belonged to | button semantics carry the check title |
| S-L1 | `X-Install-Token` followed a cross-host redirect | stripped with the other credential headers |
| S-L2 | Pack download kept writing past the declared size | aborts as soon as it exceeds the signed size |
| S-L3 | Borough code from the server went into a URL path | must be one of B M Q K R |
| D-H3/S-M4 | Public reports confirmed at 3 reporters (below k>=5) | threshold 5; tests updated |
| D-H2 | Weekly ETL refresh skipped flood flags (0 flood blocks) | workflow runs `etl.add_flood_flags`; `verify_pack` fails a full pack with no or empty flood flags |

## Open, by severity (not yet fixed)
HIGH: plate lookup still queries banned nc67-uf89 (owner decision; a no-whitelist gate is blocked until it is removed); alarms planned once with a 24 h horizon and never re-planned (R-H2); car pane, widget and park prompt drop the "Not sure" state (R-H4); truck routing built but not wired (N-H1); iOS navigation has no background modes (N-H2); Start can use a stale route origin (N-H3); CarPlay has no staleness or expiry (N-H4); photo EXIF not stripped when "remember where" is off (S-H1); most UI text is still English outside the verdict hero (U-H2).
MED: Wi-Fi/RTT positioning undeclared in policy and manifest flag contradicts it; car hand-off retention only enforced at next process start; home widget not in policy; departures differencing; crash-log "removed" wording; Google SDK traffic not visible to the ledger; Android Auto host allowlist is the sample list; replayed car actions; car verdict freshness; car distances from map centre; speech hold 8 s and End/mute not stopping speech; getLastKnownPosition age; failed-reroute retry storm; PPPD token mismatch and bus-stop over-match; clergy/press AVO exemption too broad; AVO categorised as no-parking; week strip omits unconfirmed side and hydrant; free time-limit signs not checked against the stay; future arrivals use today's alerts; school-in-session server value unused; holiday tables disagree; flood flags ignore axis_deg (70% of blocks have null bearing); ETL has no ban guard or 2025 floor; verify_pack lacks integrity checks; 13,665 duplicate sign groups in the pack; no tests for session_controller or the nav screen; one wall-clock-flaky test; README dart count not checked in CI.
LOW: see the five reports summarised in Masterfile 41i.

## Not verified by any reviewer
Anything on a device, TalkBack output, real glare contrast, Android Auto host limits, CarPlay (never compiled), the legal position on the clergy/press exemption, meter-suspension holidays and the grace rule, and the stormwater layer licence.
