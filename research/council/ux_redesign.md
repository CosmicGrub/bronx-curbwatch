# UX council review (2026-12-07): intuitive UI and UX

Three reviewers (flow and clutter, driving and large screens, accessibility and plain language), read-only, code read but nothing run. Findings below are their words condensed; they are proposals, not built.

## What is wrong today
- 18 tappable controls on first launch, about 25 while parked. The right rail is 8 icon-only buttons; theme and map view change state by cycling an icon. The search panel (the main action) shares the bottom with the Park button.
- No answer is visible at launch: the verdict exists only after tapping a dot and opening the sheet. The top of the screen shows a plate lock, not an answer.
- One verdict, four vocabularies: hero (Yes / Until 4:30 PM / No), labels (No restriction found / Restricted soon / No parking), the 20-page guide (allowed / restriction soon), and the parked card. The parked card can show green while the sheet says Not sure.
- "Not sure" reuses the restricted icon, so it is not a distinct shape. "Until 4:30 PM" hides the Yes/No word and is ambiguous (rule end or leave time).
- Hero text scales with the font and clips at 1.6x; reasons are cut at 140 characters mid-sentence; rule names are jargon (No Standing, Metered / Time-Limited, ASP, Spot sniper).
- Driving mode only enlarges two fonts; all controls stay. Car lists show up to 6 rows of 3 lines (Android Auto) and 12 places (CarPlay).
- Fold inner and Tab get a width cap, not a layout. No posture (half-folded) support.
- Mission is invisible state: dot colour depends on it, nothing on the map says which is active; "Park" reads as an action.
- The 20-page tour is marked seen before it shows, so a skipped tour never returns.

## Design
1. One answer per state. Idle: a single pill for the nearest curb (Yes / Yes, but / Not sure / No) built from the same summary object as the sheet. Browsing: best legal curb near the destination at the arrival time. Parked: "Safe until X" or "Move in 42 min (4:30 PM)", large, with I left. Driving: one answer, one action.
2. Three modes instead of nine buttons: Park, Find a spot, My car. Mission (load, drop-off, sniper) is asked inside Find, not on the main screen.
3. Right rail becomes Locate plus Layers. Layers holds zones, transit, theme, map view, follow. Drive and walk move into search results and the My car card. Vault moves under settings.
4. One bottom sheet with three heights (peek: answer and one action; half: why and week strip; full: planner, report, 311). Replaces the panel plus inspector split.
5. Four banners collapse into one status row.
6. Verdict system never relies on colour: word first, then icon shape, then border, then colour. Yes = round check, solid; Yes, but = hourglass, dashed; Not sure = question mark, dotted, its own neutral hue; No = slashed octagon, thick.
7. Time rule: "Move in 42 min (4:30 PM)" under 3 hours; clock plus weekday beyond; "Move now. It was 4:30 PM." when passed; never "Until". Countdown announced to TalkBack only at 30, 10 and 5 minutes.
8. Why template at grade 6: "[Rule in plain words] [time or place]. [What to do]." Two sentences maximum, never cut with an ellipsis, exact sign quote only under More detail. Plain terms replace jargon.
9. Driving mode switches on by speed (about 5 mph, to be tested) or when a car session connects: one answer and one action, everything else hidden, no text entry. End needs a long press. Car lists cap at 3 rows (Android Auto) and 5 places (CarPlay), one line each, age shown only when stale.
10. Fold and Tab: a real two-pane layout (sheet content left, map right, camera padded) and a half-folded layout (map above the hinge, answer and actions below). Cover screen keeps the thumb-reach single pane.
11. First run: three cards (dot colours, the lock, I parked here) instead of 20 pages; a re-open link; seen flag set after it shows.
12. Errors always give the Not sure shape plus a Retry; never a bare Error, never Yes when data is missing.

## Build order (comprehension gain per effort)
- Wave G (words and answer): one vocabulary and a fourth verdict state with its own icon; time rule; why template; session card uses the same summary as the sheet; idle nearest-curb pill; rename Park mission and the Drive map view; l10n for the hard-coded strings; tests for icon uniqueness, 1.6x overflow, no ellipsis in reasons, TalkBack order.
- Wave H (layout): Locate plus Layers; Car menu on the parked card; banner row; three-height sheet; 3-card first run.
- Wave I (driving): automatic driving mode, car list caps, trimmed Android Auto pane, End behind long press, voice "park here".
- Wave J (large screens): two-pane, half-folded, Tab landscape.
Each wave adds Field Test checks and goes through the council before build.

## Open questions for the owner
- Rename the mission "Park" and the four answer words in all 7 languages needs reviewers; machine translation stays marked unreviewed.
- Speed threshold for automatic driving mode is a guess until tested in the car.
- Voice command needs an Android intent and an Apple Siri shortcut (Apple account still blocked).
