import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/diagnostics/crash_log.dart';
import 'package:flutter/services.dart' show rootBundle;

import '../../core/nav/conditions.dart';
import '../../core/nav/geocoder.dart';
import '../../core/nav/live_feeds.dart';
import '../../core/nav/maneuvers.dart';
import '../../core/nav/nav_geo.dart';
import '../../core/nav/nav_session.dart';
import '../../core/nav/road_graph.dart';
import '../../core/nav/router.dart';
import '../../core/nav/tolls.dart';

enum NavPhase { loading, search, preview, guiding, arrived, error }

/// One fix from the phone's location provider.
class NavFix {
  const NavFix(this.lat, this.lng, {this.speedMps, this.heading, this.accuracyM = 10});
  final double lat;
  final double lng;
  final double? speedMps;
  final double? heading;
  final double accuracyM;
}

/// Where fixes come from. The app uses Geolocator; tests pass a fake.
abstract class NavPositionSource {
  Future<NavFix?> current();
  Stream<NavFix> stream();
}

/// Remembers the driver's toll choices (how much to avoid tolls, E-ZPass or not) on the phone only.
abstract class TollPrefsStore {
  Future<void> load(TollPrefs into);
  Future<void> save(TollPrefs from);
}

class SharedTollPrefsStore implements TollPrefsStore {
  @override
  Future<void> load(TollPrefs into) async {
    final sp = await SharedPreferences.getInstance();
    final m = sp.getString('nav.toll.mode'), pay = sp.getString('nav.toll.pay');
    for (final v in TollMode.values) {
      if (v.name == m) into.mode = v;
    }
    for (final v in TollPayment.values) {
      if (v.name == pay) into.payment = v;
    }
  }

  @override
  Future<void> save(TollPrefs from) async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString('nav.toll.mode', from.mode.name);
    await sp.setString('nav.toll.pay', from.payment.name);
  }
}

/// In-memory store for tests.
class MemoryTollPrefsStore implements TollPrefsStore {
  String? mode, pay;
  @override
  Future<void> load(TollPrefs into) async {
    for (final v in TollMode.values) {
      if (v.name == mode) into.mode = v;
    }
    for (final v in TollPayment.values) {
      if (v.name == pay) into.payment = v;
    }
  }

  @override
  Future<void> save(TollPrefs from) async {
    mode = from.mode.name;
    pay = from.payment.name;
  }
}

/// Loads the citywide road data once and keeps it for the app's life.
class NavData {
  NavData(this.graph, {TrafficModel? traffic, TollTable? tolls, LiveFeeds? feeds})
      : walking = false,
        geocoder = Geocoder(graph),
        feeds = feeds ?? LiveFeeds() {
    conditions = RouteConditions(graph: graph, traffic: traffic, zone: CongestionZone.fromGraph(graph), tollTable: tolls);
    router = conditions.makeRouter();
  }

  /// Pedestrian data: the walking graph, a walking-speed router, no traffic, tolls, weather or closures.
  NavData.walking(this.graph, {LiveFeeds? feeds})
      : walking = true,
        geocoder = Geocoder(graph),
        feeds = feeds ?? LiveFeeds() {
    conditions = RouteConditions(graph: graph);
    router = Router(graph, fixedSpeedMps: walkingMps, allowUTurns: true, turns: walkingTurnCosts, timeFactor: _walkFactor);
  }

  /// Step streets are slower than level ground (a guess, flagged: no step counts are in the data).
  static double _walkFactor(RoadSeg seg, int segIndex, DateTime? when) => seg.rwType == 7 ? 1.5 : 1.0;

  final bool walking;
  final RoadGraph graph;
  final Geocoder geocoder;
  final LiveFeeds feeds;
  late final RouteConditions conditions;
  late final Router router;

  static Future<NavData>? _loading;
  static Future<NavData> load() => _loading ??= () async {
        final g = await RoadGraph.loadAsset();
        TrafficModel? traffic;
        try {
          traffic = TrafficModel.fromJsonString(await rootBundle.loadString('assets/nav/speed_profile.json'));
        } catch (e, st) {
          CrashLog.recordError('nav speed profile', e, st);
        }
        TollTable? tolls;
        try {
          tolls = TollTable.fromJsonString(await rootBundle.loadString('assets/nav/tolls.json'));
        } catch (e, st) {
          CrashLog.recordError('nav toll table', e, st);
        }
        final d = NavData(g, traffic: traffic, tolls: tolls);
        g.warmUp();
        return d;
      }();

  static Future<NavData>? _loadingWalk;
  static Future<NavData> loadWalking() => _loadingWalk ??= () async {
        final g = await RoadGraph.loadAsset(path: 'assets/nav/nyc_walk.cwg');
        final d = NavData.walking(g);
        g.warmUp();
        return d;
      }();

