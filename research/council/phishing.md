# Security Council: Anti-phishing / social-engineering SME review

Scope: defensive review of `research/IDEAS_BEYOND_THE_BOX.md` against the code in `mobile/` (read 2026-12-03). No code was changed. No mutation testing applies: nothing in these ideas is built, so there are no scores to report and none are invented.

## 0. What I verified in the real code (baseline)

Verified by reading files:
- **No inbound deep links today.** `AndroidManifest.xml` has exactly one VIEW-style filter set on `MainActivity`: MAIN/LAUNCHER and the Health Connect rationale action. No `android:scheme`, no `android:host`, no `app_links`/`uni_links` use. `MainActivity` is `exported=true` (required for launcher). The alias `ViewPermissionUsageActivity` is protected by a system permission. Receivers are `exported=false`, except the Android Auto `CurbWatchCarAppService` (exported, standard for car apps).
- **Outbound links are few and mostly well pinned.** `ReservationLinks.open` (reservation_links.dart) enforces https + host allow-list (SpotHero, ParkWhiz) before launching. `ParkNycHandoff` uses fixed Play/App Store/parknycapp.com URLs, and its comments record verification that a look-alike "ParkNYC: Street Parking" app was deliberately avoided. `Report311Type.url` builds `portal.311.nyc.gov/article/?kanumber=` from a fixed enum. `tow_pound.dart` links are constants on nyc.gov and portal.311.nyc.gov. Maps links in `walk_back.dart` and `car_missing_screen.dart` carry only numeric coordinates or a static pound address.
- **Gaps in that pinning.** `openExternalUrl` (report_311_sheet.dart) and the raw `launchUrl` calls in `car_missing_screen.dart` and `walk_back.dart` have no scheme or host check. Safe today only because every caller passes a constant. Pinning is per call site, not central.
- **Clipboard.** Writes: 311 hand-off (street, cross streets, block-centre coordinates), ParkNYC zone digits (validated `^\d{4,8}$`), settings JSON export. Read: Settings "paste" import only, on an explicit button tap. `importJson` caps size, requires `app == exportApp`, validates version, repairs bad values, and refuses to import `quietAppliesToCritical=true` (good: a pasted blob cannot silence critical alerts). Plate, photos and tickets are not in the export.
- **311 status text.** `lookup311` accepts only 7 to 10 digits (`Sr311Number.normalize`), so the SoQL `$where` cannot be injected. The agency's `resolution_description` is shown verbatim in a `SelectableText` (plain text, not auto-linked). Good.
- **Notification payloads** are `session:<id>:<kind>`; widget PendingIntent uses `FLAG_IMMUTABLE`.
- **Could not verify:** whether Car App Library host validation is left at the release default (no sideload allow-list); how `main.dart` routes notification payloads (I did not trace every consumer); live behaviour of any proposed feature (nothing built).

## 1. Verdicts per idea

