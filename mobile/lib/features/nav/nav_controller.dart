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
import '../../core/nav/nav_strings.dart';
import '../../core/nav/nav_session.dart';
import '../../core/nav/battery_guard.dart';
import '../../core/nav/nav_resume.dart';
import '../../core/nav/road_graph.dart';
import '../../core/nav/router.dart';
import '../../core/nav/tolls.dart';

enum NavPhase { loading, search, preview, guiding, arrived, error }

/// One fix from the phone's location provider.
class NavFix {
  const NavFix(this.lat, this.lng, {this.speedMps, this.heading, this.accuracyM = 10, this.timestamp, this.speedAccuracyMps, this.isMocked = false});
  final double lat;
  final double lng;
  final double? speedMps;
  final double? heading;
  final double accuracyM;

  /// When the phone took the fix (null in tests and older sources). Needed to integrate speed into distance without being fooled
  /// by a burst of delayed fixes.
  final DateTime? timestamp;

  /// Reported error of [speedMps] in m/s, when the phone says (0 or negative from the plugin means unknown, stored as null).
  final double? speedAccuracyMps;

  /// True when Android flags the fix as coming from a mock-location app. Such fixes must never be counted as distance.
  final bool isMocked;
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

/// Removes every navigation setting and the unfinished trip kept on the phone ("Delete all my data").
Future<void> clearNavPrefs() async {
  final prefs = await SharedPreferences.getInstance();
  for (final k in prefs.getKeys().where((k) => k.startsWith('nav.')).toList()) {
    await prefs.remove(k);
  }
}

/// Keeps the unfinished trip and small marks in shared preferences (on the phone only).
class SharedResumeStore implements ResumeStore {
  static const _trip = 'nav.resume.trip';
  @override
  Future<String?> read() async => (await SharedPreferences.getInstance()).getString(_trip);
  @override
  Future<void> write(String v) async => (await SharedPreferences.getInstance()).setString(_trip, v);
  @override
  Future<void> clear() async => (await SharedPreferences.getInstance()).remove(_trip);
  @override
  Future<bool> flag(String key) async => (await SharedPreferences.getInstance()).getBool(key) ?? false;
  @override
  Future<void> setFlag(String key) async => (await SharedPreferences.getInstance()).setBool(key, true);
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

  /// Forget a failed load so the next try starts again.
  static void resetCache() {
    _loading = null;
    _loadingWalk = null;
  }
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

  /// Longest the route preview waits for the live feeds. Each feed has its own 6 s timeout; run one after the other they
  /// could hold the screen for 18 s on a bad connection. They now run side by side and the preview waits at most this long.
  static const liveBudget = Duration(seconds: 4);

  /// Pull today's closures and weather into the route costs. Safe to call offline: it keeps whatever it had. A feed that
  /// answers after the budget still lands in [conditions] (and the feed caches), so the next route uses it.
  Future<void> refreshLive(int borough) async {
    if (walking) return;
    final closuresDone = feeds.closures().then((c) {
      if (c != null) conditions.closedSegs = RouteConditions.matchClosures(graph, c);
    });
    final weatherDone = feeds.weatherOrNull(borough).then((w) {
      conditions.weatherUnchecked = w == null;
      conditions.weather = w ?? WeatherKind.clear;
    });
    try {
      await Future.wait([closuresDone, weatherDone]).timeout(liveBudget);
    } on TimeoutException {
      // silent-ok: a slow feed must not hold the route preview; its late answer is still applied for the next route
    }
  }
}

/// Screen logic for "drive to ...": search, preview, live guidance, arrival. No map code here, so it is testable.
class NavController extends ChangeNotifier {
  NavController({required this.positions, this.speak, this.walking = false, Future<NavData> Function()? loader, DateTime Function()? clock, TollPrefsStore? tollStore, NavStrings? strings, ResumeStore? resumeStore, BatteryGuard? battery})
      : strings = strings ?? NavStrings.english,
        _resume = NavResume(resumeStore ?? MemoryResumeStore(), clock: clock),
        _battery = battery ?? BatteryGuard.instance,
        _loader = loader ?? (walking ? NavData.loadWalking : NavData.load),
        _tollStore = tollStore ?? SharedTollPrefsStore(),
        _clock = clock ?? DateTime.now;

  final NavPositionSource positions;
  final void Function(String text)? speak;

  /// Words for errors and spoken prompts (English unless the screen injects the active language).
  final NavStrings strings;

  /// True for the on-foot screen: walking graph, walking speed, no tolls or driving wording.
  final bool walking;
  final Future<NavData> Function() _loader;
  final DateTime Function() _clock;
  final TollPrefsStore _tollStore;
  final NavResume _resume;
  final BatteryGuard _battery;

  /// An unfinished trip from before the app was closed, offered once on the search screen (same mode only).
  ResumeTrip? pendingTrip;

  /// True when the one-time 'allow in battery settings' tip should show during guidance.
  bool batteryTip = false;