  /// Pull today's closures and weather into the route costs. Safe to call offline: it keeps whatever it had.
  Future<void> refreshLive(int borough) async {
    if (walking) return;
    final closures = await feeds.closures();
    if (closures != null) conditions.closedSegs = RouteConditions.matchClosures(graph, closures);
    conditions.weather = await feeds.weather(borough);
  }
}

/// Screen logic for "drive to ...": search, preview, live guidance, arrival. No map code here, so it is testable.
class NavController extends ChangeNotifier {
  NavController({required this.positions, this.speak, this.walking = false, Future<NavData> Function()? loader, DateTime Function()? clock, TollPrefsStore? tollStore})
      : _loader = loader ?? (walking ? NavData.loadWalking : NavData.load),
        _tollStore = tollStore ?? SharedTollPrefsStore(),
        _clock = clock ?? DateTime.now;

  final NavPositionSource positions;
  final void Function(String text)? speak;

  /// True for the on-foot screen: walking graph, walking speed, no tolls or driving wording.
  final bool walking;
  final Future<NavData> Function() _loader;
  final DateTime Function() _clock;
  final TollPrefsStore _tollStore;

  NavPhase phase = NavPhase.loading;
  String? error;
  NavData? data;
  List<GeoResult> results = const [];
  GeoResult? destination;
  NavSession? session;
  RoutePlan? previewPlan;
  String conditionsNote = '';

  /// What the previewed route costs in tolls.
  TollQuote quote = TollQuote.none;

  /// A cheaper-in-tolls alternative to the previewed route, when one exists, with how much longer it takes.
  RoutePlan? cheaperPlan;
  TollQuote? cheaperQuote;
  double cheaperExtraS = 0;
  NavFix? lastFix;
  bool muted = false;
  bool _disposed = false;
  StreamSubscription<NavFix>? _sub;

  Future<void> init() async {
    try {
      data = await _loader();
      if (_disposed) return;
      try {
        await _tollStore.load(data!.conditions.tollPrefs);
      } catch (e, st) {
        CrashLog.recordError('nav toll prefs load', e, st);
      }
      phase = NavPhase.search;
    } catch (e, st) {
      CrashLog.recordError('nav data load', e, st);
      error = 'Could not load the street data.';
      phase = NavPhase.error;
    }
    notifyListeners();
  }

  void search(String q) {
    final d = data;
    if (d == null) return;
    final t = q.trim();
    if (t.length < 2) {
      results = const [];
    } else {
      final near = lastFix == null ? null : LatLngPoint(lastFix!.lat, lastFix!.lng);
      results = d.geocoder.search(t, near: near);
      if (results.isEmpty) {
        // fall back to street-name completion so partial typing still shows something
        results = [
          for (final s in d.geocoder.suggestStreets(t, limit: 6))
            ...d.geocoder.search(s, limit: 1, near: near),
        ];
      }
    }
    notifyListeners();
  }

  /// Pick a result and compute the route from the current position.
  Future<void> choose(GeoResult r) async {
    final d = data;
    if (d == null) return;
    destination = r;
    final fix = await positions.current();
    if (fix == null) {
      _fail('Turn on location to get directions from where you are.');
      return;
    }
    lastFix = fix;
    final from = d.graph.snap(fix.lat, fix.lng, maxM: 250);
    if (from == null) {
      _fail('You are not near a mapped street. Move to a road and try again.');
      return;
    }
    final to = d.geocoder.snapFor(r);
    if (to == null) {
      _fail('That place is not on a mapped street.');
      return;
    }
    await d.refreshLive(d.graph.segs[from.seg].borough);
    final plan = d.router.route(from, to, heading: walking ? null : fix.heading, speedMps: walking ? 0 : fix.speedMps ?? 0, when: _clock());
    if (plan == null) {
      _fail(walking
          ? 'No walking route to ${r.label}. A river or highway may be in the way (Staten Island, for one, has no walkable link to the rest of the city).'
          : 'No driving route found to ${r.label}.');
      return;
    }
    previewPlan = plan;
    if (walking) {
      quote = TollQuote.none;
      conditionsNote = '';
    } else {
      _priceAndAlternative(d, from, to, fix, plan);
      conditionsNote = d.conditions.describe(_clock());
    }
    phase = NavPhase.preview;
    error = null;
    notifyListeners();
  }

