import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import 'maneuvers.dart';
import 'nav_geo.dart';
import 'nav_strings.dart';
import 'reroute_governor.dart';
import 'road_graph.dart';
import 'router.dart';

enum NavState { idle, active, rerouting, arrived, failed }

/// Distances and timings that differ between driving and walking.
class NavProfile {
  const NavProfile({
    required this.walking,
    required this.farM,
    required this.farS,
    required this.nearM,
    required this.nearS,
    required this.arriveM,
    required this.offRouteM,
    required this.hardOffRouteM,
  });
  final bool walking;
  final double farM, farS, nearM, nearS, arriveM, offRouteM, hardOffRouteM;

  static const drive = NavProfile(walking: false, farM: 350, farS: 40, nearM: 70, nearS: 9, arriveM: 30, offRouteM: 35, hardOffRouteM: 80);
  static const walk = NavProfile(walking: true, farM: 90, farS: 25, nearM: 25, nearS: 7, arriveM: 15, offRouteM: 22, hardOffRouteM: 50);
}

/// Live guidance along a [RoutePlan]: where you are on the route, the next instruction, off-route detection with automatic
/// rerouting, and spoken prompts. Position in, state out; it never stores or sends where you have been.
class NavSession extends ChangeNotifier {
  NavSession({
    required this.graph,
    required this.router,
    this.speak,
    this.onArrived,
    this.profile = NavProfile.drive,
    DateTime Function()? clock,
    NavStrings? strings,
  })  : _clock = clock ?? DateTime.now,
        strings = strings ?? NavStrings.english;

  /// Words for the notices and spoken prompts (English unless the screen injects the active language).
  final NavStrings strings;

  final NavProfile profile;

  final RoadGraph graph;
  final Router router;

  /// Spoken output (flutter_tts in the app, a list in tests).
  final void Function(String text)? speak;

  /// Called once on arrival with the destination point, so the app can offer "Park here?".
  final void Function(LatLngPoint dest)? onArrived;
  final DateTime Function() _clock;

  NavState state = NavState.idle;
  RoutePlan? plan;
  List<NavStep> steps = const [];
  int stepIndex = 1; // index of the NEXT instruction (0 is "depart")
  double alongM = 0;
  double crossM = 0;
  double speedMps = 0;
  String currentStreet = '';
  String? notice; // short line for the screen: "Rerouting", "No road nearby"

  int rerouteCount = 0;

  /// The destination as the person chose it (before snapping to a street); lets arrival say which side it is on.
  double? destLat, destLng;
  int get arrivalSide => plan == null || destLat == null || destLng == null ? 0 : arrivalSideOf(plan!.geometry, destLat!, destLng!);
  Snap? _dest;
  int _geomHint = 0;
  late final RerouteGovernor _governor =
      RerouteGovernor(baseM: profile.offRouteM, hardM: profile.hardOffRouteM, stoppedBelowMps: profile.walking ? 0.3 : 2.0);
  DateTime? _lastReroute;
  final Set<int> _farSaid = {}, _nearSaid = {};
  bool _departSaid = false;

  bool get active => state == NavState.active || state == NavState.rerouting;
  double get totalM => plan?.distanceM ?? 0;
  double get remainingM => math.max(0, totalM - alongM);
  double get remainingS => totalM <= 0 ? 0 : (plan!.timeS * remainingM / totalM);
  DateTime get eta => _clock().add(Duration(seconds: remainingS.round()));
  /// Posted speed limit (mph) of the street segment you are on, or null when the city file has none for it (the router then
  /// uses a default speed, which is not a limit and is never shown).
  int? get speedLimitMph {
    final pl = plan;
    if (pl == null || pl.edges.isEmpty || !active) return null;
    var i = 0;
    for (var k = 0; k < pl.edgeGeomStart.length; k++) {
      if (pl.edgeGeomStart[k] <= _geomHint) {
        i = k;
      } else {
        break;
      }
    }
    final seg = graph.segs[graph.eSeg[pl.edges[i]]];
    return seg.speedGuessed ? null : seg.mph;
  }

  NavStep? get nextStep => stepIndex < steps.length ? steps[stepIndex] : null;
  double get distToNextM => nextStep == null ? 0 : math.max(0, nextStep!.alongM - alongM);

  /// Start guiding. Returns false (state failed) when no route exists.
  /// When [preview] is given, the route the person saw and chose is the one driven (no silent recalculation).
  bool start(Snap origin, Snap dest, {double? heading, double speedMps = 0, RoutePlan? preview}) {
    _dest = dest;
    final p = preview ?? router.route(origin, dest, heading: heading, speedMps: speedMps, when: _clock());
    if (p == null) {
      state = NavState.failed;
      notice = strings.noRouteFound;
      plan = null;
      steps = const [];
      notifyListeners();
      return false;
    }
    _adopt(p);
    state = NavState.active;
    notice = null;
    rerouteCount = 0;
    _departSaid = false;
    notifyListeners();
    return true;
  }

  void _adopt(RoutePlan p) {
    plan = p;
    steps = Maneuvers.build(graph, p);
    stepIndex = steps.length > 1 ? 1 : 0;
    alongM = 0;
    crossM = 0;
    _geomHint = 0;
    _governor.reset();
    _farSaid.clear();
    _nearSaid.clear();
    currentStreet = steps.isEmpty ? '' : steps.first.street;
  }

