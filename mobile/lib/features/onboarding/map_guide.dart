// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../core/l10n/curb_l10n.dart';
import '../../core/theme/app_theme.dart';

/// One thing on the map screen: what it looks like, where it is, what it does, and what you will (and will not) see.
class GuideItem {
  const GuideItem({
    required this.id,
    required this.icon,
    required this.title,
    required this.where,
    required this.does,
    required this.see,
    this.note,
  });
  final String id;
  final IconData icon;
  final String title;
  final String where;
  final String does;
  final String see;
  final String? note;
}

/// Single source of truth for the guide. The test in test/map_guide_test.dart checks every button on the map screen
/// is described here, so a new button cannot ship without an explanation.
const List<GuideItem> kGuideItems = [
  GuideItem(
    id: 'dots',
    icon: Icons.circle,
    title: 'Curb dots on the map',
    where: 'On the map itself',
    does:
        'Each dot is one block face (one side of one block). Tap a dot to open its full rules.',
    see:
        'Green: parking is allowed for the mission you picked. Amber: allowed now, but a restriction starts soon. Red: not allowed right now. Colour is never the only signal: tap a dot and the sheet shows a tick, clock or stop sign plus the word.',
    note:
        'A verdict is a reading of NYC open data and posted rules, not a promise. Always check the sign on the pole.',
  ),
  GuideItem(
    id: 'profile',
    icon: Icons.lock,
    title: 'Vehicle bar (plate and padlock)',
    where: 'Top of the screen, left',
    does:
        'Shows the vehicle the rules are locked to. Tap it to change plate, vehicle class, length or permit.',
    see:
        'Padlock closed: your profile is locked in and the verdicts use it. Padlock open: not locked yet, so verdicts use a generic car.',
  ),
  GuideItem(
    id: 'vault',
    icon: Icons.receipt_long,
    title: 'Vault',
    where: 'Top bar, receipt icon',
    does:
        'Your parking paperwork on this phone: receipts, photos of signs, ticket notes. Photos taken in the app can carry a location so you can find your car later.',
    see:
        'A list of saved items. Nothing leaves your phone unless you export it.',
  ),
  GuideItem(
    id: 'settings',
    icon: Icons.settings_outlined,
    title: 'Settings',
    where: 'Top bar, gear icon',
    does:
        'Everything adjustable: appearance, map layers, privacy, notifications, language, and this guide again.',
    see: 'Settings opens as a full page. Use Back to return to the map.',
  ),
  GuideItem(
    id: 'missions',
    icon: Icons.tune,
    title: 'Mission chips',
    where: 'Under the top bar, scroll sideways',
    does:
        'Tells the app why you are parking, which changes how far ahead it looks. Park looks 24 hours ahead, Load 2 hours, Drop-off 15 minutes. Spot sniper sorts the nearest legal spots first.',
    see:
        'The dots recolour at once. The same curb can be green for a 15 minute drop-off and amber for overnight.',
  ),
  GuideItem(
    id: 'search',
    icon: Icons.search,
    title: 'Where to? search',
    where: 'Bottom panel',
    does:
        'Type an address or place, then press the arrow. The map flies there and ranks curbs near it. The X clears it.',
    see:
        'A destination ring on the map and a list of nearby curbs with walking time. Pick an arrival time to see how likely a spot is then.',
  ),
  GuideItem(
    id: 'likelihood',
    icon: Icons.blur_circular,
    title: 'Likelihood layer',
    where: 'Bottom panel, appears once you tap the search box',
    does:
        'Adds a coloured ring around each dot: an estimate of how easy it is to find a spot at your arrival time.',
    see:
        'Ring colours match the little legend that appears beside the chip. It is an estimate from past tickets and activity, not live availability, and it never changes a verdict.',
  ),
  GuideItem(
    id: 'zones',
    icon: Icons.layers,
    title: 'Zones and bus lanes',
    where: 'Right-hand buttons, top',
    does:
        'Names special areas (the Yankee Stadium area and industrial business zones) and marks bus lanes as orange dashed lines, where the city data has them. Tap a zone to read what it means.',
    see:
        'A red (stadium) or teal (industrial) tinted shape with its name, and orange dashed bus lanes. A small key at the top explains the colours. The button is highlighted while the layer is on. The zone outlines are approximate and the app does not draw bus-camera routes as areas; bus-camera and bus-lane notes appear on the parked card and the curb sheet instead.',
  ),
  GuideItem(
    id: 'transit',
    icon: Icons.directions_subway,
    title: 'Transit',
    where: 'Right-hand buttons, second',
    does:
        'Draws subway, Metro-North and bus lines, stations with names and bus stops, and keeps only the curbs within your chosen distance of a stop (Settings > Parking, default 600 m, straight line).',
    see:
        'Coloured lines and white station dots with names, and fewer curb dots. A key at the top explains the lines. The parked card and curb sheet also say how far the nearest station entrance is and whether a bus stop, bus lane or bus camera is right there. Line and stop data comes from the MTA and may not be complete or up to date. Tap again to hide the lines and see every curb.',
  ),
  GuideItem(
    id: 'locate',
    icon: Icons.my_location,
    title: 'Locate me',
    where: 'Right-hand buttons, third',
    does:
        'Finds where you are and centres the map there, then loads the curbs around you.',
    see:
        'The map moves to the blue dot. If it cannot find you it says why (location off, or no permission). Nothing is saved.',
  ),
  GuideItem(
    id: 'theme',
    icon: Icons.brightness_auto,
    title: 'Day / night',
    where: 'Right-hand buttons, fourth',
    does:
        'Cycles the look: Day and night (automatic, follows sunrise and sunset in the Bronx), Light, Dark.',
    see:
        'The whole app and the map change colour, and the app shows a short message naming the mode. The icon shows the current mode.',
  ),
  GuideItem(
    id: 'view',
    icon: Icons.threed_rotation,
    title: 'Map view',
    where: 'Right-hand buttons, fifth',
    does:
        'Cycles Flat, Tilt and Drive. Tilt leans the map for a 3D feel; Drive turns the map to your heading.',
    see: 'Only the camera angle changes. Verdicts and dots stay the same.',
  ),
  GuideItem(
    id: 'nearby',
    icon: Icons.list_alt,
    title: 'Nearby list',
    where: 'Right-hand buttons, sixth',
    does:
        'The same curbs as a plain list, nearest first. Works with screen readers and is easier than tapping small dots.',
    see: 'A sheet from the bottom. Tap a row to open that curb.',
  ),
  GuideItem(
    id: 'park',
    icon: Icons.local_parking,
    title: 'I parked here',
    where: 'Big button, bottom right',
    does:
        'Records where your car is and starts watching its rules. After that it becomes "Re-park" if you move.',
    see:
        'A card at the top with the verdict for your spot and when it changes. Tap I left when you drive away. A departure is only shared if you opted in under Privacy, and nothing is sent unless a server is set up.',
  ),
  GuideItem(
    id: 'spotphoto',
    icon: Icons.add_a_photo,
    title: 'Photo of my spot',
    where:
        'On the parked card, and as "Add photo" right after you tap I parked here',
    does:
        'Takes a picture of where the car is and keeps it with this parking session, so you can see it when you come back. If a level or row sign is visible (for example Level 3, Row C), that short label is read on your phone and kept with it; the rest of any text is thrown away.',
    see:
        'A small thumbnail on the parked card (tap it to enlarge, or Retake). All of them are listed in Vault, "My spots". If location tagging is on (Settings > Privacy) the photo also remembers the street when the location is accurate enough.',
    note:
        'The photo stays on your phone like the rest of the vault, and you can delete it any time.',
  ),
  GuideItem(
    id: 'walkback',
    icon: Icons.directions_walk,
    title: 'Walk back to the car',
    where: 'On the parked card, under the verdict',
    does:
        'Shows how far the car is from you, which way, and about how long it takes to walk. Walk there opens turn-by-turn walking directions to the car in your maps app (Apple Maps on iPhone, Google Maps otherwise); the three dots offer a compass arrow (Guide me), Transit, Bike, Drive and Car not there?.',
    see:
        'A line like "Car: 300 m NE, about 4 min walk". It hides when you are at the car or the phone has no position. The app reads your position about every 30 seconds while this card is on screen; nothing is stored or sent. The car location goes to your maps app only when you tap Walk there. Guide me opens a big arrow that turns toward the car once you have walked a few steps (it can also vibrate faster as you get close and speak the direction; both are in Settings). Car not there? shows what the city says to do about a tow, with the Bronx tow pound address, and stays on the card even when you are at the spot. CurbWatch itself draws a distance and direction, not turn-by-turn.',
  ),
  GuideItem(
    id: 'session',
    icon: Icons.swap_horiz,
    title: 'Session card (I left, flip side)',
    where: 'Top, appears after you park',
    does:
        'I left ends the session. The flip chip switches to the other side of the street if you parked there.',
    see: 'The verdict re-evaluates for the other side straight away.',
  ),
  GuideItem(
    id: 'demo',
    icon: Icons.science_outlined,
    title: 'Demo data banner',
    where: 'Top, only if the app is using sample data',
    does:
        'Warns you that the curb data on screen is a sample, not the real Bronx pack.',
    see:
        'Tap it to open Settings and check the data. Never rely on sample data for a real decision.',
  ),
];

