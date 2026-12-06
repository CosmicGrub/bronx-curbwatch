# Bronx CurbWatch: Privacy Policy

**DRAFT for owner review. Not legal advice.** Facts below were read from the app's code on 2026-12-01 (v0.8.0). Before publishing
at a public URL (Google Play requires one), replace the bracketed items, have it read against the build you ship, and
re-check it every time a permission, host or data flow changes (the repo's audit gate lists the hosts the app may contact).

Effective date: [date of first Play release]. Contact: [your support email]. Operator: [your name or entity].

## Short version
- No account, no ads, no analytics, no tracking SDK, and we do not sell or share personal data.
- Your licence plate, photos, tickets, parking history and settings stay **on your phone**.
- Your plate is sent to **NYC Open Data** (data.cityofnewyork.us), the City's public site, only when you ask for a ticket
  lookup or turn on the ticket watch, because that is how an open-violation lookup works.
- Your phone's location is used on the phone to judge a curb. Coordinates are sent only in the cases listed in the table
  (map tiles, and the garage, directions and report links you tap). Address search sends only the text you type. Nothing is sent to a CurbWatch server unless the build
  you installed has one configured.

## What stays on your phone
Vehicle profile and plate, parking sessions and locations, the vault (ticket photos, paper-sign photos, receipts, "Photo of my spot" pictures, and a "parking record" of what the app read about each spot you parked at), alarms,
settings, a diagnostic log (technical errors only; plates and coordinates are removed before they are written), and the
language and "What's new" state. Photos taken with the in-app camera also keep where they were taken (a position, and the street when the GPS is accurate), unless you turn off Settings > Privacy > Remember where photos were taken; that place stays with the photo, is included in your export and is erased with it. The database holding your parking sessions, vault entries, vehicle profile and settings is encrypted on the phone (SQLCipher) with a random key kept in the Android Keystore / iOS Keychain. If that key is ever lost (for example after a phone restore) the data cannot be recovered: the app starts empty and tells you. When an older install is upgraded, its data is copied into the encrypted database and checked row by row before the old file is removed; if that check fails the old file is kept untouched and the upgrade is retried at the next launch. The small hand-off copy used by the car screen is separate from that database (see "Car screens" below). Photos are always encrypted on the phone. If secure storage is unavailable the app refuses to save the photo and tells you, rather than keeping an unencrypted copy; the Privacy screen
shows which applies. **Settings > Privacy** lets you export a copy or delete everything at any time.

## What the app sends, to whom, and why
| To | What | When |
|---|---|---|
| OpenFreeMap (tiles.openfreemap.org) | Map tile requests: the tile coordinates being viewed and your IP address (inherent to any web request) | Whenever the map is shown |
| NYC Open Data (data.cityofnewyork.us) | Your plate and state, to read the City's open-violation records. Your 311 service-request number, if you look one up. Street-closure records, with no personal data (parking-meter locations come bundled in the app's data pack, not fetched) | When you look up tickets, enable the ticket watch, check a 311 request, or turn on extra layers |
| NYC Planning Labs Geosearch (geosearch.planninglabs.nyc) | The destination text you type in search | When you search for an address or place |
| SpotHero / ParkWhiz (their websites) | A link that contains the latitude and longitude of the place you are looking at; you leave the app when you tap it | Only when you tap a reservation link |
| ParkNYC, Google Maps, Apple Maps, 311 (their apps or websites) | Only when you tap the matching button, you leave CurbWatch and the receiving app or site gets what the link carries: the car's or block's latitude and longitude for Google/Apple Maps directions; nothing for ParkNYC beyond opening it. The app also copies to your clipboard, so you can paste it yourself, the parking-zone number (ParkNYC) or the street and block position (311 report). Other apps on the phone can read the clipboard until it is replaced; CurbWatch removes its own copy after 3 minutes if nothing else has been copied since (best effort: it may wait until you return to the app) | Only when you tap those buttons |
| CurbWatch server [your hosted address; omit this row if the build has no server] | Requests for the data pack and live overrides (the server sees your IP address for rate limiting). **Only if you turn on Settings > Privacy > Help other drivers (share departures), which is off by default:** when a parking session ends the app sends a departure ping (an opaque curb-segment id, nothing else), and when you inspect a curb it asks for that segment's recent reports, so the server learns which segment id you looked at. Wrong-verdict report, only when you send one: a segment id, a fixed category and a random install id, no free text | Update checks; when you report; and, only if you opt in, each curb inspection and each time a session ends |