  /// Bumped by every choose/start/end so a slow route calculation cannot overwrite a newer screen state.
  int _gen = 0;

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
      try {
        final t = await _resume.pending();
        if (t != null && t.walking == walking) pendingTrip = t;
      } catch (e, st) {
        CrashLog.recordError('nav resume read', e, st);
      }
    } catch (e, st) {
      CrashLog.recordError('nav data load', e, st);
      NavData.resetCache(); // a failed load must not be remembered forever
      error = strings.errLoadStreetData;
      phase = NavPhase.error;
    }
    notifyListeners();
  }

  /// Try loading the street data again after a failure.
  Future<void> retry() async {
    phase = NavPhase.loading;
    error = null;
    notifyListeners();
    await init();
  }

  /// Continue the trip that was in progress when the app closed.
  Future<void> resumePending() async {
    final t = pendingTrip;
    pendingTrip = null;
    if (t == null) return;
    await chooseAt(t.label, t.lat, t.lng);
  }

  void dismissPending() {
    pendingTrip = null;
    unawaited(_resume.finished().catchError((Object e, StackTrace st) => CrashLog.recordError('nav resume clear', e, st)));
    notifyListeners();
  }

  Future<void> openBatterySettings() async {
    batteryTip = false;
    await _resume.markBatteryTipShown();
    await _battery.openSettings();
    notifyListeners();
  }

  Future<void> dismissBatteryTip() async {
    batteryTip = false;
    await _resume.markBatteryTipShown();
    notifyListeners();
  }

  Future<void> _checkBatteryTip() async {
    try {
      final u = await _battery.unrestricted();
      final asked = await _resume.batteryTipShown();
      if (BatteryGuard.shouldPrompt(unrestricted: u, alreadyAsked: asked) && phase == NavPhase.guiding && !_disposed) {
        batteryTip = true;
        notifyListeners();
      }
    } catch (e, st) {
      CrashLog.recordError('nav battery check', e, st);
    }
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
    final gen = ++_gen;
    final fix = await positions.current();
    if (gen != _gen || _disposed) return; // a newer tap, Start or End took over
    if (fix == null) {
      _fail(strings.errTurnOnLocation);
      return;
    }
    lastFix = fix;
    final from = d.graph.snap(fix.lat, fix.lng, maxM: 250);
    if (from == null) {
      _fail(strings.errNotNearStreet);
      return;
    }
    final to = d.geocoder.snapFor(r);
    if (to == null) {
      _fail(strings.errPlaceNotOnStreet);
      return;
    }
    await d.refreshLive(d.graph.segs[from.seg].borough);
    if (gen != _gen || _disposed) return;
    final plan = d.router.route(from, to, heading: walking ? null : fix.heading, speedMps: walking ? 0 : fix.speedMps ?? 0, when: _clock());
    if (plan == null) {
      _fail(walking ? strings.errNoWalkRoute(r.label) : strings.errNoDriveRoute(r.label));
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
      _fail(walking ? strings.errSpotNotNearWalk : strings.errSpotNotNearDrive);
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
    _gen++;
    previewPlan = null;
    destination = null;
    phase = NavPhase.search;
    notifyListeners();
  }

  /// Start guidance with the previewed route.
  void start() {
    final d = data, plan = previewPlan;
    if (d == null || plan == null) return;
    _gen++;
    final s = NavSession(
      graph: d.graph,
      router: d.router,
      speak: (t) {
        if (!muted) speak?.call(t);
      },
      onArrived: (_) {
        phase = NavPhase.arrived;
        _sub?.cancel();
        unawaited(_resume.finished().catchError((Object e, StackTrace st) => CrashLog.recordError('nav resume clear', e, st)));
        notifyListeners();
      },
      profile: walking ? NavProfile.walk : NavProfile.drive,
      clock: _clock,
      strings: strings,
    );
    s.addListener(notifyListeners);
    session = s;
    // Drive the route that was previewed unless the person has moved well away from where it begins (then recalculate).
    final fix = lastFix;
    final o = plan.geometry.isEmpty ? null : plan.geometry.first;
    final moved = fix != null && o != null && metersBetween(fix.lat, fix.lng, o.lat, o.lng) > 80;
    s.destLat = destination?.lat;
    s.destLng = destination?.lng;
    if (!s.start(plan.origin, plan.dest, heading: walking ? null : lastFix?.heading, speedMps: walking ? 0 : lastFix?.speedMps ?? 0, preview: moved ? null : plan)) {
      _fail(walking ? strings.errNoWalkRouteShort : strings.errNoDriveRouteShort);
      return;
    }
    phase = NavPhase.guiding;
    final dest = destination;
    if (dest != null) {
      unawaited(_resume.started(label: dest.label, lat: dest.lat, lng: dest.lng, walking: walking).catchError((Object e, StackTrace st) => CrashLog.recordError('nav resume save', e, st)));
    }
    unawaited(_checkBatteryTip());
    _sub?.cancel();
    _sub = positions.stream().listen(_onFix, onError: (Object e, StackTrace st) {
      CrashLog.recordError('nav position stream', e, st);
      session?.notice = strings.errTurnOnLocation; // the screen shows this line instead of freezing on the last turn
      notifyListeners();
    });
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
    _gen++;
    unawaited(_resume.finished().catchError((Object e, StackTrace st) => CrashLog.recordError('nav resume clear', e, st)));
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
String routeSummary(RoutePlan p, {NavStrings? strings}) => '${NavText.duration(p.timeS, strings: strings)} · ${NavText.distance(p.distanceM, strings: strings)}';