### D1: `bronxcurbwatch://park`, Routines, NFC sticker. Verdict: CHANGE
Strongest objection: a custom scheme is claimable by any app (no ownership verification, unlike Android App Links), and a link or NFC tag that triggers a state-changing action is a classic confused-deputy. Concrete attacks:
1. A web page, SMS, QR code or a stranger's NFC sticker fires `bronxcurbwatch://park`. The app records a "parked here" pin and schedules alarms. Harm: a false parked location (the owner later walks to the wrong place), or drained trust.
2. A malicious sticker placed over the owner's own dash sticker (tag swap) with a payload like `park?lat=..&lng=..&side=..` plants a chosen spot with a fake legal verdict.
3. Another installed app registers the same scheme and intercepts the owner's own Routine launch, learning when and where the owner parks (it only needs to receive the intent).
Fixes:
- Make the link carry **no parameters**. `bronxcurbwatch://park` means only "open the park-here screen"; the app takes its own fresh GPS fix itself. Ignore every query parameter, fragment and extra.
- **Never auto-commit from an external entry.** Landing shows a confirmation card ("Save your car's position here? [Save] [Cancel]") with the fix and accuracy. One tap, no new risk (the person is looking at the phone). This also defeats browser-triggered and sticker-swap attacks.
- Rate-limit external-entry actions (for example one per 60 s) and log each with its source (intent referrer, NFC vs VIEW) in the existing diagnostic log.
- Prefer routes that do not use a custom scheme at all: **app shortcuts** and a **Quick Settings tile** (D2) are launched by the system for your package only, and a Routines action can target an app shortcut or "open app" without any URL. Document those as primary; keep the URL as secondary.
- If a URL is kept, set `android:autoVerify` App Links only if a host is ever owned (not now); otherwise accept the scheme is spoofable and rely on the confirmation card.
- NFC: prefer NDEF records that write an **Android Application Record (AAR)** for the package, so another app cannot be the target. Warn in the Settings page that tags can be swapped and that the app will always ask to confirm. Write tags read-only (lock them) and suggest placing them where tampering is visible.
- Manifest: a dedicated, non-launcher activity-alias or intent filter with `android:exported="true"` only for that scheme; `taskAffinity`, `excludeFromRecents` and no `grantUriPermission` are not needed; do not add the BROWSABLE category unless a web link is wanted (without BROWSABLE, browsers and most messengers will not fire it; Routines and NFC still can). I recommend **no BROWSABLE**.
Verified vs not: verified no current inbound link or filter exists. Could not verify Samsung Modes and Routines' exact action types on the Fold 5; that must be tested on the device.

### C7: Exported-component audit test. Verdict: KEEP, move earlier
It is the right control. Add: fail on any new `<data android:scheme>`, any `BROWSABLE` category, any `exported="true"` beyond an allow-list, and any `PendingIntent` lacking `FLAG_IMMUTABLE`. Do this before D1, not after.

### D4: Share to passenger or valet card. Verdict: CHANGE
Strongest objection: this is the idea most useful to a social engineer. The share output is a message the owner sends and the recipient trusts. (a) A location link in a message is personal data (home, work, where the car sleeps); (b) a "valet card" with plate, location and a phone number is exactly what a thief or a fake valet wants; (c) if the link is a tappable `bronxcurbwatch://` URL, a recipient (or an attacker who copies the format) can send look-alike links; (d) a spoofed "your car is parked at..." message from an attacker to the owner can lure them somewhere.
Fixes:
- Share **plain text and a standard `geo:` or Google Maps link built from coordinates only**; never a custom-scheme link, never the plate, never the vault ticket data. The share sheet already sends only what the person chooses; keep that and add a preview screen showing the exact text before the sheet opens.
- Round or offer coarse position ("near 161st and Walton") as the default, with exact as an explicit toggle.
- Valet card: no plate by default, no home address, expiring wording ("valid until the move-by time" is text only, it cannot be enforced), no QR that deep-links back into the app. If a QR is wanted, it must encode only a plain-text note.
- The app must **not parse inbound shares or clipboard text from others** as park links (no "tap to import a friend's spot" feature).
- Remind in UI: the app never asks anyone for money or a code through this card.
Verified vs not: share_plus use exists for PDFs, CSV, zip, settings JSON (dispute_exporter.dart, privacy_section.dart, settings_registry.dart). No text-position share exists yet. Whether Samsung's share sheet previews the text could not be verified.

