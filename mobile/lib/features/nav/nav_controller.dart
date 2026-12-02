import 'dart:async';

import 'package:flutter/foundation.dart';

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

/// Loads the citywide road data once and keeps it for the app's life.
class NavData {
  NavData(this.graph, {TrafficModel? traffic, LiveFeeds? feeds})
      : geocoder = Geocoder(graph),
        feeds = feeds ?? LiveFeeds() {
    conditions = RouteConditions(graph: graph, traffic: traffic, zone: CongestionZone.fromGraph(graph));
    router = conditions.makeRouter();
  }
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
        final d = NavData(g, traffic: traffic);
        g.warmUp();
        return d;
      }();

  /// Pull today's closures and weather into the route costs. Safe to call offline: it keeps whatever it had.
  Future<void> refreshLive(int borough) async {
    final closures = await feeds.closures();
    if (closures != null) conditions.closedSegs = RouteConditions.matchClosures(graph, closures);
    conditions.weather = await feeds.weather(borough);
  }
}

/// Screen logic for "drive to ...": search, preview, live guidance, arrival. No map code here, so it is testable.
class NavController extends ChangeNotifier {
  NavController({required this.positions, this.speak, Future<NavData> Function()? loader, DateTime Function()? clock})
      : _loader = loader ?? NavData.load,
        _clock = clock ?? DateTime.now;

  final NavPositionSource positions;
  final void Function(String text)? speak;
  final Future<NavData> Function() _loader;
  final DateTime Function() _clock;

  NavPhase phase = NavPhase.loading;
  String? error;
  NavData? data;
  List<GeoResult> results = const [];
  GeoResult? destination;
  NavSession? session;
  RoutePlan? previewPlan;
  String conditionsNote = '';
  NavFix? lastFix;
  bool muted = false;
  bool _disposed = false;
  StreamSubscription<NavFix>? _sub;

  Future<void> init() async {
    try {
      data = await _loader();
      if (_disposed) return;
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
    final plan = d.router.route(from, to, heading: fix.heading, speedMps: fix.speedMps ?? 0, when: _clock());
    if (plan == null) {
      _fail('No driving route found to ${r.label}.');
      return;
    }
    previewPlan = plan;
    conditionsNote = d.conditions.describe(_clock());
    phase = NavPhase.preview;
    error = null;
    notifyListeners();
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
      clock: _clock,
    );
    s.addListener(notifyListeners);
    session = s;
    if (!s.start(plan.origin, plan.dest, heading: lastFix?.heading, speedMps: lastFix?.speedMps ?? 0)) {
      _fail('No driving route found.');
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