The app does not send your photos, tickets or any free text you write to a CurbWatch server. **Builds without a configured
server make none of the CurbWatch-server requests above.** With the share switch off (the default), the server sees only update checks and any wrong-verdict report you choose to send.

## Permissions, and what each is for
Location (find and judge the curb you are on; read only while the app is open on your screen, never in the background, see
"Background location removed" below); activity recognition (opt-in detection that you stopped driving); Bluetooth (opt-in car-stereo disconnect as a
parking cue); Wi-Fi state, change Wi-Fi state and nearby Wi-Fi devices (opt-in parking cue when your car's Wi-Fi
disappears); photos of a ticket or sign are taken with your phone's camera app and kept in your vault (the app itself holds no camera permission); notifications and exact alarms (move-your-car and
meter reminders); vibrate (alert feel); use biometric and, on Android 9 and older only, use fingerprint (added by the unlock library, same single purpose; the optional vault lock: the system's own fingerprint, face or PIN prompt, which never gives the app your fingerprint or face, only a yes or no); wake lock (so a reminder or background check can finish); boot-completed (re-arm
alarms after a restart); foreground service and foreground-service location (Android's labels for a visible, short task such as the car screen or a parking check; the app does not track you in the background); schedule exact alarms (the reminders above); read steps in Health Connect (only if you turn on "Include my watch", below); internet and network state (the requests above); Android Auto map templates (show the verdict in
the car). Each location, activity, Bluetooth and Wi-Fi permission can be refused; the app tells you what stops
working.

**Step counting (off by default).** If you turn on "Count my steps", the app asks for the Physical activity permission and reads your
phone's own step sensor each time you open the app. It stores one number per day (steps) and the last sensor reading, in the same
encrypted on-phone database as your parking history, with no places and no times of day. Those numbers are included in "Export my
data" and erased by "Delete all my data", and are never sent anywhere. Turning the setting off stops new readings; the numbers stay
until you delete them.

**Samsung watch and Samsung Health (off by default, inside step counting).** If you also turn on "Include my watch (Samsung Health)",
Android shows its own one-time sheet asking whether the app may read your steps from Health Connect, where Samsung Health puts the
steps from your Galaxy Watch and phone. The app reads only the step totals for today and the previous two days, only while it is
open, only on your phone, and keeps them as the same one-number-per-day record. It asks for no other Health Connect data, writes
nothing back, and sends nothing anywhere. You can withdraw the permission at any time in Health Connect settings.

## Car screens (Android Auto)
So the car screen works while the phone app is closed, the app keeps a small hand-off copy on the phone: the nearby curbs it last showed, your last position, and the spot you parked at. This copy is stored in the app's private storage, **not** in the encrypted database. The nearby curbs and your last position are forgotten automatically after 2 hours; the parked spot is kept until your parking session ends. "Delete all my data" clears all three. Actions you take on the car screen while the phone app is not running wait in a queue for at most 30 minutes. Apple CarPlay is not part of the released app; its hand-off copy would be in standard iOS app storage, which iCloud or computer backups can include.

## The car stereo you choose (Bluetooth)
If you turn on the car-stereo parking cue, the app stores the Bluetooth address of the one device you picked, in the app's private storage (not in the encrypted database), so it can recognise that device when it disconnects. It is erased by "Delete all my data" or by choosing no device.

## Children
The app is not directed at children under 13 and does not knowingly collect their data.

## Retention and your choices
Everything on the phone stays until you delete it (Settings > Privacy > Delete all my data) or uninstall. If a server is configured, it keeps
departure pings and reports only as anonymous counts and for a limited time (reports expire after 14 days; operator-set
row limits apply). You can turn off the optional detection features in Settings.

## Accuracy notice
Verdicts are an aid based on public sign data and rules and can be wrong or out of date. Always read the posted sign.