const _kTourOrder = [
  'dots',
  'profile',
  'vault',
  'settings',
  'missions',
  'search',
  'likelihood',
  'zones',
  'transit',
  'locate',
  'theme',
  'view',
  'nearby',
  'park',
  'spotphoto',
  'walkback',
  'session',
  'demo',
];

/// First run shows only these three cards; the full tour stays in Settings, "How the buttons work".
const kFirstRunOrder = ['dots', 'profile', 'park'];

GuideItem guideItem(String id) => kGuideItems.firstWhere((e) => e.id == id);

/// Opens the guide. [onDone] runs when the person finishes or skips (used to remember the first-run showing).
Future<void> showMapGuide(BuildContext context,
        {VoidCallback? onDone, bool short = false}) =>
    Navigator.of(context).push(
      MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => MapGuideScreen(onDone: onDone, short: short)),
    );

class MapGuideScreen extends StatefulWidget {
  const MapGuideScreen({super.key, this.onDone, this.short = false});
  final VoidCallback? onDone;

  /// Three cards for first run (no welcome page, no cheat sheet).
  final bool short;
  @override
  State<MapGuideScreen> createState() => _MapGuideScreenState();
}

class _MapGuideScreenState extends State<MapGuideScreen> {
  final _pages = PageController();
  int _i = 0;
  // 0 = welcome, 1..n = items, n+1 = cheat sheet
  List<String> get _order => widget.short ? kFirstRunOrder : _kTourOrder;
  int get _count => widget.short ? _order.length : _order.length + 2;