### F3: "Why was I ticketed?" explainer. Verdict: CHANGE
Strongest objection: ticket and payment scams are the prime fake-notice vector in NYC ("unpaid parking ticket" texts and fake pay-now pages). An in-app feature that accepts a pasted or photographed ticket and then offers "pay" or "dispute" links makes the app a trusted launch pad that attackers can imitate, and a pasted fake notice could be "explained" as real, giving it legitimacy.
Fixes:
- The explainer must explain a **code**, never validate a **notice**. Do not say "this ticket is real". Add a standing line: "CurbWatch cannot tell whether a message or paper is genuine. The city never asks you to pay by gift card, cash app, or a text link."
- If the input is a pasted text/URL (not a photo of a paper summons), detect URLs and show a **scam warning card** instead of explaining: official payment is only at the NYC Department of Finance site (nyc.gov/finance) or the NYC Pay-or-Dispute portal; never follow a link in a text. Verify the current official domains before shipping.
- Link out only to a **fixed, pinned set** of nyc.gov Finance URLs, defined in one constants file, never a URL derived from the OCR'd or pasted text.
- OCR/ML Kit output is attacker-controlled text: render as plain text, never auto-link, never feed to `launchUrl`, cap length.
- Keep the existing rule: no summons dataset.
Verified vs not: no explainer code exists. I did not verify current NYC DOF official payment domains on the web in this pass; ship-blocking verify item.

### F4: 311 loop (prefilled report). Verdict: KEEP, harden
This is already built conservatively (hand-off only, fixed article numbers, "CurbWatch does not file"). Risks: the clipboard holds block coordinates until overwritten (any app with clipboard access on Android 12 and older, or a clipboard-snooping app, could read it; Android 13+ shows a toast and hides sensitive content only if flagged); and a lookalike 311 page is unlikely to be reached because the URL is constant.
Fixes: set the clipboard item as sensitive where the API allows (Android 13 `ClipDescription.EXTRA_IS_SENSITIVE` through a small platform channel) or auto-clear after ~2 minutes; route `openExternalUrl` through one pinned allow-list (portal.311.nyc.gov, nyc.gov, play.google.com, apps.apple.com, www.parknycapp.com, www.google.com/maps, maps.apple.com, spothero.com, www.parkwhiz.com) so a future caller cannot pass an arbitrary URL; keep the saved-311 lookup digits-only.
Also: **the "photo of a missing or unreadable sign" prefill must not attach the photo automatically anywhere**; the user attaches it in the 311 form.

### A9: Sign scanner. Verdict: CHANGE
Strongest objection: the camera reads text from the world. A sticker or hand-made fake sign ("Parking OK until midnight", or a QR code beside a real sign linking to a fake pay page, the well-documented "quishing" attack on parking meters) feeds attacker text into the verdict or a link action.
Fixes: scanner output may only **flag a disagreement** with the pack and never override or soften a restriction (it can only make the verdict more cautious, never less); never decode or open QR codes and URLs from the camera; show "we read this text; the sign's physical authenticity is not checked"; keep text plain; keep the existing "street sign always rules" banner.
Add a safety warning: if the app ever shows a payment-looking QR, say that stickers on meters and signs have been used to steal card data; use only the ParkNYC app or the meter itself.
Verified vs not: ML Kit exists in the app (stated in the ideas file); I did not audit its network behaviour (open item M3 stands).

### F2: Local Knowledge Layer / crowd notes. Verdict: DEFER (agree with the "blocked on backend" note), with conditions
Strongest objection: k>=5 matching notes defends against a lone liar but not against a **Sybil** attacker (a business, a tow operator, or a feud) who can submit five notes. With no accounts (a stated principle), nothing ties notes to distinct people. Poisoning here has real harm: "this block is fine to park" tricks users into tickets/tows; "no parking here" lets someone keep a space for themselves. Notes also invite spam, doxxing ("Mr X's car always...") and links.
Fixes if ever built: free text is forbidden; use a **fixed menu of structured tags** (for example "sign missing", "sign unreadable", "construction"), no links, no names, no plates; notes may only **raise caution**, never lower a restriction or turn a red or amber verdict green; show them as "other people noted" with a date and decay; rate limits via blind-signed tokens as C8 already says; server-side bounds per area and per epoch; a visible "report this note" path; moderation story before launch. Treat the entire layer as a hint display, never an input to the verdict engine.

