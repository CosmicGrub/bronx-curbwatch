import 'field_test_model.dart';

/// Every check the app can ask a tester to run. RULE: any feature that cannot be proven by a unit test gets a [FieldCheck]
/// here in the same change (a guard test enforces unique ids, steps for manual checks, and a probe for every auto check).
class FieldTestRegistry {
  FieldTestRegistry._();

  static const List<FieldCheck> checks = [
    // ---- measured by the app itself ----
    FieldCheck(id: 'storage.db_encrypted', group: 'Measured by the app', title: 'Saved data is encrypted on this phone', kind: CheckKind.auto, expect: 'Passes when the database opened in encrypted mode.'),
    FieldCheck(id: 'storage.secure_roundtrip', group: 'Measured by the app', title: 'Secure key storage works', kind: CheckKind.auto, expect: 'Writes, reads back and deletes a throwaway value in the Android Keystore store.'),
    FieldCheck(id: 'data.seed_revision', group: 'Measured by the app', title: 'Curb data is the newest bundled version', kind: CheckKind.auto, expect: 'The installed data revision equals the one this build ships (flood flags, meters).'),
    FieldCheck(id: 'eval.parity', group: 'Measured by the app', title: 'Map list and parking verdict agree', kind: CheckKind.auto, needs: 'Open the map first so nearby blocks are loaded', expect: 'Every nearby block gets the same verdict from both paths (0 mismatches).'),
    FieldCheck(id: 'screen.geometry', group: 'Measured by the app', title: 'Screen size and fold state recorded', kind: CheckKind.auto, needs: 'Run it once per screen: Fold 5 cover, Fold 5 inner, Tab S9 FE', expect: 'Records window size, text scale and hinge; no pass or fail, it labels your other results.'),
    FieldCheck(id: 'notif.enabled', group: 'Measured by the app', title: 'Notifications are allowed', kind: CheckKind.auto, expect: 'Passes when Android allows this app to post notifications (alarms need it).'),
    FieldCheck(id: 'net.weather', group: 'Measured by the app', title: 'Forecast reachable', kind: CheckKind.auto, expect: 'Records whether the weather check answered or reported "not checked".'),
    FieldCheck(id: 'privacy.install_id_clock', group: 'Measured by the app', title: 'Anonymous report id has a start time', kind: CheckKind.auto, expect: 'Passes when the id has a start time and is under 31 days old. The id itself is never read into the report.'),

    // ---- you do these ----
    FieldCheck(
      id: 'notif.lockscreen_private',
      group: 'You check these',
      title: 'Lock-screen alerts hide the street',
      kind: CheckKind.manual,
      steps: ['Park here (or start a test session) on a block with a restriction coming up, and set the shortest alert lead in Settings.', 'Lock the phone and wait for the alert.', 'Read the lock screen without unlocking.'],
      expect: 'The lock screen shows a generic message with no street name. After unlocking, the full text shows.',
    ),
    FieldCheck(
      id: 'fold.mid_use',
      group: 'You check these',
      title: 'Folding and unfolding keeps your place',
      kind: CheckKind.manual,
      needs: 'Galaxy Z Fold 5',
      steps: ['Open the map and select a block so its card is showing.', 'Unfold the phone, then fold it again, a few times.'],
      expect: 'The same block stays selected, nothing crashes or resets, the layout fits both screens.',
    ),
    FieldCheck(
      id: 'nav.two_pane',
      group: 'You check these',
      title: 'Two-pane navigation on the big screens',
      kind: CheckKind.manual,
      needs: 'Fold 5 inner screen or Tab S9 FE',
      steps: ['Open Drive to and choose any destination to reach the route preview.', 'Rotate the screen on the tablet.'],
      expect: 'Cards sit in a left pane and the map stays visible on the right, in both orientations.',
    ),
    FieldCheck(
      id: 'plan.park_until',
      group: 'You check these',
      title: 'Park until, on a block with a known restriction',
      kind: CheckKind.manual,
      steps: [
        'Tap a curb on the map near you that has a posted time limit or a no-parking window later today or tomorrow.',
        'In the sheet, tap each Park until choice, then Pick a time and choose a time inside the restricted window.',
      ],
      expect: 'A time before the restriction reads as fine. A time inside or after it gives a heads-up naming that rule, and matches what the signs on the pole say.',
    ),
    FieldCheck(
      id: 'plan.week_strip',
      group: 'You check these',
      title: 'Seven-day strip matches the real signs',
      kind: CheckKind.manual,
      steps: [
        'Tap a curb with posted signs, then open Next 7 days on this curb.',
        'Compare two or three hours the strip marks as caution against the sign text on the pole. Also check a holiday if one falls this week.',
      ],
      expect: 'Each caution stretch lines up with a sign. Every row has words as well as colour. A holiday that suspends street cleaning shows as clear for that rule.',
    ),
    FieldCheck(
      id: 'net.ledger_hosts',
      group: 'You check these',
      title: 'Network activity lists only expected hosts',
      kind: CheckKind.manual,
      steps: [
        'Use the app normally for a few minutes: open the map, search an address, open Drive to, then check the weather route.',
        'Open Settings, then Diagnostics, then Network activity.',
      ],
      expect: 'Only the declared hosts show requests. Blocked attempts says None. No line shows an address, a place or a plate.',
    ),
    FieldCheck(
      id: 'vault.biometric_gate',
      group: 'You check these',
      title: 'Vault lock with fingerprint, face or PIN',
      kind: CheckKind.manual,
      needs: 'A phone with a screen lock set. Try it on the Fold 5 and the Tab S9 FE.',
      steps: [
        'Open Settings, Your data, and turn on Lock the vault. Pass the system prompt.',
        'Open the vault from the map. Pass the prompt. Leave the app for over a minute and come back to the vault.',
        'At the prompt, cancel once, then try the phone PIN instead of the fingerprint.',
        'Open Settings and confirm Delete all my data is reachable without any prompt (do not run it).',
      ],
      expect: 'The system prompt appears (not a crash or a blank screen). The vault asks again after a minute away. The PIN works as a fallback. Cancel leaves the vault closed with a Go back button.',
    ),
    FieldCheck(
      id: 'auto.shortcut_tile',
      group: 'You check these',
      title: 'Launcher shortcut and Quick Settings tile',
      kind: CheckKind.manual,
      steps: [
        'Long-press the app icon and drag Save parking spot to the home screen. Tap it.',
        'Edit your Quick Settings panel and add the Save parking spot tile. Tap it with the phone unlocked, then with it locked.',
        'On the question that appears, tap Cancel once, then repeat and tap Save while parked on a street.',
      ],
      expect: 'Both open the app to Save where you parked? and save nothing until you tap Save. On a locked phone the tile asks you to unlock first and shows nothing about where you are. Cancel saves nothing. Save parks at your position. The labels show no street or position.',
    ),
    FieldCheck(
      id: 'park.side_trust',
      group: 'You check these',
      title: 'Weak GPS leaves the street side unconfirmed',
      kind: CheckKind.manual,
      steps: [
        'Park on a two-way street, but start the park from a spot with a weak signal (between tall buildings or just inside a doorway).',
        'Look at the parked card and the message after you park.',
        'Repeat in the open with a strong signal.',
      ],
      expect: 'With a weak signal the app says two curbs are equally likely and offers Flip, and the verdict shows Not sure until you tap Flip. In the open it picks a side without asking. If you have a mock-location app enabled, the side is never trusted.',
    ),
    FieldCheck(
      id: 'vault.record_share_shred',
      group: 'You check these',
      title: 'Parking record: rounded share and shred',
      kind: CheckKind.manual,
      steps: [
        'Turn on Save a parking record in Settings. Park, then open the vault and tap the parking record.',
        'Tap Share rounded copy and look at the text in the share sheet.',
        'Tap Shred this session and reopen the vault.',
      ],
      expect: 'The record shows the not-proof reminder. The shared text has the street, what the app read and a position rounded to about 100 m, with no exact coordinates and no photo. The shared text has no times. Shred asks first, refuses while the car is still parked, and afterwards the record, that session\'s spot photos and its saved position and plate are gone (check the data export too).',
    ),
    FieldCheck(
      id: 'find.stay_and_cost',
      group: 'You check these',
      title: 'Find parking for a stay: legal for the whole time, meter cost shown',
      kind: CheckKind.manual,
      steps: [
        'Search a destination that has metered curbs nearby (a commercial street). Note the order of the results.',
        'Tap 2 h under How long will you stay?, then 8 h, then Not set.',
        'Compare a metered result with the meter sign on the street.',
      ],
      expect: 'Choosing a stay re-ranks the list: curbs that are legal for the whole stay come first, and a curb whose meter limit is shorter than your stay shows that you would have to move the car and drops below ones that fit. Metered curbs show About \$x.xx with the note that the rate is from the app\'s data. Not set removes the costs. Report any price that differs from the meter.',
    ),
    FieldCheck(
      id: 'find.wait_then_park',
      group: 'You check these',
      title: 'Legal soon: curbs that open within the hour',
      kind: CheckKind.manual,
      steps: [
        'With the phone online, search a destination while a street-cleaning or no-parking window is about to end nearby (check the sign).',
        'Look for the Legal soon list under the results.',
        'Turn on airplane mode, wait 30 minutes, and search again.',
      ],
      expect: 'While alerts are fresh, curbs whose restriction ends within the hour are listed with legal in about N min, and N matches the sign. With airplane mode on for 30 minutes or more, the list does not appear. It never appears when you pick a later arrival time.',
    ),
    FieldCheck(
      id: 'privacy.clipboard_clear',
      group: 'You check these',
      title: 'Copied 311 location is removed from the clipboard',
      kind: CheckKind.manual,
      steps: [
        'Open a curb, tap Report to 311 and pick a topic (the 311 page opens). Come back to CurbWatch.',
        'Wait 4 minutes with CurbWatch in front, then paste into any note app.',
        'Repeat, but this time copy a different word yourself before the 4 minutes are up.',
      ],
      expect: 'First time: the paste is empty. Second time: your own word pastes, never the 311 location. If the phone was locked or CurbWatch was in the background past 3 minutes, the text may still be there until you return to CurbWatch; report whether it was removed then.',
    ),
    FieldCheck(
      id: 'alarms.week_ahead',
      group: 'You check these',
      title: 'Alarms warn about a rule days away',
      kind: CheckKind.manual,
      steps: [
        'Park on a block whose sign has a street-cleaning day later this week (not today or tomorrow).',
        'Open the phone settings for CurbWatch notifications, or wait for the evening before.',
      ],
      expect: 'You get a reminder the evening before and one an hour before the cleaning starts, and the clock above the map shows that move-by time.',
    ),
    FieldCheck(
      id: 'car.not_sure',
      group: 'You check these',
      title: 'Android Auto shows "Not sure" for a block with no sign data',
      kind: CheckKind.manual,
      steps: [
        'Only when parked, or with a passenger: open CurbWatch on Android Auto.',
        'Pick a block that the phone shows as "Not sure" (no sign data).',
      ],
      expect: 'The list row and the detail screen say "Not sure", never "OK to park".',
    ),
    FieldCheck(
      id: 'ux.four_answers',
      group: 'You check these',
      title: 'One answer in one word, in the same words everywhere',
      kind: CheckKind.manual,
      steps: [
        'With no car parked, look at the pill above the map, then tap it to open the sheet.',
        'Park the car and compare the parked card with the sheet.',
      ],
      expect: 'Both say the same word (Yes, Yes but, Not sure or No), each with its own icon shape. Not sure is grey, not amber.',
    ),
    FieldCheck(
      id: 'ux.move_time_line',
      group: 'You check these',
      title: 'The move time reads "Move in 42 min (4:30 PM)" or "Move by Thu 4:30 PM"',
      kind: CheckKind.manual,
      steps: [
        'Pick a curb with a sweeping or no-parking window later today, then one on another day.',
        'Read the line under the big word on the sheet and on the parked card.',
      ],
      expect: 'Under 3 hours shows a countdown with the clock; later shows the weekday and clock; never the word "Until".',
    ),
    FieldCheck(
      id: 'ux.big_text_fold_tab',
      group: 'You check these',
      title: 'The answer fits at the largest font size on the Fold 5 and the Tab S9 FE',
      kind: CheckKind.manual,
      steps: [
        'Set Settings > Display > Font size to the largest. Open the sheet on the cover screen, the inner screen and the tablet.',
      ],
      expect: 'The big word, the time line and the why text are all fully visible with no cut-off words.',
    ),
    FieldCheck(
      id: 'privacy.photo_no_gps',
      group: 'You check these',
      title: 'Spot photos carry no GPS position',
      kind: CheckKind.manual,
      steps: [
        'Turn on location tags in your camera app, then take a spot photo in CurbWatch.',
        'Export your data from Settings > Privacy and open the photo in a metadata viewer on a computer.',
      ],
      expect: 'The exported photo shows no GPS latitude or longitude.',
    ),
    FieldCheck(
      id: 'find.time_limit_sign',
      group: 'You check these',
      title: 'A 2-hour sign warns when you plan a longer stay',
      kind: CheckKind.manual,
      steps: [
        'Open a block with a free time-limit sign (for example 2 HR PARKING) during the sign hours.',
        'In the planner, choose a 3 hour stay.',
      ],
      expect: 'The answer turns to "Do not park" for that stay and names the limit. A 1 hour stay does not.',
    ),
    FieldCheck(
      id: 'nav.offline_weather',
      group: 'You check these',
      title: 'Offline route says "weather not checked"',
      kind: CheckKind.manual,
      steps: ['Turn on airplane mode.', 'Open Drive to, choose a destination and reach the route preview.', 'Turn airplane mode off again.'],
      expect: 'The route summary includes "weather not checked". It must not say or imply the weather is clear.',
    ),
    FieldCheck(
      id: 'park.meter_parity',
      group: 'You check these',
      title: 'Metered block reads the same before and after parking',
      kind: CheckKind.manual,
      steps: ['On the map, find a block that shows a meter and read its verdict.', 'Park there and read the verdict on the parked card.'],
      expect: 'Both say the same thing about the meter (this was a real bug before wave 0d).',
    ),
    FieldCheck(
      id: 'vault.restart',
      group: 'You check these',
      title: 'Vault photo survives closing the app',
      kind: CheckKind.manual,
      steps: ['Add a photo to the vault.', 'Force-stop the app from Android settings, then open it again.', 'Open the photo.'],
      expect: 'The photo opens. If it does not, share the diagnostic log too.',
    ),
    FieldCheck(
      id: 'text.scale',
      group: 'You check these',
      title: 'Large text and display zoom',
      kind: CheckKind.manual,
      steps: ['In Android settings set font size to the largest and display size to large.', 'Open the map, a block card, Settings and Drive to.'],
      expect: 'Nothing is cut off or overlapping; every button can still be tapped.',
    ),
    FieldCheck(
      id: 'auto.android_auto',
      group: 'You check these',
      title: 'Android Auto parking screens',
      kind: CheckKind.manual,
      needs: 'A car or Desktop Head Unit',
      safety: 'Only while parked, or with a passenger running the test. Never while driving.',
      steps: ['Connect to Android Auto and open Bronx CurbWatch.', 'Open the nearby list and a block; try Park here and Flip side.'],
      expect: 'The list loads, Park here starts a session, Flip side changes it, the phone shows the same state.',
    ),
    FieldCheck(
      id: 'wipe.delete_all',
      group: 'You check these',
      title: 'Delete all my data (do this last)',
      kind: CheckKind.manual,
      steps: ['Do every other check first, and share the report.', 'Settings, Privacy, Delete all my data.', 'Reopen the app.'],
      expect: 'The app starts fresh, with no vault entries, no vehicle profile and no saved results here.',
    ),
  ];

  static FieldCheck? byId(String id) => checks.where((c) => c.id == id).firstOrNull;
}
