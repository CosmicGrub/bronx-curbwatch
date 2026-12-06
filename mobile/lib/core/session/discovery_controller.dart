import 'dart:async';

import 'package:flutter/foundation.dart';

import '../diagnostics/crash_log.dart';
import '../engine/destination_ranker.dart';
import '../engine/stay_cost.dart';
import '../engine/wait_then_park.dart';
import '../engine/rule_evaluator.dart';
import '../engine/spot_likelihood.dart';
import '../location/geo_utils.dart';
import '../models/curb_models.dart';
import '../models/override_state.dart';
import '../models/street_risk.dart';
import '../sync/geosearch.dart';
import '../sync/nyc_open_data.dart';
import '../util/bounded_map.dart';
import 'arrival_plan.dart';
import 'session_controller.dart';

/// A rule-engine verdict and the spot-likelihood estimate for one curb at one arrival time.
class ArrivalEstimate {
  const ArrivalEstimate({required this.verdict, required this.likelihood, required this.arrival});
  final CurbVerdict verdict;
  final SpotLikelihood likelihood;
  final DateTime arrival;
}

typedef EstimateFn = Future<ArrivalEstimate> Function(CurbSegment segment, DateTime arrivalWall);
typedef NearSegmentsFn = Future<List<({CurbSegment segment, double distanceM})>> Function(double lat, double lng, double radiusM, int limit);

/// Prepares one ranking pass: loads shared state (vault paper signs) ONCE for arrival time `at` and returns the
/// estimator to use for every curb in that pass.
typedef EstimatorFactory = Future<EstimateFn> Function(DateTime arrivalWall, {Duration? minHorizon});
typedef GarageFn = Future<List<GarageFit>> Function(double lat, double lng);

/// Builds [ArrivalEstimate]s from a [SessionController]'s data (profile, overrides, closures, permits, ticket stats).
class DiscoveryService {
  DiscoveryService(this.c, {this.stayOf});
  final SessionController c;

  /// The stay the person planned for this destination search (null = none chosen).
  final Duration? Function()? stayOf;
  final Map<String, StreetRisk?> _riskCache = {};
  static const _riskCacheMax = 512;

  Future<StreetRisk?> _risk(String street) async {
    if (_riskCache.containsKey(street)) return _riskCache[street];
    final r = await c.db.streetRisk(street);
    // Bounded: evict the oldest entry (insertion order) so a long session cannot grow this without limit.
    if (_riskCache.length >= _riskCacheMax) _riskCache.remove(_riskCache.keys.first);
    return _riskCache[street] = r;
  }

  /// Build an estimator for one ranking pass: ONE vault read for the whole pass, shared by every curb in it.
  Future<EstimateFn> estimatorFor(DateTime arrival, {Duration? minHorizon}) async {
    final stay = stayOf?.call();
    var horizon = stay ?? c.mission.horizon;
    // A "legal soon" re-check looks past the wait: paper signs that start later must not be missing from it.
    if (minHorizon != null && minHorizon > horizon) horizon = minHorizon;
    final temp = await c.buildTempRules(arrival, horizon);
    return (seg, at) => estimate(seg, at, tempRules: temp, stay: stay);
  }

  /// Evaluate [seg] at [arrival]. Pass [knownNow] to reuse an already computed verdict when arrival is the present.
  Future<ArrivalEstimate> estimate(CurbSegment seg, DateTime arrival, {CurbVerdict? knownNow, int ruleCount = -1, Map<String, List<SignRule>>? tempRules, Duration? stay}) async {
    // One permits read serves both the verdict and the active-permit count (it used to be read twice per curb).
    final permits = await c.db.permitsFor(seg.segmentId, endingAfter: arrival);
    final verdict = knownNow ?? await c.evaluateSegment(seg, nowWall: arrival, tempRules: tempRules, permits: permits, stay: stay);
    final active = permits.where((p) => !p.start.isAfter(arrival)).length;
    final closures = c.closures.isEmpty
        ? const <NycClosure>[]
        : ClosureMatcher.affecting(segmentStreet: seg.street, lat: seg.lat, lng: seg.lng, closures: c.closures, wallNow: arrival);
    final risk = await _risk(seg.street);
    final l = SpotLikelihood.estimate(SpotLikelihoodInput.fromVerdict(
      verdict: verdict,
      arrival: arrival,
      zoneType: seg.zoneType,
      risk: risk,
      roadwayClosures: closures.where((x) => x.impact == ClosureImpact.roadway).length,
      sidewalkClosures: closures.where((x) => x.impact == ClosureImpact.sidewalkOnly).length,
      activePermits: active,
      ruleCount: ruleCount,
    ));
    return ArrivalEstimate(verdict: verdict, likelihood: l, arrival: arrival);
  }
}

