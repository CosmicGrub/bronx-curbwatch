# Bronx CurbWatch: Field Test Kit

Phone and Android Auto checks you can run in the street, with no developer beside you. Build under test: 0.11.0 (pubspec 0.11.0+15) plus later commits on `main`. Written 2026-12-02.

How to use this: do Parts 1 to 3 once, then work down Part 4 in order (most important first). Tick PASS or FAIL for each item. Part 5 is only for Android Auto. Part 6 tells you how to report. If you only have 20 minutes, do items 1 to 12 and send the report.

## 1. Safety first

- **Never test Android Auto while driving.** Use a passenger who holds the phone, or park the car first (engine on or accessory mode, handbrake on).
- Do not photograph people or licence plates that are not yours. When you test the photo vault, photograph your own sign, your own ticket or a blank wall.
- Stand on the sidewalk, away from traffic, while you look at the phone. Do not walk into the street to test a curb.
- **The app is informational. The street sign always rules.** If the app and the sign disagree, obey the sign and write it down as a finding (that is exactly what we want to learn).
- Do not leave your car in a spot on the app's word alone during this test.

## 2. What this build is, and is not

- It is a **sideloaded APK**, not from the Play Store. Android will warn you. That is normal for a test build.
- **Nothing in this app has ever been run on a phone before.** `docs/MASTERFILE.md` says so plainly (limitation L1). Expect bugs. Finding them is the job.
- It works **offline**. The curb data is inside the app. There is **no backend deployed**, so live overrides (holiday and street-cleaning suspensions from a server) and community reports are not live. Reports you make **queue on the phone** (up to 25, kept 7 days) and try again later.
- **First launch after install migrates your database to an encrypted one (SQLCipher).** This has only been tested with fakes, never on a real phone. If this is an upgrade over an older build, the old data is the thing at risk. For a clean test, install fresh. For an upgrade test, make one parking session and one vault entry first, then upgrade and check they survived (item 1).
- The field-test APK is built from commit f41df9a, which includes Pinpoint me, the accuracy ring, the encrypted database and the removal of background location. If your APK file name does not contain f41df9a, you have an older build: mark any missing Pinpoint item N/A and tell us the file name.
- IMPORTANT for the car: Google states that the Android Auto 'unknown sources' setting does not cover Car App Library apps, so a sideloaded APK probably will not appear on a real car screen. Use the Desktop Head Unit for the car checks, or a Play internal-testing install.
- Languages other than English are machine translations with no native review (limitation L40).

## 3. Install and permissions

The install notes (INSTALL.pdf, sent with the APK) now exist. Follow them first; the steps below are a backup:

1. Copy the APK to the phone (download link, USB cable, or share). Use the file named `...release.apk` for normal testing. The `...debug.apk` is slower but gives better logs.
2. Tap the APK. When Android asks, allow your file manager or browser to "Install unknown apps" for this one install. Tap Install. If Play Protect warns about an unknown developer, tap More details, then Install anyway.
3. Open the app. When it asks for **location**, choose **While using the app** (or "Only this time" to test the repeat prompt later). Choose **Precise** when offered. **Do not look for "Allow all the time": the app no longer asks for it, and that is correct.**
4. When it asks for **notifications**, choose Allow (Android 13 and newer). You need it for the "Park here?" notification.
5. Camera permission appears only when you first photograph something. Allow it then.
6. Note the version in Settings > About and write it in your report. Also note the APK file name.

## 4. Phone checklist (30 items, in priority order)

Mark each PASS or FAIL. If FAIL, write the item number in the bug template in Part 6.

### A. First launch and location