### B1: Film shoots and permitted-event feeds. Verdict: KEEP, with data-integrity controls
Strongest objection: the data comes from a public portal fetched over the network, so tampering in transit is covered by TLS, but the app currently trusts the content of whatever the source returns. A bad row (the portal's own errors, or the app's pack builder pulling a poisoned file) could mark many blocks "caution" (alert fatigue) or, worse, a fetch failure could silently show nothing.
Fixes: host pinned to `data.cityofnewyork.us` only; schema check, date-range sanity, bounded row counts, bounded text length, plain-text rendering; "caution" only (never "legal") and never downgrade a standing restriction; stale feed shows "not checked"; keep it behind the existing "2025/2026 rows only" rule. Do not render any free-text field from permit data as a link. Dataset ids must be verified before coding (already marked verify).
Note: honest limit, a malicious insider in the source dataset cannot be defended in-app; the caution-only design limits the harm to nuisance.

### B2: Snow routes / flood zones. Verdict: KEEP (same controls as B1)
### B3, B4, B5, A1-A8, A10-ish. Verdict: KEEP, no phishing surface of note
Exception: **A1 arrive-and-park** and **A5 errand chain** take a destination string; if destinations can be set from a shared link or an incoming intent, that is an injection route (a "destination" that is attacker text or coordinates). Fix: destinations only from the in-app search box or map taps, never from an external intent. Geosearch (`geosearch.planninglabs.nyc`) results are third-party text; render as plain text.

### A6 cost-aware ranking. Verdict: KEEP
Shows meter rates from the pack with a date; add "pay only through ParkNYC or at the meter".

### A7 move-by notification / Live Updates. Verdict: KEEP
Notification text is built from local data only. Keep `FLAG_IMMUTABLE` and payload parsing strict (`session:<id>:<kind>` against known kinds; unknown ignored).

### C1 network ledger; C2 offline basemap. Verdict: KEEP
Direct anti-phishing win: a host allow-list in one client also covers the outbound **link** launcher (see missing protection 1). C2 removes tile-host trust.

### C3, C4, C6, C10. Verdict: KEEP
C4 verdict receipts: a chained, signed record is only as honest as its display; add the line "records what the app showed, not that the sign matched". C10 prevents a spoofed location from producing a confident verdict.

### C8 anonymous contribution; C9 transparency log. Verdict: DEFER (blocked anyway). Same Sybil concerns as F2.

### D2 shortcuts/tile; D3 voice; D5 haptics. Verdict: KEEP (preferred over URL). Voice: assistant phrases such as "where did I park" return data only, never open arbitrary links.

### E1-E6. Verdict: KEEP. E4 "drag a parked-car card into another app as text" is a share path: apply D4 rules (no plate, coarse by default). E3 DeX/keyboard: no additional surface.

### F1 open data export. Verdict: KEEP; ensure the export contains no user data. F5 health page: static, no inbound content.

### Section 8 bigger bets
- #1 federated sign-match bits: Sybil/poisoning as F2; DEFER.
- #4 car as a sensor: remote-signal spoofing (a spoofed Auto channel is unlikely) but closures reported from drivers is an abuse vector; DEFER indefinitely.
- #5 shared privacy ledger with the Wi-Fi app: keep a strict boundary; a shared deep link between apps would add an exported surface. Use explicit, signed Intent only.

## 2. Outbound links and clipboard: findings table