/// Map-layer likelihood scores and destination search state. UI-free so it can be unit tested with fakes.
class DiscoveryController extends ChangeNotifier {
  DiscoveryController({
    required this.geo,
    required this.arrival,
    required this.nowWall,
    required this.nearSegments,
    required this.estimate,
    required this.garagesNear,
    required this.visibleSegments,
    this.estimatorFor,
    this.walkMetersPerMinute = _defaultWalk,
    this.overridesFresh = _never,
  }) {
    arrival.addListener(_onArrivalChanged);
  }

  /// Wire to the real app: SessionController data, NYC GeoSearch.
  factory DiscoveryController.forSession(SessionController c, {GeoSearchClient? geo}) {
    late final DiscoveryController ctl;
    final svc = DiscoveryService(c, stayOf: () => ctl.stay);
    ctl = DiscoveryController(
      geo: geo ?? GeoSearchClient(),
      arrival: c.arrival,
      nowWall: NycClock.nowWall,
      nearSegments: (lat, lng, r, n) => c.db.segmentsNear(lat, lng, radiusM: r, limit: n),
      estimate: (seg, at) => svc.estimate(seg, at),
      estimatorFor: svc.estimatorFor,
      walkMetersPerMinute: () => c.settings.value.walkMetersPerMinute,
      overridesFresh: () => WaitThenPark.overridesFresh(
          fromServer: c.overrides.fromServer,
          checkedAt: c.overridesCheckedAt,
          refreshFailed: c.overridesRefreshFailed,
          realNow: DateTime.now().toUtc()),
      garagesNear: (lat, lng) async => RuleEvaluator.rankGarages(c.effectiveProfile, await c.db.garagesNear(lat, lng), lat, lng, haversineM),
      visibleSegments: () => [for (final e in c.filteredNearby) e.segment],
    );
    return ctl;
  }

  static double _defaultWalk() => WalkEstimate.metersPerMinute;
  static bool _never() => false;

  /// True only when the weather and suspension data was fetched recently. Without it no "legal soon" claim is made.
  final bool Function() overridesFresh;

  /// Curbs that are blocked now but confirmed legal within the hour (arrival "now" only), soonest first.
  Map<String, WaitInfo> waits = const {};

  List<DestinationCandidate> get waitResults {
    final l = [for (final r in results) if (waits.containsKey(r.segment.segmentId)) r];
    l.sort((a, b) => waits[a.segment.segmentId]!.minutes.compareTo(waits[b.segment.segmentId]!.minutes));
    return l.take(4).toList();
  }

  /// Walking speed for the walk-time estimates (Settings: slow 60 / normal 80 / fast 100 m per minute).
  final double Function() walkMetersPerMinute;

  final GeoSearchClient geo;
  final ArrivalPlan arrival;
  final DateTime Function() nowWall;
  final NearSegmentsFn nearSegments;
  final EstimateFn estimate;
  final GarageFn garagesNear;
  final List<CurbSegment> Function() visibleSegments;

  /// Optional: loads shared state once per ranking pass / layer refresh (see [DiscoveryService.estimatorFor]).
  /// When null, [estimate] is used for each curb directly.
  final EstimatorFactory? estimatorFor;

  /// How long the person plans to stay at the destination; null = not chosen (the usual mission horizon applies). Chosen stays
  /// are judged as unattended parking for the whole stay, and meter costs are shown. Never stored: it lives for this search only.
  Duration? stay;