| # | Do this | Expected | PASS | FAIL |
|---|---|---|---|---|
| 1 | Open the app for the first time (airplane mode off). Wait up to 30 seconds. Close and reopen it. | Opens without a crash or a blank screen. No message about data being locked or an "unreadable" database. If you upgraded, your earlier session and vault entry are still there. | [ ] | [ ] |
| 2 | Open the app a second time after a full close (swipe it away). | Opens quickly with the same data. Nothing says "starting empty". | [ ] | [ ] |
| 3 | Deny location when asked, then tap the locate button. | A plain message that permission was not granted and how to allow it. No crash. Then allow it and tap again: it works. | [ ] | [ ] |
| 4 | Turn the phone's location switch OFF, tap the locate button. | A plain "location is off" message. Turn it on and retry: it works. | [ ] | [ ] |
| 5 | Outdoors, tap the locate button (Pinpoint me). | "Finding your exact position", then the map flies to you. The message states the accuracy in feet and meters, with wording like exact, good or rough. Rough wording asks you to move into the open. | [ ] | [ ] |
| 6 | Long-press the locate button, then walk 20 steps. | "Following your position. Drag the map to stop." The map follows you. Dragging the map stops following. | [ ] | [ ] |
| 7 | Pan the map far away (another neighborhood), then tap the locate button. | The map returns to your position from any distance, at a sensible zoom. | [ ] | [ ] |
| 8 | Go indoors or into a lobby and tap the locate button. | An honest weak-signal or rough message. It must never present an old position as live: if it shows an older position it says it is old, with seconds. | [ ] | [ ] |
| 9 | Look at the map for an accuracy ring around your dot. | The changelog says no ring is drawn yet. Record whether you see one (not a failure either way). | [ ] | [ ] |

### B. Offline and the rules at a real curb

| # | Do this | Expected | PASS | FAIL |
|---|---|---|---|---|
| 10 | Turn on airplane mode, close and reopen the app, look at the map. | The curbs and rules still load. Map tiles that you never viewed before may be blank (tiles come from the internet). Nothing crashes. | [ ] | [ ] |
| 11 | Stand at a curb with a posted parking sign in front of you. Open the curb readout for that block. Read the sign out loud, then the app. | The app's verdict (legal now or not, and until when) agrees with the sign. Write the sign text and the app text in the report. | [ ] | [ ] |
| 12 | Repeat item 11 at two more signs (a metered one and a No Standing or No Parking one if you can find them). | Agreement. If the app says "verify on the sign", that is acceptable and honest. A confident wrong answer is a priority bug. | [ ] | [ ] |
| 13 | Check the side of the street. Stand on one side, then flip sides in the app. | The "other side" curb shows its own rule. Flip changes the answer. | [ ] | [ ] |
| 14 | Look for a hydrant near you. | Hydrant protection (15 ft) appears where a hydrant is mapped. Note if it does not. | [ ] | [ ] |

Note on the 15 ft hydrant rule: `docs/MASTERFILE.md` section 34 says this must be confirmed against NYC DOT wording before the app states it as fact.

### C. Calendars, 311 and the vault

| # | Do this | Expected | PASS | FAIL |
|---|---|---|---|---|
| 15 | Find the alternate-side parking (street cleaning) display for a block. Compare it with today's date and the posted sign. | It shows whether ASP is in effect today. With no server, it uses the built-in statutory calendar and may say "Live overrides could not be verified". That message is expected in this build. | [ ] | [ ] |
| 16 | On a holiday or day you know suspends ASP, check the display (skip if not applicable today). | Statutory calendar matches the official NYC DOT calendar. If today is a suspension day that was announced late, the offline app may not know. Record it. | [ ] | [ ] |
| 17 | 311 tracker: look up a service request number (offline first). | Offline gives a clear "could not reach" message, not a crash. Online (airplane mode off) shows status for a real request number. | [ ] | [ ] |
| 18 | Vault: add a photo of your own sign or blank wall using the in-app camera. | The photo saves, appears in the vault, opens full size. | [ ] | [ ] |
| 19 | Take a screenshot while the vault or the 311 tracker is open. | Android should block it (a protection called FLAG_SECURE). A black or blocked screenshot is a PASS. | [ ] | [ ] |
| 20 | Park a session (Park here), check the "Parking record" in Vault > My spots. | Street, side and verdict saved. The plate is not copied into it. | [ ] | [ ] |
| 21 | Settings > Privacy > Delete all my data. Confirm. | It says what was deleted and does not say success while data remains. Reopen: vault and sessions are empty, no crash. | [ ] | [ ] |

### D. Comfort and accessibility

| # | Do this | Expected | PASS | FAIL |
|---|---|---|---|---|
| 22 | Settings > Language: switch to Spanish, then back to English. | Screens change language. Mixed English is known (limitation L40). Safety wording stays understandable. Return to English before the next items. | [ ] | [ ] |
| 23 | Try the eye-comfort themes (Settings > Theme, including Day and night) in direct sun. | Text and the verdict color are readable in sunlight. Write which theme was best. | [ ] | [ ] |
| 24 | Try the themes at night (or in a dark room) at low screen brightness. | Not glaring, text readable, map switches to the dark basemap if "Day and night" is on. | [ ] | [ ] |
| 25 | Turn on TalkBack (Settings > Accessibility). Swipe through the map screen, the locate button and a curb readout. | Buttons have names read aloud, the locate result message is announced, nothing is "unlabeled". Triple-tap tricks vary by phone; turn TalkBack off the same way you turned it on. | [ ] | [ ] |
| 26 | Settings > Display > Font size: set to the largest. Open the map screen, readout and settings. | Text grows. Nothing important is cut off or hidden behind a button. | [ ] | [ ] |
| 27 | Rotate the phone sideways on the map and on a readout, then back. | The screen keeps working and keeps your position and place. No crash, no lost state. | [ ] | [ ] |

