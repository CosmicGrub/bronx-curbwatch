/// In-app "What's new" content. STANDING RULE: every build adds an entry at the top for its own version, written for drivers
/// (plain words, what changed for them, honest about what is unfinished). `test/release_notes_test.dart` fails if the
/// version in pubspec.yaml has no entry here, and `tools/verify_all.sh` checks the same. English is authoritative.
enum ChangeKind { added, improved, fixed, headsUp }

class Change {
  const Change(this.kind, this.text);
  final ChangeKind kind;
  final String text;
}

class ReleaseNote {
  const ReleaseNote({required this.version, required this.build, required this.date, required this.headline, required this.changes});
  final String version; // e.g. "0.7.0"
  final int build; // pubspec build number, e.g. 7
  final String date; // ISO date
  final String headline; // one line a driver understands
  final List<Change> changes;
}

/// Newest first.
const List<ReleaseNote> kReleaseNotes = [
  ReleaseNote(
    version: '0.11.0',
    build: 15,
    date: '2026-12-01',
    headline: 'Subway, Metro-North and bus lines on the map, and honest zones',
    changes: [
      Change(ChangeKind.added, 'The Transit button now draws subway, Metro-North and bus lines, named stations and bus stops from MTA open data bundled in the app (no internet needed). Line colours are our own, not MTA artwork.'),
      Change(ChangeKind.added, 'The parked card and curb sheet say how far the nearest station entrance is, and whether a bus stop, bus lane or bus camera route is right there. These are notes only and never change a parking verdict.'),
      Change(ChangeKind.improved, 'The zones button is now "Zones and bus lanes": zones are named, tap one to read what it means, bus lanes show as orange dashed lines, and a small key explains the colours. Zone outlines are still approximate.'),
      Change(ChangeKind.improved, 'The Transit button keeps curbs within 600 m of a stop by default (it was 800 m). Change it in Settings > Parking.'),
      Change(ChangeKind.headsUp, 'MTA data may be incomplete or out of date. A bus stop dot is a point, not the legal no-standing length: read the sign. Bus camera start dates are published dates, not confirmed fine dates. Not tested on a phone yet.'),
    ],
  ),
  ReleaseNote(
    version: '0.10.0',
    build: 14,
    date: '2026-12-01',
    headline: 'A compass arrow to your car, and help when it is gone',
    changes: [
      Change(ChangeKind.added, 'Guide me to the car: a big arrow that turns toward your car as you walk, with the distance and plain directions ("Car about 40 m, slightly left"). Open it from the three dots on the parked card.'),
      Change(ChangeKind.added, 'Optional vibration that quickens as you get close, and optional spoken directions (Settings > Accessibility). Screen readers hear every change. The arrow starts pointing once you have walked a few steps.'),
      Change(ChangeKind.added, 'Car not there? shows what the city says to do about a tow: the Bronx tow pound address and hours, what to bring, and links to the official lookup. The information is dated.'),
      Change(ChangeKind.added, 'Photo of my spot now reads a level or row sign (for example Level 3, Row C) on your phone and keeps only that short label. Check it against the photo.'),
      Change(ChangeKind.added, 'The guide screen tells you how sure the phone is of your position, and shows when to leave to be back at the car in time, using your walking time plus 5 minutes.'),
      Change(ChangeKind.headsUp, 'The arrow reads your position only while that screen is open. Nothing runs in the background, and an alarm that moves with your walking time is not built yet. Not tested on a phone yet.'),
    ],
  ),
  ReleaseNote(
    version: '0.9.3',
    build: 13,
    date: '2026-12-01',
    headline: 'Walk back to your car, and a record of every park',
    changes: [
      Change(ChangeKind.added, 'The parked card now shows how far your car is, which way, and about how many minutes to walk. "Walk there" opens turn-by-turn walking directions in your maps app; the three dots add Transit, Bike and Drive.'),
      Change(ChangeKind.added, 'Each time you park, a parking record is saved in Vault > My spots: street, side, what the app read, rules in force and how accurate the location was. Turn it off in Settings > Privacy.'),
      Change(ChangeKind.improved, 'When GPS cannot tell the two sides of a street apart, the app now picks the curb on the right of the way you were driving, and tells you. Flip is still one tap. You can turn this off in Settings > Parking.'),
      Change(ChangeKind.improved, 'After the app parks for you automatically, it offers to take a photo of your spot.'),
      Change(ChangeKind.headsUp, 'Not tested on a phone yet. Turn-by-turn comes from your maps app, so it needs that app and a connection. CurbWatch sends the car location to it only when you tap.'),
    ],
  ),
  ReleaseNote(
    version: '0.9.2',
    build: 12,
    date: '2026-12-01',
    headline: 'Take a photo of where you parked',
    changes: [
      Change(ChangeKind.added, 'After "I parked here", tap "Add photo" (or "Photo of my spot" on the parked card). The picture stays with that parking session, and a thumbnail on the card helps you find the car. Tap it to enlarge or retake.'),
      Change(ChangeKind.added, 'All your spot photos are listed in Vault, "My spots". If "Remember where photos were taken" is on (Settings > Privacy), each one also remembers the street.'),
      Change(ChangeKind.headsUp, 'Photos stay on your phone with the rest of your vault and are removed when you delete them. Not tested on a phone yet; if the camera or thumbnail misbehaves, tell me what you see.'),
    ],
  ),
  ReleaseNote(
    version: '0.9.1',
    build: 11,
    date: '2026-12-01',
    headline: 'A tour of every button, and the map no longer blinks',
    changes: [
      Change(ChangeKind.added, 'A short tour now opens the first time you start the app. It shows where every button and icon on the map is, what it does and what you should see. Open it again any time: Settings > "How the buttons work".'),
      Change(ChangeKind.fixed, 'Tapping the map buttons made the whole map blink. The map now redraws only when something actually changed, and never goes blank while it does.'),
      Change(ChangeKind.improved, 'Zones, Transit only and Day/night now tell you what happened. For example, Zones says when there is nothing to outline around you.'),
      Change(ChangeKind.headsUp, 'Not tested on a phone yet. If a button still seems to do nothing, tell me which one and what you saw.'),
    ],
  ),
  ReleaseNote(
    version: '0.9.0',
    build: 10,
    date: '2026-12-01',
    headline: 'Photos now remember where they were taken',
    changes: [
      Change(ChangeKind.added, 'Photos you take with the camera in the vault are tagged with where you were. Each vault card shows "Taken near" the street, so you can tell where a sign, receipt or ticket came from.'),
      Change(ChangeKind.improved, 'A temporary-sign photo is now filed under the block where you took the photo, which makes the sign more accurate for that block.'),
      Change(ChangeKind.added, 'You can turn this off in Settings > Privacy > "Remember where photos were taken". Photos picked from your gallery are never tagged.'),
      Change(ChangeKind.headsUp, 'The place stays on your phone with the photo. It is included if you export your data, erased when you delete it, and never sent anywhere. A photo of a car-spot (not a sign or receipt) is not part of this version.'),
    ],
  ),
  ReleaseNote(
    version: '0.8.1',
    build: 9,
    date: '2026-12-01',
    headline: 'You decide whether to share when you leave a block',
    changes: [
      Change(ChangeKind.added, 'New switch in Settings > Privacy: "Help other drivers (share departures)". It is off by default.'),
      Change(ChangeKind.improved, 'With the switch off, the app no longer tells a CurbWatch server which block you left, and no longer asks it about the block you are looking at. With it on, only an anonymous block ID is sent: no plate, name or location.'),
      Change(ChangeKind.headsUp, 'This only matters once the app is connected to a CurbWatch server. This version is not, so nothing was being sent before either.'),
    ],
  ),
  ReleaseNote(
    version: '0.8.0',
    build: 8,
    date: '2026-12-01',
    headline: 'Day and night mode, kerb lines, a tilted map view, and checked live updates',
    changes: [
      Change(ChangeKind.added, 'Day and night mode: choose "Day and night" in Settings > Theme and the app is light by day and dark from sunset to sunrise, switching by itself. The map changes too, and a new button on the map cycles Day and night, Light and Dark. Dark is still the default.'),
      Change(ChangeKind.added, 'Kerb lines (beta): turn it on in Settings > Map and each block gets a coloured line along its kerb, plus a softly pulsing ring around your parked car. It is off by default.'),
      Change(ChangeKind.added, 'A new map view button cycles Flat, Tilt and Drive so you can look down the street instead of straight down.'),
      Change(ChangeKind.improved, 'When the app is connected to a CurbWatch server, live street-cleaning and weather updates are checked to be genuine, current and not a replayed old copy. If a check fails, the app says so and uses the official holiday calendar instead.'),
      Change(ChangeKind.improved, 'Map animations stop by themselves after a few seconds, when the app is in the background, and whenever Reduce motion is on.'),
      Change(ChangeKind.headsUp, 'Kerb lines and the tilted views have not been tested on real phones yet. Blocks only get a line when the street direction is known, so some blocks will still show just a dot. The dot is always there and is what you tap.'),
    ],
  ),
  ReleaseNote(
    version: '0.7.0',
    build: 7,
    date: '2026-12-01',
    headline: 'More languages, safer updates, and a What\'s new page',
    changes: [
      Change(ChangeKind.added, 'Six more languages: Spanish, Chinese (Simplified and Traditional), French, Russian and Korean. Pick one in Settings, or choose "Use device language".'),
      Change(ChangeKind.added, 'This What\'s new page. After each update it tells you what changed, and you can always reopen it from Settings > About.'),
      Change(ChangeKind.added, 'New option: let quiet hours also silence the "Park here?" prompts. It is off by default.'),
      Change(ChangeKind.improved, 'Updates to the street data are checked before they replace what is on your phone, and the old copy is kept if anything goes wrong.'),
      Change(ChangeKind.improved, 'The app handles "too many requests" replies from the city\'s servers more calmly, so it backs off instead of retrying.'),
      Change(ChangeKind.improved, 'The diagnostic log holds up better when several things are logged at once. It still stays on your phone unless you share it.'),
      Change(ChangeKind.improved, 'The home-screen widget now counts down to whichever deadline comes first (your meter or a No Standing start) and says "Move now" when time is up.'),
      Change(ChangeKind.fixed, 'Settings > About showed version 0.5.0 on the previous build. It now shows the real version.'),
      Change(ChangeKind.headsUp, 'The new languages are machine translations and no native speaker has reviewed them yet. The English text is the official wording, and signs always keep their English words next to the translation.'),
      Change(ChangeKind.headsUp, 'About a quarter of the app\'s text is translated so far, covering the most important parts (verdicts, alerts, tickets). The rest stays in English for now.'),
    ],
  ),
  ReleaseNote(
    version: '0.6.0',
    build: 6,
    date: '2026-12-01',
    headline: 'Spot odds, destination search, and automatic parking detection',
    changes: [
      Change(ChangeKind.added, 'Spot odds: an Easy / Moderate / Hard estimate for finding parking on a block at the time you plan to arrive.'),
      Change(ChangeKind.added, 'Search for a destination and see the best nearby blocks, with walking time and garage options if street parking looks bad.'),
      Change(ChangeKind.added, 'Optional automatic parking detection: the app can ask "Park here?" when you stop driving. It is off until you turn it on.'),
      Change(ChangeKind.added, 'Optional background check for open tickets on your plate, every 12 hours.'),
      Change(ChangeKind.added, 'Shortcuts to report a problem to 311 and to pay at a meter in the official ParkNYC app.'),
      Change(ChangeKind.added, 'A full Settings hub with search, plus options to export or delete all your data.'),
      Change(ChangeKind.improved, 'Photos in your ticket vault are now encrypted on your phone.'),
      Change(ChangeKind.improved, 'Clearer verdict card and better screen-reader support.'),
      Change(ChangeKind.headsUp, 'Automatic parking detection and background checks have not been tested on real phones yet. They depend on Android and may be delayed.'),
    ],
  ),
  ReleaseNote(
    version: '0.5.0',
    build: 5,
    date: '2026-12-01',
    headline: 'Ticket activity, street closures and plate lookup',
    changes: [
      Change(ChangeKind.added, 'Each block now shows whether tickets there are Higher, Typical or Lower, with the most common violations and busiest hours.'),
      Change(ChangeKind.added, 'Street closures from NYC Open Data show up as an information card.'),
      Change(ChangeKind.added, 'Optional plate lookup for open tickets, with one-tap import into your vault and reminders at 14, 3 and 1 days before the penalty.'),
      Change(ChangeKind.fixed, 'Vault photos are copied into the app so Android can no longer delete them.'),
    ],
  ),
  ReleaseNote(
    version: '0.4.0',
    build: 4,
    date: '2026-12-01',
    headline: 'Widget, alerts, voice and community reports',
    changes: [
      Change(ChangeKind.added, 'Home-screen widget with your parking status and a live countdown.'),
      Change(ChangeKind.added, 'Alerts you can time: first alert (30, 60 or 120 minutes ahead) and last chance (5, 10 or 15 minutes).'),
      Change(ChangeKind.added, 'Optional spoken verdict when you park.'),
      Change(ChangeKind.added, 'Dispute tracking for each ticket, with hearing reminders.'),
      Change(ChangeKind.added, 'Alternate side parking suspensions work offline from the official calendar.'),
      Change(ChangeKind.improved, 'The app understands more of the posted signs.'),
    ],
  ),
  ReleaseNote(
    version: '0.3.0',
    build: 3,
    date: '2026-11-30',
    headline: 'Live Bronx data and a move-your-car countdown',
    changes: [
      Change(ChangeKind.added, 'Real Bronx curb data from NYC Open Data, built into the app.'),
      Change(ChangeKind.added, 'A live "Move in 2h 10m" countdown and an ongoing notification.'),
      Change(ChangeKind.added, 'Ticket reminders before the 30-day penalty.'),
    ],
  ),
];

/// Notes for builds newer than [lastSeenBuild] (null or 0 = never seen any), newest first.
List<ReleaseNote> notesSince(int? lastSeenBuild, {List<ReleaseNote> all = kReleaseNotes}) =>
    [for (final n in all) if (n.build > (lastSeenBuild ?? 0)) n];

ReleaseNote? noteForBuild(int build, {List<ReleaseNote> all = kReleaseNotes}) {
  for (final n in all) {
    if (n.build == build) return n;
  }
  return null;
}