  void setStay(Duration? d) {
    if (stay == d) return;
    stay = d;
    // The old stay's costs and waits must not stay on screen under the new chip.
    waits = const {};
    results = const [];
    final p = destination;
    if (p != null) {
      // A new search is still waiting on the geocoder: it owns the generation. Only the stay changes; it is applied when it lands.
      if (_geoGen != null && _geoGen == _searchGen) {
        notifyListeners();
        return;
      }
      final gen = ++_searchGen;
      searching = true;
      notifyListeners();
      unawaited(_rankFor(p, gen));
    } else {
      notifyListeners();
    }
  }

  /// Curbs evaluated at the same time in one pass (bounds sqlite pressure on a phone).
  static const maxConcurrentEstimates = 4;

  static const searchRadiusM = 400.0;
  static const searchCandidateLimit = 30;
  static const maxResults = 8;

  // ---- map layer -----------------------------------------------------------------------------
  bool layerOn = false;
  Map<String, SpotLikelihood> scores = const {};
  int _layerGen = 0;

  void setLayer(bool on) {
    layerOn = on;
    if (on) {
      unawaited(refreshLayer());
    } else {
      _layerGen++;
      scores = const {};
      notifyListeners();
    }
  }

  /// Re-score the blocks currently on the map for the chosen arrival time. Stale runs are dropped.
  Future<void> refreshLayer() async {
    if (!layerOn) return;
    final gen = ++_layerGen;
    final at = arrival.resolve(nowWall());
    final segs = visibleSegments();
    var failures = 0;
    Object? firstError;
    StackTrace? firstStack;
    try {
      final est = estimatorFor == null ? estimate : await estimatorFor!(at);
      if (gen != _layerGen) return;
      final res = await boundedMap<CurbSegment, ArrivalEstimate>(
        segs,
        maxConcurrentEstimates,
        (s) => est(s, at),
        cancelled: () => gen != _layerGen,
        onItemError: (s, e, st) {
          failures++;
          firstError ??= e;
          firstStack ??= st;
        },
      );
      if (res == null || gen != _layerGen) return;
      final out = <String, SpotLikelihood>{};
      for (var i = 0; i < segs.length; i++) {
        final r = res[i];
        if (r != null) out[segs[i].segmentId] = r.likelihood;
      }
      scores = out;
    } catch (e, st) {
      if (gen != _layerGen) return;
      failures++;
      firstError ??= e;
      firstStack ??= st;
      scores = const {};
    }
    if (failures > 0) unawaited(CrashLog.record('discovery layer', '$failures block(s) could not be scored: $firstError', firstStack));
    notifyListeners();
  }

  // ---- destination search ---------------------------------------------------------------------
  bool searching = false;
  String message = '';
  List<GeoPlace> places = const [];
  GeoPlace? destination;
  List<DestinationCandidate> results = const [];
  List<GarageFit> destinationGarages = const [];
  DateTime? resultsArrival;
  int _searchGen = 0;

  /// Anything usable (legal or restricted) among [results].
  List<DestinationCandidate> get usableResults => [for (final r in results) if (r.usable) r].take(maxResults).toList();

  /// Generation of a geocode request that is still waiting for the network (null when none).
  int? _geoGen;

  Future<void> search(String text) async {
    final gen = ++_searchGen;
    _geoGen = gen;
    searching = true;
    message = '';
    notifyListeners();
    final r = await geo.search(text);
    if (_geoGen == gen) _geoGen = null;
    if (gen != _searchGen) return;
    if (!r.ok || r.places.isEmpty) {
      searching = false;
      places = const [];
      destination = null;
      results = const [];
      destinationGarages = const [];
      message = r.message;
      notifyListeners();
      return;
    }
    places = r.places;
    await _rankFor(r.places.first, gen);
  }

  Future<void> choosePlace(GeoPlace p) async {
    final gen = ++_searchGen;
    searching = true;
    notifyListeners();
    await _rankFor(p, gen);
  }