### E. Stress

| # | Do this | Expected | PASS | FAIL |
|---|---|---|---|---|
| 28 | Turn on Battery Saver (or use the phone below 15 percent). Use the locate button and map. | Still works, maybe slower. Note any message about location being limited. | [ ] | [ ] |
| 29 | Turn on airplane mode, make a "wrong verdict" or block report if the app offers one. Then turn airplane mode off and wait a minute. | The report says it could not send or queued it (the text may say "could not send"; no "saved, will send later" text exists yet). No crash. With no backend deployed, it will not actually go anywhere. | [ ] | [ ] |
| 30 | Leave the app in the background for 10 minutes, then reopen it. Then force-stop it and reopen. | Opens normally, no crash, parked session (if any) intact. | [ ] | [ ] |

## 5. Android Auto (only if you have a car or a computer)

### 5.1 Read this first: the sideload problem (verified)

Google's page [Test Android apps for cars](https://developer.android.com/training/cars/testing) says that to test in real vehicles an app "must" be installed from a trusted source such as Google Play, and that the Android Auto "Allow unknown sources" developer option applies to **media, messaging notification and parked apps** and does **not** apply to apps built with the **Android for Cars App Library**. Bronx CurbWatch is a Car App Library app (Parking category). So:

- **A sideloaded APK will most likely not appear in a real car's screen.** To test in a real car you need the app on Google Play through Internal App Sharing or an Internal Test Track (same page). That needs a Play Console account, which this project does not have yet (`docs/MASTERFILE.md` L48). **I could not verify any workaround.**
- The "unknown sources" toggle: still look for it in Android Auto developer settings, but the page says it will not cover this app. The page does not give the toggle's exact label, so look in the developer settings menu for the current wording.
- The Desktop Head Unit (DHU, 5.3 below) on a computer is the practical way to test. Whether a sideloaded release APK shows up on the DHU was **not stated on the pages I read**, so treat the first DHU run as an experiment. If the app is missing, try the `...debug.apk`.

### 5.2 Turn on Android Auto developer mode (verified, [Test Android apps for cars](https://developer.android.com/training/cars/testing))

1. On the phone: Settings > Apps > See all apps > Android Auto > Advanced > Additional settings in the app (Android 10 and newer; exact menu names vary by phone).
2. Scroll to About. Tap **Version** (the "Version and permission info" area) **10 times**. A dialog "Allow development settings?" appears. Tap OK.
3. The three-dot menu at the top right now shows developer options. You only do this once.

### 5.3 Test with the Desktop Head Unit (verified, [Desktop Head Unit](https://developer.android.com/training/cars/testing/dhu))

Needs: a computer with Android Studio or the Android SDK, a USB cable, an Android 9 or newer phone. On Android 10 or newer, sign in to Google Play and update the Android Auto app on the phone before the first run.

1. Install the app and Android Auto on the phone. Enable Android Auto developer mode (5.2).
2. In Android Studio: SDK Manager > SDK Tools tab > tick **Android Auto Desktop Head Unit Emulator** > Apply. It installs to `SDK_LOCATION/extras/google/auto/`.
3. Mac or Linux: `chmod +x ./desktop-head-unit` in that folder. Linux DHU 2.x needs GLIBC 2.32 or newer and `sudo apt-get install libc++1 libc++abi1` on Debian-based systems.
4. **Option B, the one asked for (adb tunnel):**
   1. On the phone, in Android Auto, open the three-dot menu and tap **Start head unit server**. A notification shows it is running.
   2. In Android Auto Settings tap **Previously connected cars** and check **Add new cars to Android Auto** is on.
   3. Connect the phone by USB and keep the screen unlocked.
   4. On the computer: `adb forward tcp:5277 tcp:5277`
   5. In the DHU folder run `./desktop-head-unit` (Windows: `desktop-head-unit.exe`).
   6. On first connect accept the terms on the phone and grant any permissions.
