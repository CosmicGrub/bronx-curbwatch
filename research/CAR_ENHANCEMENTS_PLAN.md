# Car Enhancements Plan: Android Auto now, CarPlay later, wired and wireless

Owner requirements (2026-12-02):
1. Android Auto and CarPlay must both work **wired and wireless**, regardless of how the phone is connected.
2. Add **driver-based enhancements** (features that help someone who is driving and looking for parking).
3. Do the Android Auto compatibility work first and ship it in the **next build**. The enhancement work starts **after that build exists**.

Interpretation to confirm: "driver-based enhancements" is read as features that help a driver find and keep a legal parking spot, within the car platforms' distraction rules. Nothing in this plan has been built or run in a car.

## 1. Sequence

| Phase | When | Work | Gate to start |
|---|---|---|---|
| 0 | Now | Android Auto compliance fixes (category, templates, step limits, text limits, disclaimer, stale-data label, permission flow) | Running |
| 0b | Now | Connection-agnostic handling for wired and wireless (section 2) | Part of the next build |
| 1 | After the next build is cut | Android Auto enhancement team (section 4) | Next build exists and compliance audit has no open FAIL |
| 2 | Later | CarPlay: entitlement request, then the same features on Apple templates | Apple approves the CarPlay category (see PERMISSIONS_PACKET) |

## 2. Connection-agnostic design (wired and wireless)

The app should not care how the car is connected. It should care only whether a car screen is present.

- **Android Auto:** use the Car App Library's `CarConnection` signal (connected, not connected, or projecting) as the single source for "the car is here." It reports both wired and wireless projection. Do not infer the car from a Bluetooth stereo disconnect alone: wireless Android Auto uses Bluetooth and Wi-Fi differently, and a car can disconnect without the ACL event the app now listens for. Keep the Bluetooth cue only as a secondary signal.
- **CarPlay (later):** use the scene connect and disconnect callbacks of the CarPlay template scene. They fire the same way for wired and wireless.
- **Session lifecycle:** a wireless link can drop and reconnect mid-trip. Screens must rebuild without losing the user's place; never assume the first connect is the only one.
- **Park cue:** when the car connection ends, record only the time (as the app does today) and ask for one foreground fix when the phone is next opened or the notification is tapped. No background location.
- **What we do not control:** wireless support depends on the phone and the head unit. The app cannot enable it.

## 3. Test matrix

| Case | Android Auto | CarPlay (later) |
|---|---|---|
| Wired, cold start | Required | Required |
| Wireless, cold start | Required | Required |
| Connection drops mid-session and returns | Required | Required |
| Phone locked, then connects | Required | Required |
| Desktop Head Unit (computer) | Required | n/a |
| Real car, installed via Play internal testing | Required | TestFlight, after entitlement |

Sideloaded APKs probably will not appear on a real car screen (Google's testing page says the unknown-sources setting excludes Car App Library apps), so the real-car column needs a Play internal-testing install.

## 4. Enhancement team (launch after the next build)

| Role | Scope |
|---|---|
| Android Auto template engineer | Build the enhancement screens with library templates only: glanceable verdict ("Can I park here?"), short list of nearby legal spots, one-tap "Park here" |
| Driver-distraction reviewer | Check every screen against the step limit, text limits, row limits and parked-only rules; remove anything that needs more than a glance |
| Connection and lifecycle engineer | Implement section 2 and the reconnect cases in section 3 |
| Data and rules engineer | Feed the screens from the verified 2025–2026 data: alternate-side holidays and sign rules, closures, construction permits, 311 and ticket hot spots, with data-age labels |
| Voice and notifications engineer | Hands-free paths the platform allows (notification actions, voice via the platform assistant where permitted) |
| QA on the Desktop Head Unit | Run the matrix, capture failures, send each to a specialist |

## 5. Candidate enhancements (ranked by driver value)

1. **Verdict first:** one glanceable answer for the block you are on (legal now, legal until HH:MM, or not legal), with the reason in five words and the data age.
2. **Next restriction countdown:** time until the next street-cleaning window, meter change or alternate-side flip, shown as a short line.
3. **Alternate-side awareness:** published holiday calendar plus sign-derived rules; says clearly that emergency suspensions are not covered.
4. **Closures and work zones:** warning when the block you are heading into has an active closure, construction permit or event hold.
5. **Nearby legal spots:** a short list (library row limits apply) ranked by walking time, with the side of the street.
6. **Park here, return to car:** one-tap save; later a walking route back using the sidewalk and crossing layers.
7. **Ticket-risk hint:** block-level ticket likelihood from aggregated data only (cells under 5 suppressed, no plate data).
8. **Safety for walkers:** crash-risk and crossing hints shown in the phone app, not in the car, after parking.

## 6. Limits and open items

- No screen has been verified in a car or on the Desktop Head Unit.
- The car code currently lacks a visible disclaimer, a stale-data label and a location-permission screen; the compliance audit is fixing these.
- Android Auto parking apps must stay within the Car App Library's supported category rules; the audit checks this.
- Apple's CarPlay entitlement is an outside gate and may take time.
- Emergency alternate-side suspensions have no free machine-readable feed; the app cannot promise them.
