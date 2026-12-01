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