5. **Option A (USB, recommended for DHU 2.x by the page):** `./desktop-head-unit --usb`. On Windows this can interfere with adb: run `adb kill-server` first, or use Option B.
6. Handy DHU commands (type in the DHU terminal): `screenshot filename.png`, `night` (toggle night mode), `restrict all` (simulate the driving restrictions), `keycode home`, `quit`. Flags: `-i touch|rotary|hybrid` for input type.

### 5.4 Test with a real car (only if the app is on Play internal testing)

Do NOT do this while driving. Park, then connect the phone by cable or wireless as usual. Use the safety rules in Part 1. Without a Play install, the app very likely will not show (5.1).

### 5.5 Android Auto checks (15 items)

What the code says it does (read from `mobile/android/.../auto/`): a **Parking category** app showing a **map with a list** titled "Bronx CurbWatch". Each row shows the curb side, distance in meters and a verdict label. Tapping a row opens a detail screen with buttons "Park Here & Arm", "I'm Leaving", "Route to Curb" or "Route to Car", and a flip-side button. With no data it says "Open Bronx CurbWatch on your phone to load nearby curbs."

| # | Check | Expected | PASS | FAIL |
|---|---|---|---|---|
| A1 | App appears in the car launcher (look for the CurbWatch icon in the parking category). | Icon and name shown. If missing, see 5.1 and record the APK type used. | [ ] | [ ] |
| A2 | Tap it with the phone app closed. | The "Open Bronx CurbWatch on your phone to load nearby curbs." message shows. No crash. | [ ] | [ ] |
| A3 | Open the phone app first, then the car app. | The parking screen loads with a list of nearby curbs and a map. | [ ] | [ ] |
| A4 | Check the templates render. | Map plus list on screen. Rows are not empty. Header shows the app icon and title. | [ ] | [ ] |
| A5 | Check text is readable at car size. | Verdict wording is short and readable at a glance. Note anything clipped. | [ ] | [ ] |
| A6 | Count taps from opening the app to "Park Here & Arm". | Two taps (open the row, then the button). Anything over the allowed template limits would show an error screen instead. | [ ] | [ ] |
| A7 | Look for a safety disclaimer ("the sign rules"). | **The code has no disclaimer on the car screens.** Expected: not present. Mark FAIL if absent and tell us. This is a known gap, not a surprise. | [ ] | [ ] |
| A8 | Look for a "stale data" label (how old the curb data or your position is). | **The code has no stale-data label on the car screens.** Same handling as A7. | [ ] | [ ] |
| A9 | Location permission in the car: revoke location for the app on the phone, then open the car app. | The code has no permission screen on the car. Expected result: empty or no-location list, no crash. Record what you see. | [ ] | [ ] |
| A10 | Tap "Park Here & Arm". | A toast "Armed: alerts set for ...". Switch to the phone: a parked session exists. | [ ] | [ ] |
| A11 | Tap "I'm Leaving". | Toast "Spot released". Phone shows the session ended. | [ ] | [ ] |
| A12 | Tap the flip-side button. | Toast "Switched to ... curb" and the verdict changes. | [ ] | [ ] |
| A13 | Disconnect the phone (unplug the cable or close the DHU), then reconnect. | App reconnects, list loads again, no crash. Known limit: the phone app must be alive to see a disconnect (L22). | [ ] | [ ] |
| A14 | Bluetooth flow (real car, parked, phone stays in your pocket): turn off the car stereo connection so the phone disconnects from the car's Bluetooth. (Needs the Bluetooth car device selected in Settings first.) | Within a few seconds a notification "Car stereo disconnected" asks you to open the app. It carries no street or coordinates. | [ ] | [ ] |
| A15 | Tap the notification within 3 minutes, then repeat and tap it after 5 minutes. | Within 3 minutes the spot saves at once from a fresh location. After 3 minutes (up to 30) it only asks "Park here?" and saves nothing until you tap. After 30 minutes it is dropped. Check notification permission is granted (Android 13 and newer) if nothing shows. | [ ] | [ ] |

## 6. How to log and report

**Screenshots.** Press Power and Volume Down together. Note that the vault and 311 screens block screenshots on purpose (item 19), so photograph those screens with a second device or describe them. Photograph the physical sign next to the phone screen when testing items 11 and 12 (do not include people or plates).