  void stop() {
    state = NavState.idle;
    plan = null;
    steps = const [];
    notice = null;
    notifyListeners();
  }

  /// Feed every location fix. [accuracyM] above ~60 m is ignored for off-route decisions.
  void onPosition(double lat, double lng, {double? speedMps, double? heading, double accuracyM = 10}) {
    if (!active || plan == null) return;
    if (speedMps != null) this.speedMps = speedMps < 0 ? 0 : speedMps;

    if (!_departSaid && steps.isNotEmpty) {
      _departSaid = true;
      speak?.call(NavText.departure(steps.first, steps.length > 1 ? steps[1] : null, walking: profile.walking, strings: strings));
    }

    final proj = _project(lat, lng);
    alongM = proj.along;
    crossM = proj.cross;
    _geomHint = proj.index;

    // arrival
    final dest = plan!.geometry.last;
    final toDest = metersBetween(lat, lng, dest.lat, dest.lng);
    // Straight-line closeness alone is not arrival (a one-way block or a wall can put the street next door a long way round).
    if ((toDest <= profile.arriveM && remainingM <= profile.arriveM * 4) || (remainingM <= 20 && crossM < 40)) {
      state = NavState.arrived;
      notice = null;
      final side = strings.destinationSide(arrivalSide);
      speak?.call(side.isEmpty ? strings.youHaveArrived : '${strings.youHaveArrived}. $side');
      onArrived?.call(dest);
      notifyListeners();
      return;
    }

    // off route?
    if (_governor.offRoute(now: _clock(), crossM: crossM, accuracyM: accuracyM, speedMps: speedMps)) {
      _reroute(lat, lng, heading);
      return;
    }

    // advance the next-instruction pointer
    while (stepIndex < steps.length - 1 && steps[stepIndex].alongM <= alongM + 8) {
      currentStreet = steps[stepIndex].street.isEmpty ? currentStreet : steps[stepIndex].street;
      stepIndex++;
    }
    _prompts();
    notifyListeners();
  }

  /// A "in half a mile, turn left" prompt only makes sense when the road BEFORE the turn is longer than the warning distance.
  /// (The previous test also added the length of the road AFTER the turn, so a short block before a turn followed by a long
  /// road produced a far warning right on top of the previous turn's own prompt.)
  @visibleForTesting
  static bool farPromptFits({required double stretchBeforeM, required double farM}) => stretchBeforeM > farM;

  void _prompts() {
    final s = nextStep;
    if (s == null || speak == null) return;
    final d = distToNextM;
    final far = math.max(profile.farM, speedMps * profile.farS);
    final near = math.max(profile.nearM, speedMps * profile.nearS);
    if (d <= near) {
      if (_nearSaid.add(stepIndex)) speak!(NavText.announcement(s, d < 40 ? 0 : d, walking: profile.walking, strings: strings));
    } else if (d <= far && farPromptFits(stretchBeforeM: s.alongM - (stepIndex > 0 ? steps[stepIndex - 1].alongM : 0), farM: far)) {
      if (_farSaid.add(stepIndex)) speak!(NavText.announcement(s, d, walking: profile.walking, strings: strings));
    }
  }

  void _reroute(double lat, double lng, double? heading) {
    final now = _clock();
    if (_lastReroute != null && now.difference(_lastReroute!) < const Duration(seconds: 4)) return; // belt and braces; the governor decides
    _lastReroute = now;
    final here = graph.snap(lat, lng, maxM: 120);
    if (here == null) {
      notice = strings.noRoadNearby;
      notifyListeners();
      return;
    }
    state = NavState.rerouting;
    notice = strings.rerouting;
    notifyListeners();
    final p = router.route(here, _dest!, heading: heading, speedMps: speedMps, when: now);
    if (p == null) {
      state = NavState.active;
      notice = strings.noRouteFromHere;
      notifyListeners();
      return;
    }
    _adopt(p);
    rerouteCount++;
    _governor.rerouted(now);
    state = NavState.active;
    notice = null;
    _departSaid = true;
    speak?.call(NavText.rerouted(steps.length > 1 ? steps[1] : null, walking: profile.walking, strings: strings));
    notifyListeners();
  }

  ({double along, double cross, int index}) _project(double lat, double lng) {
    final g = plan!.geometry;
    final cum = plan!.cumulativeM;
    var bestCross = double.infinity, bestAlong = alongM, bestIdx = _geomHint;
    final lo = math.max(0, _geomHint - 3), hi = math.min(g.length - 2, _geomHint + 80);
    for (var i = lo; i <= hi; i++) {
      final p = projectOnSegment(lat, lng, g[i].lat, g[i].lng, g[i + 1].lat, g[i + 1].lng);
      if (p.distM < bestCross) {
        bestCross = p.distM;
        bestIdx = i;
        bestAlong = cum[i] + p.t * (cum[i + 1] - cum[i]);
      }
    }
    if (bestCross.isInfinite) return (along: alongM, cross: crossM, index: _geomHint);
    // never move backwards by more than GPS noise
    if (bestAlong < alongM - 40) bestAlong = alongM;
    return (along: bestAlong, cross: bestCross, index: bestIdx);
  }
}