| Where | Behaviour | Risk | Action |
|---|---|---|---|
| `report_311_sheet.dart` `openExternalUrl` | no scheme/host check | any future caller can open anything | central allow-list |
| `car_missing_screen.dart` `_open` | raw `launchUrl` with constant URLs | low now, bypasses `openExternalUrl` and its crash-log path | route through the shared opener |
| `walk_back.dart` `openDirections` | numeric coordinates only | low | keep; unit test that only digits/dots/commas can enter |
| `reservation_links.dart` | https + host allow-list | good | extend pattern to all |
| SpotHero URL | parameters unverified (noted in code) | none security-wise | n/a |
| ParkNYC store links | constant; lookalike avoided | good; Play package id check recorded | add a test pinning the package id and host |
| Clipboard: 311 block text, zone digits | no clear | readable by other apps until overwritten | mark sensitive / timed clear |
| Clipboard read: settings import | tap only; strict validation | low | keep; also show a diff preview of what will change before applying |
| `queries` for https/geo | broad https visibility | small fingerprinting surface | acceptable |

## 3. Missing protections (not in the ideas file)

1. **One central URL opener with an allow-list and a unit test** that fails if any file under `lib/` calls `launchUrl` directly. This is the outbound analogue of C1/C7; add to wave A.
2. **External-entry policy**: every inbound path (URL, NFC, shortcut, routine, widget, notification tap, share-in) lands on a confirmation screen and never mutates state or opens links by itself.
3. **No inbound text parsing**: the app must never auto-act on clipboard, share-in or SMS content (explicitly ban a future "paste a friend's spot").
4. **Scam-awareness copy**: a short, static, dated "what the city will and will not do" card near the ticket vault, payment hand-off and 311 flow (city never asks for gift cards or payment via text link; pay only at nyc.gov/finance or ParkNYC). Verify current official domains before writing it.
5. **Plain-text rendering rule** for all third-party strings (311 resolution text, geosearch labels, permit descriptions, OCR output, crowd notes): no auto-linking, bounded length, control-character stripping, bidirectional-override stripping (a hidden RTL override can disguise text).
6. **Sensitive clipboard handling** (flag as sensitive on Android 13+, timed clear for location text).
7. **NFC tag hygiene doc**: lock tags, AAR payload, tamper-evident placement, "re-write your tag if the app asks to confirm something unexpected".
8. **Sybil-resistance statement** before any crowd feature: say plainly that k>=5 is not identity-proof.
9. **Car App Library host allow-list** check: confirm release builds keep default host validation (not `ALLOW_ALL_HOSTS_VALIDATOR`). Not verified.
10. **A "this link came from outside" banner** if any VIEW route is ever added.
11. **Backup/restore of settings**: show a before/after diff on paste import (current code applies immediately after validation).
12. **Release signing and pack integrity** are covered elsewhere (C5/C9); note that a fake APK ("CurbWatch update") sent to the owner is the most realistic social-engineering target; the app should say it only updates through the channel the owner chose, and the README should publish the signing certificate fingerprint.

## 4. Top findings (ranked)

1. D1 `bronxcurbwatch://park` is spoofable and state-changing: no parameters, no BROWSABLE, confirm-before-save, prefer shortcuts/tile.
2. NFC tag swap and AAR: lock tags, confirmation card, tag hygiene doc.
3. F3 ticket explainer must never validate a notice, must not take URLs from pasted text, and must carry scam-warning copy.
4. Central URL opener with allow-list (current `openExternalUrl` and raw `launchUrl` calls are unchecked, safe only because callers pass constants).
5. F2 crowd notes: k>=5 does not stop Sybil/poisoning; structured tags only, can only raise caution, never lower a restriction.

## 5. Verified vs unverified summary

Verified (read directly): manifest filters and exported components; every `launchUrl` call site; `ReservationLinks` allow-list; ParkNYC constants and comments; 311 article URL builder; clipboard reads/writes; settings import validation; 311 lookup sanitising and plain-text rendering; share_plus usage; PendingIntent flags in the widget.
Not verified: Samsung Routines/NFC behaviour on the Fold 5 and Tab S9 FE; Android Auto host validation in release; ML Kit network behaviour; current NYC DOF official payment domains; how every notification payload is consumed; anything about features not yet built. No web research was done for this report, so no external claim here is sourced from the web.