**Logs (only if you have a computer and USB debugging).** Turn on Developer options and USB debugging on the phone, plug in, run:

- Everything from the app's Dart side: `adb logcat -s flutter`
- Crashes: `adb logcat -b crash` or `adb logcat *:E | grep -iE "bronxcurbwatch|AndroidRuntime"`
- Clear first, then reproduce: `adb logcat -c`
- Save to a file: `adb logcat -d -s flutter AndroidRuntime > curbwatch_log.txt`

Tag names: the app's Dart code prints with `debugPrint`, which appears in logcat under the tag `flutter`. The messages in the code start with these words, which you can search for: `TTS unavailable`, `alarm schedule failed`, `ongoing notification failed`, `park prompt failed`, `end prompt failed`, `plate watch notification failed`, `automation pump failed`. The Kotlin code has no `Log.d` tags (I searched), so Android-side issues show up only as system errors in the commands above. I did not verify that release builds print `debugPrint` text to logcat. If `-s flutter` is empty on the release APK, use the debug APK. There is also a local error log in Settings > Diagnostics (it removes plates and coordinates before writing).

**Bug report template (copy, fill, reply in this chat):**

```
BUILD:    version in Settings > About = ____ ; APK file name = ____ ; phone model/Android = ____
ITEM #:   ____ (from the checklist, or "other")
WHAT:     one line
WHERE:    address or cross streets, which side of the street, indoors/outdoors
EXPECTED: ____
ACTUAL:   ____ (exact words on the screen if any)
SIGN:     what the real sign said (if a rule item)
PHOTO:    screenshot or photo attached (no people, no plates)
TIME:     date and time (clock time from the phone)
ANDROID AUTO? car/DHU: ____   LOGS attached? yes/no
```

**Where to send it:** reply in this chat with the filled template and photos. If several items fail, send the first three with the most impact first (wrong verdict beats cosmetic).

## 7. Known limitations (from the docs, so you are not surprised)

- No build has been run on a device (L1, L33). Notifications, motion detection, lock-screen privacy, widget, TTS and TalkBack are all untested.
- No backend is deployed (L4, L48): no live overrides, no community reports, no pack updates. Reports queue on the phone and go nowhere yet.
- The database encryption migration was only tested with fake data; the real SQLCipher round trip, the `.bak` cleanup and the first-launch upgrade have never run on a phone (`backend/SECURITY_FOLLOWUPS.md`).
- Background location was removed on purpose. When the stereo disconnects while the app is closed the phone records only the time, not where. If you walk away before opening the app, the app offers the spot where you are then, which may not be your car. Automatic session end on car reconnect and the motion "Park here?" prompt wait until the app is on screen (`docs/PRIVACY_POLICY.md`).
- Notification delivery on Android 13 and newer and on phones with aggressive battery killers is not verified (`backend/SECURITY_FOLLOWUPS.md`).
- Bronx only (L12). Some signs cannot be turned into a rule; the app may say "verify on the sign" (L9). Statute citations, fines and clocks are unverified (L11). It is not legal advice.
- The 15 ft hydrant distance and ramp-blocking warnings must still be confirmed against NYC DOT wording (`docs/MASTERFILE.md` section 34).
- The Pinpoint accuracy ring is not drawn; Pinpoint messages are English only; other languages are machine translations without review (L40). Android Auto and Kotlin text is English only.
- Map kerb lines, the car halo pulse and Tilt/Drive views have never run on a device, and kerb lines show nothing with the bundled data (L45, L46). Drive view does not follow heading (L47).
- Android Auto: no disclaimer or stale-data label on the car screens (code check above). Disconnect is seen only while the app is alive (L22). A sideloaded APK may not appear in a real car (5.1).
- Vault photos are encrypted; vault text and exported PDF/CSV files are not (L13, L29). If the Keystore key is cleared (uninstall, Clear data, Delete all my data), encrypted photos are lost for good (L28).
- iOS and CarPlay are out of scope here; the Swift code was never compiled (L2, L30).

## Sources for the Android Auto steps

- https://developer.android.com/training/cars/testing (developer mode, unknown sources, trusted source requirement)
- https://developer.android.com/training/cars/testing/dhu (SDK Manager install, `adb forward tcp:5277 tcp:5277`, Start head unit server, DHU flags and commands)

Not verified from those pages: the exact label of the "unknown sources" toggle; whether a sideloaded Car App Library APK runs on the DHU or in a car; exact Android Auto menu names on your phone.