  void _priceAndAlternative(NavData d, Snap from, Snap to, NavFix fix, RoutePlan plan) {
    final cond = d.conditions;
    final now = _clock();
    quote = cond.quote(plan, now);
    cheaperPlan = null;
    cheaperQuote = null;
    cheaperExtraS = 0;
    if (!quote.hasTolls || cond.tolls == null || cond.tollPrefs.mode == TollMode.avoid) return;
    final saved = cond.tollPrefs.mode;
    cond.tollPrefs.mode = TollMode.avoid;
    try {
      final alt = d.router.route(from, to, heading: fix.heading, speedMps: fix.speedMps ?? 0, when: now);
      if (alt != null) {
        final aq = cond.quote(alt, now);
        if (aq.total < quote.total - 0.005) {
          cheaperPlan = alt;
          cheaperQuote = aq;
          cheaperExtraS = alt.timeS - plan.timeS;
        }
      }
    } finally {
      cond.tollPrefs.mode = saved;
    }
  }

  /// Switch the preview to the cheaper-in-tolls route.
  void useCheaperRoute() {
    final alt = cheaperPlan, q = cheaperQuote;
    if (alt == null || q == null) return;
    previewPlan = alt;
    quote = q;
    cheaperPlan = null;
    cheaperQuote = null;
    cheaperExtraS = 0;
    notifyListeners();
  }

  TollPrefs? get tollPrefs => data?.conditions.tollPrefs;

  /// Change a toll choice, remember it, and refresh the route if one is on screen.
  Future<void> setTolls({TollMode? mode, TollPayment? payment}) async {
    final d = data;
    if (d == null) return;
    final p = d.conditions.tollPrefs;
    if (mode != null) p.mode = mode;
    if (payment != null) p.payment = payment;
    try {
      await _tollStore.save(p);
    } catch (e, st) {
      CrashLog.recordError('nav toll prefs save', e, st);
    }
    final dest = destination;
    if (phase == NavPhase.preview && dest != null) {
      await choose(dest);
    } else {
      notifyListeners();
    }
  }

  /// Route to a known spot (the saved car, a map point) instead of a searched address.
  Future<void> chooseAt(String label, double lat, double lng) async {
    final d = data;
    if (d == null) return;
    final s = d.graph.snap(lat, lng, maxM: 150);
    if (s == null) {
      destination = GeoResult(label: label, lat: lat, lng: lng, kind: GeoKind.address);
      _fail(walking ? 'That spot is not near a mapped street or path.' : 'That spot is not near a mapped street.');
      return;
    }
    await choose(GeoResult(label: label, lat: lat, lng: lng, kind: GeoKind.address, seg: s.seg, borough: d.graph.segs[s.seg].borough));
  }

  void _fail(String message) {
    error = message;
    phase = NavPhase.search;
    notifyListeners();
  }

  void backToSearch() {
    previewPlan = null;
    destination = null;
    phase = NavPhase.search;
    notifyListeners();
  }

  /// Start guidance with the previewed route.
  void start() {
    final d = data, plan = previewPlan;
    if (d == null || plan == null) return;
    final s = NavSession(
      graph: d.graph,
      router: d.router,
      speak: (t) {
        if (!muted) speak?.call(t);
      },
      onArrived: (_) {
        phase = NavPhase.arrived;
        _sub?.cancel();
        notifyListeners();
      },
      profile: walking ? NavProfile.walk : NavProfile.drive,
      clock: _clock,
    );
    s.addListener(notifyListeners);
    session = s;
    if (!s.start(plan.origin, plan.dest, heading: walking ? null : lastFix?.heading, speedMps: walking ? 0 : lastFix?.speedMps ?? 0)) {
      _fail(walking ? 'No walking route found.' : 'No driving route found.');
      return;
    }
    phase = NavPhase.guiding;
    _sub?.cancel();
    _sub = positions.stream().listen(_onFix);
    notifyListeners();
  }

  void _onFix(NavFix f) {
    lastFix = f;
    session?.onPosition(f.lat, f.lng, speedMps: f.speedMps, heading: f.heading, accuracyM: f.accuracyM);
    notifyListeners();
  }

  void toggleMute() {
    muted = !muted;
    notifyListeners();
  }

  /// End guidance and go back to search.
  void end() {
    _sub?.cancel();
    session?.removeListener(notifyListeners);
    session?.stop();
    session = null;
    previewPlan = null;
    destination = null;
    phase = NavPhase.search;
    notifyListeners();
  }

  /// The route currently shown on the map: the live one while guiding, else the preview.
  RoutePlan? get shownPlan => session?.plan ?? previewPlan;

  @override
  void dispose() {
    _disposed = true;
    _sub?.cancel();
    super.dispose();
  }
}

/// Short summary line for the preview card: "12 min · 4.2 mi".
String routeSummary(RoutePlan p) => '${NavText.duration(p.timeS)} · ${NavText.distance(p.distanceM)}';