## Changes
We will update this page and the date above when practice changes, and explain material changes in the app's "What's new".

**Walking back to your car (0.9.3).** While the parked card is on screen the app reads your position about every 30 seconds to show how far the car is. That reading is used on the spot and not stored or sent. When you tap "Walk there" (or another travel mode) the car's location is passed to your maps app (Apple Maps or Google Maps) so it can give directions; that app's own privacy policy then applies. The app also uses the phone's last known driving direction, when available, to guess which side of a street you parked on; it is not stored or sent.

**Guide me to the car and Car not there? (0.10.0).** While the "Guide me to the car" screen is open and the app is in the foreground, the app reads your position as you walk (a few times a second) to point the arrow, and can vibrate or speak the direction if you turn that on. It stops when you leave the screen or the app goes to the background; nothing is stored or sent, and it never asks for location permission itself. "Car not there?" shows text copied from nyc.gov and links to the city's own pages; your plate and location are not sent by the app (the city's pages are opened in your browser, under their own policy). When you take a "Photo of my spot", the app reads any level or row sign in it on your phone and keeps only a short label such as "Level 3, Row C" with the photo; the text itself is discarded.

## Transit information (0.11.0)
The app includes a bundled copy of public transit data (station, line, bus stop, bus lane and bus-camera route information from MTA and NYC open data). It is read on your phone only. Looking at transit information sends nothing anywhere and uses no live feeds. It may be incomplete or out of date, and it is not an official MTA product.

## Background location removed (0.11.x)
The app does not ask for, declare or use location while it is closed (the Android permission "Allow all the time" was removed). One exception, only while you are navigating: when you tap Start on a drive or walk, Android shows an ongoing "CurbWatch guidance" notification and the app keeps reading your position with the screen off or another app in front, so turn-by-turn guidance and voice keep working. It stops when you tap End, arrive, or close the app, and uses only the "while using the app" permission. Positions are used on the phone to guide you; they are not stored or sent. The app keeps your destination name and coordinates on the phone only, so it can offer to resume an unfinished trip for two hours; ending the trip or "Delete all my data" erases it. What changed for the opt-in parking cues:
- **Car-stereo Bluetooth disconnect** and **"stopped driving" detection**: while the app is closed the phone records only that the event happened and when (a time, plus the Bluetooth device you chose; nothing about where). A notification, "Car stereo disconnected", asks you to open the app. Your position is read once, while the app is open, after you open it or tap that notification.
- If you open the app within about 3 minutes of the disconnect, the app saves your spot straight away from that reading. If it is later (up to 30 minutes), it only asks "Park here?" and saves nothing until you tap. After 30 minutes the event is discarded.
- **Capability lost, honestly:** the exact place where the stereo disconnected is no longer captured automatically. If you walk away before opening the app, the app will offer the spot where you are then, which may not be your car, so check the street shown. Ending a session automatically when the car reconnects, and the motion "Park here?" prompt, now only work when the app is on screen at that moment; otherwise they wait until you open it.
- Nothing is sent anywhere for this; the recorded time is erased by "Delete all my data". On iOS the app never requests "Always" location (the usage text for it exists only because the location library requires the entry).

## Navigation, weather and closures requests (0.12.x)
- **Weather**: the app asks the US National Weather Service (api.weather.gov) for the forecast at a fixed point in the borough, not at your position. It sends no account, plate or identifier.
- **Street closures and live road data**: the app downloads public NYC open-data lists of closures. The request carries no location, plate or identifier; the filtering to your route happens on the phone.
- **Navigation settings** (toll preference, an unfinished trip) are stored on the phone only and erased by "Delete all my data".

**Vault lock, shortcut and Quick Settings tile (wave A2, not yet released).** The optional vault lock asks the phone's own prompt (fingerprint, face, or your phone PIN, pattern or password) before the vault opens, and again after a minute away. The app receives only a yes or no and stores nothing about your fingerprint or face; the only thing saved is that the lock is on. The launcher shortcut and the Quick Settings tile "Save parking spot" only open the app to a question; your position is read once, and only after you tap Save. Their labels never show a street, plate or position. While the lock is on, exporting your data asks for the same prompt, and the spot photo is not drawn on the map.