  void _finish() {
    widget.onDone?.call();
    if (mounted) Navigator.of(context).maybePop();
  }

  void _go(int to) => _pages.animateToPage(to,
      duration: const Duration(milliseconds: 220), curve: Curves.easeOut);

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final last = _i == _count - 1;
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) widget.onDone?.call();
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('How CurbWatch works'),
          automaticallyImplyLeading: false,
          actions: [
            TextButton(onPressed: _finish, child: Text(last ? 'Done' : 'Skip'))
          ],
        ),
        body: SafeArea(
          child: Column(children: [
            Expanded(
              child: PageView.builder(
                controller: _pages,
                itemCount: _count,
                onPageChanged: (v) => setState(() => _i = v),
                itemBuilder: (_, p) {
                  if (widget.short) {
                    return _ItemPage(
                        item: guideItem(_order[p]),
                        step: p + 1,
                        of: _order.length,
                        footer: p == _count - 1
                            ? 'Every other button is explained in Settings, "How the buttons work".'
                            : null);
                  }
                  if (p == 0) return const _Welcome();
                  if (p == _count - 1) return const _CheatSheet();
                  return _ItemPage(
                      item: guideItem(_order[p - 1]),
                      step: p,
                      of: _order.length);
                },
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
              child: Row(children: [
                TextButton(
                    onPressed: _i == 0 ? null : () => _go(_i - 1),
                    child: const Text('Back')),
                Expanded(
                  child: Center(
                    child: Semantics(
                      label: 'Page ${_i + 1} of $_count',
                      child: Text('${_i + 1} / $_count',
                          style: Theme.of(context).textTheme.bodySmall),
                    ),
                  ),
                ),
                FilledButton(
                    onPressed: last ? _finish : () => _go(_i + 1),
                    child: Text(last ? 'Got it' : 'Next')),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

class _Welcome extends StatelessWidget {
  const _Welcome();
  @override
  Widget build(BuildContext context) =>
      ListView(padding: const EdgeInsets.all(20), children: [
        Icon(Icons.local_parking, size: 56, color: CurbColors.accent),
        const SizedBox(height: 12),
        Text('Welcome to Bronx CurbWatch',
            style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 12),
        const Text(
            'This quick tour shows every button on the map, where it is, what it does and what you should see when you tap it. It takes about two minutes.'),
        const SizedBox(height: 12),
        const Text(
            'You can open it again any time: Settings, then "How the buttons work".'),
        const SizedBox(height: 12),
        Text(CurbL10n.t.welcomeLocationWhy),
        const SizedBox(height: 16),
        const _MapMock(highlight: null),
        const SizedBox(height: 12),
        Text(
            'The map is a guide, not a guarantee. The sign on the pole always wins.',
            style: Theme.of(context).textTheme.bodySmall),
      ]);
}

class _ItemPage extends StatelessWidget {
  const _ItemPage(
      {required this.item, required this.step, required this.of, this.footer});
  final String? footer;
  final GuideItem item;
  final int step;
  final int of;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return ListView(padding: const EdgeInsets.all(20), children: [
      Text('Button $step of $of', style: t.labelMedium),
      const SizedBox(height: 8),
      Row(children: [
        _Chip(icon: item.icon, verdictDots: item.id == 'dots'),
        const SizedBox(width: 14),
        Expanded(child: Text(item.title, style: t.titleLarge)),
      ]),
      const SizedBox(height: 14),
      _MapMock(highlight: item.id),
      const SizedBox(height: 14),
      _Block(label: 'Where it is', text: item.where),
      _Block(label: 'What it does', text: item.does),
      _Block(label: 'What you will see', text: item.see),
      if (item.note != null) _Block(label: 'Good to know', text: item.note!),
      if (footer != null) Text(footer!, style: t.bodySmall),
    ]);
  }
}

class _Block extends StatelessWidget {
  const _Block({required this.label, required this.text});
  final String label;
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label,
              style: Theme.of(context)
                  .textTheme
                  .labelLarge
                  ?.copyWith(color: CurbColors.accent)),
          const SizedBox(height: 2),
          Text(text),
        ]),
      );
}

class _Chip extends StatelessWidget {
  const _Chip({required this.icon, this.verdictDots = false});
  final IconData icon;
  final bool verdictDots;
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
        child: verdictDots
            ? Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.check_circle, color: CurbColors.allowed, size: 30),
                Icon(Icons.schedule, color: CurbColors.restricted, size: 30),
                Icon(Icons.block, color: CurbColors.forbidden, size: 30),
              ])
            : CircleAvatar(
                radius: 24,
                backgroundColor: CurbColors.surface,
                child: Icon(icon, color: CurbColors.accent)),
      );
}