  Future<void> _rankFor(GeoPlace p, int gen) async {
    destination = p;
    final at = arrival.resolve(nowWall());
    final out = <DestinationCandidate>[];
    List<GarageFit> gar = const [];
    var failed = false;
    try {
      final near = await nearSegments(p.lat, p.lng, searchRadiusM, searchCandidateLimit);
      if (gen != _searchGen) return;
      // One vault read for the whole pass, then bounded-parallel evaluation. A newer search cancels between waves.
      final est = estimatorFor == null ? estimate : await estimatorFor!(at);
      if (gen != _searchGen) return;
      final res = await boundedMap<({CurbSegment segment, double distanceM}), ArrivalEstimate>(
        near,
        maxConcurrentEstimates,
        (n) => est(n.segment, at),
        cancelled: () => gen != _searchGen,
        onItemError: (n, e, st) => unawaited(CrashLog.record('discovery search', 'block ${n.segment.segmentId}: $e', st)),
      );
      if (res == null) return;
      for (var i = 0; i < near.length; i++) {
        final e = res[i];
        if (e == null) {
          failed = true;
          continue;
        }
        out.add(DestinationCandidate(
          segment: near[i].segment,
          verdict: e.verdict,
          likelihood: e.likelihood,
          walk: WalkEstimate.fromStraightLineM(near[i].distanceM, metersPerMinute: walkMetersPerMinute()),
          straightLineM: near[i].distanceM,
          cost: stay == null ? null : StayCost.of(e.verdict.meterPlan, at, stay!),
        ));
      }
      try {
        gar = await garagesNear(p.lat, p.lng);
      } catch (e, st) {
        // Garages are a bonus: a failure here must not blank (or mislabel as "could not read curb data") good curb results.
        unawaited(CrashLog.record('discovery search', 'garages: $e', st));
      }
      if (gen != _searchGen) return; // a newer search started while garages loaded: drop this stale result
    } catch (e, st) {
      failed = true;
      unawaited(CrashLog.record('discovery search', '$e', st));
    }
    if (gen != _searchGen) return;
    searching = false;
    results = DestinationRanker.rank(out);
    waits = const {};
    destinationGarages = gar;
    resultsArrival = at;
    message = failed
        ? 'Could not read curb data near that address.'
        : out.isEmpty
            ? 'No curb data within ${searchRadiusM.round()} m of that address.'
            : usableResults.isEmpty
                ? 'No legal curb found near that address at that time.'
                : '';
    notifyListeners();
    if (arrival.isNow && overridesFresh()) {
      try {
        final est = estimatorFor == null ? estimate : await estimatorFor!(at, minHorizon: const Duration(minutes: WaitThenPark.maxWaitMinutes + 70));
        final w = <String, WaitInfo>{};
        var tried = 0;
        for (final r in results) {
          if (gen != _searchGen) return;
          if (r.verdict.verdict == Verdict.allowed || tried >= 6) continue;
          final legalAt = WaitThenPark.candidate(r.verdict, at);
          if (legalAt == null) continue;
          tried++;
          // Re-check just after the restriction ends: the claim is only made if the curb really is allowed then.
          final after = await est(r.segment, legalAt.add(const Duration(minutes: 1)));
          if (gen != _searchGen) return;
          final later = await est(r.segment, legalAt.add(const Duration(minutes: 6))); // past the 5-minute grace
          final info = WaitThenPark.confirm(legalAt: legalAt, now: at, after: after.verdict, later: later.verdict);
          if (info != null) w[r.segment.segmentId] = info;
        }
        if (gen != _searchGen) return;
        waits = w;
      } catch (e, st) {
        unawaited(CrashLog.record('discovery wait', '$e', st)); // a wait claim is a bonus: failure means no claim
      }
    }
    if (gen != _searchGen) return;
    if (waits.isNotEmpty) notifyListeners();
  }

  void clearSearch() {
    _searchGen++;
    _geoGen = null;
    searching = false;
    message = '';
    places = const [];
    destination = null;
    results = const [];
    destinationGarages = const [];
    resultsArrival = null;
    notifyListeners();
  }

  void _onArrivalChanged() {
    unawaited(refreshLayer());
    // A destination search still waiting on the geocoder re-reads the arrival time itself when it ranks. Bumping the
    // generation here would silently drop the user's NEW search and re-rank the OLD destination instead.
    if (_geoGen != null && _geoGen == _searchGen) return;
    final d = destination;
    if (d != null) {
      final gen = ++_searchGen;
      searching = true;
      notifyListeners();
      unawaited(_rankFor(d, gen));
    }
  }

  @override
  void dispose() {
    arrival.removeListener(_onArrivalChanged);
    _layerGen++;
    _searchGen++;
    super.dispose();
  }
}