/// A small drawing of the map screen with the relevant control glowing, so the person can see WHERE to look.
class _MapMock extends StatelessWidget {
  const _MapMock({required this.highlight});
  final String? highlight;

  bool _on(String id) => highlight == id;

  @override
  Widget build(BuildContext context) {
    Widget glow(String id, Widget child) => DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
                color: _on(id) ? CurbColors.accent : Colors.transparent,
                width: 3),
            boxShadow: _on(id)
                ? [
                    BoxShadow(
                        color: CurbColors.accent.withValues(alpha: 0.6),
                        blurRadius: 10,
                        spreadRadius: 1)
                  ]
                : null,
          ),
          child: Padding(padding: const EdgeInsets.all(2), child: child),
        );
    Widget fab(String id, IconData i) => Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: glow(
              id,
              CircleAvatar(
                  radius: 11,
                  backgroundColor: CurbColors.surface,
                  child: Icon(i, size: 13, color: Colors.white))),
        );
    return Semantics(
      label:
          'Diagram of the map screen${highlight == null ? '' : ' with ${guideItem(highlight!).title} highlighted'}',
      child: ExcludeSemantics(
        child: AspectRatio(
          aspectRatio: 1.35,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: Container(
              color: const Color(0xFF2B3340),
              child: Stack(children: [
                // dots
                for (final d in const [
                  (0.25, 0.45, 0),
                  (0.4, 0.6, 1),
                  (0.55, 0.4, 2),
                  (0.3, 0.7, 0),
                  (0.5, 0.75, 1),
                  (0.62, 0.58, 0)
                ])
                  Align(
                    alignment: Alignment(d.$1 * 2 - 1, d.$2 * 2 - 1),
                    child: glow(
                        'dots',
                        Icon(Icons.circle,
                            size: 10,
                            color: [
                              CurbColors.allowed,
                              CurbColors.restricted,
                              CurbColors.forbidden
                            ][d.$3])),
                  ),
                // top bar
                Positioned(
                  left: 8,
                  right: 8,
                  top: 8,
                  child: Column(children: [
                    glow(
                        'profile',
                        Container(
                          height: 26,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          decoration: BoxDecoration(
                              color: CurbColors.surface,
                              borderRadius: BorderRadius.circular(14)),
                          child: Row(children: [
                            const Icon(Icons.lock,
                                size: 12, color: Colors.white70),
                            const SizedBox(width: 4),
                            const Text('ABC1234',
                                style: TextStyle(
                                    fontSize: 10, color: Colors.white)),
                            const Spacer(),
                            glow(
                                'vault',
                                const Icon(Icons.receipt_long,
                                    size: 13, color: Colors.white)),
                            const SizedBox(width: 6),
                            glow(
                                'settings',
                                const Icon(Icons.settings_outlined,
                                    size: 13, color: Colors.white)),
                          ]),
                        )),
                    const SizedBox(height: 4),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: glow(
                          'missions',
                          Row(mainAxisSize: MainAxisSize.min, children: [
                            for (final l in const ['Park', 'Load', 'Drop'])
                              Container(
                                margin: const EdgeInsets.only(right: 3),
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                    color: CurbColors.surface,
                                    borderRadius: BorderRadius.circular(8)),
                                child: Text(l,
                                    style: const TextStyle(
                                        fontSize: 8, color: Colors.white)),
                              ),
                          ])),
                    ),
                    if (_on('session') ||
                        _on('demo') ||
                        _on('spotphoto') ||
                        _on('walkback'))
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: glow(
                            highlight!,
                            Container(
                              height: 18,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                  color: CurbColors.surface,
                                  borderRadius: BorderRadius.circular(8)),
                              child: Text(
                                  _on('demo')
                                      ? 'Demo data'
                                      : (_on('spotphoto')
                                          ? 'Parked  -  Photo of my spot'
                                          : (_on('walkback')
                                              ? 'Car: 300 m NE, 4 min walk'
                                              : 'Parked  -  I left')),
                                  style: const TextStyle(
                                      fontSize: 8, color: Colors.white)),
                            )),
                      ),
                  ]),
                ),
                // right buttons
                Positioned(
                  right: 8,
                  top: 56,
                  child: Column(children: [
                    fab('zones', Icons.layers),
                    fab('transit', Icons.directions_subway),
                    fab('locate', Icons.my_location),
                    fab('theme', Icons.brightness_auto),
                    fab('view', Icons.threed_rotation),
                    fab('nearby', Icons.list_alt),
                  ]),
                ),
                // park
                Positioned(
                  right: 8,
                  bottom: 8,
                  child: glow(
                      'park',
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 4),
                        decoration: BoxDecoration(
                            color: CurbColors.accent,
                            borderRadius: BorderRadius.circular(14)),
                        child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.local_parking,
                                  size: 12, color: Colors.black),
                              SizedBox(width: 3),
                              Text('I parked here',
                                  style: TextStyle(
                                      fontSize: 9, color: Colors.black)),
                            ]),
                      )),
                ),
                // search
                Positioned(
                  left: 8,
                  bottom: 8,
                  right: 100,
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: glow(
                          'likelihood',
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                                color: CurbColors.surface,
                                borderRadius: BorderRadius.circular(8)),
                            child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.blur_circular,
                                      size: 10, color: Colors.white),
                                  SizedBox(width: 2),
                                  Text('Likelihood',
                                      style: TextStyle(
                                          fontSize: 8, color: Colors.white)),
                                ]),
                          )),
                    ),
                    const SizedBox(height: 3),
                    glow(
                        'search',
                        Container(
                          height: 22,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          decoration: BoxDecoration(
                              color: CurbColors.surface,
                              borderRadius: BorderRadius.circular(12)),
                          child: const Row(children: [
                            Icon(Icons.search, size: 12, color: Colors.white70),
                            SizedBox(width: 4),
                            Text('Where to?',
                                style: TextStyle(
                                    fontSize: 9, color: Colors.white70)),
                          ]),
                        )),
                  ]),
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

class _CheatSheet extends StatelessWidget {
  const _CheatSheet();
  @override
  Widget build(BuildContext context) =>
      ListView(padding: const EdgeInsets.fromLTRB(12, 16, 12, 12), children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text('Cheat sheet',
              style: Theme.of(context).textTheme.titleLarge),
        ),
        const SizedBox(height: 4),
        const Padding(
            padding: EdgeInsets.symmetric(horizontal: 8),
            child: Text(
                'Every control in one list. Find it again in Settings, "How the buttons work".')),
        const SizedBox(height: 8),
        for (final it in kGuideItems)
          ListTile(
            leading: it.id == 'dots'
                ? Icon(Icons.circle, color: CurbColors.accent)
                : Icon(it.icon, color: CurbColors.accent),
            title: Text(it.title),
            subtitle: Text('${it.where}. ${it.does}'),
            isThreeLine: true,
          ),
      ]);
}
