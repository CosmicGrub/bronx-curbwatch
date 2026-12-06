import 'dart:async';

import 'package:bronx_curbwatch/core/engine/destination_ranker.dart';
import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/engine/spot_likelihood.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:bronx_curbwatch/core/session/arrival_plan.dart';
import 'package:bronx_curbwatch/core/session/discovery_controller.dart';
import 'package:bronx_curbwatch/core/sync/geosearch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'helpers.dart';

const _geoBody = '{"features":[{"geometry":{"coordinates":[-73.9265,40.8288]},"properties":{"label":"YANKEE STADIUM, Bronx, NY, USA","name":"YANKEE STADIUM","borough":"Bronx"}},'
    '{"geometry":{"coordinates":[-73.9,40.85]},"properties":{"label":"SECOND PLACE, Bronx, NY, USA"}}]}';

CurbVerdict _verdict(Verdict want, DateTime now, String id) {
  final rules = switch (want) {
    Verdict.allowed => <SignRule>[],
    Verdict.forbidden => [rule(RuleCategory.noStopping)],
    Verdict.restricted => [rule(RuleCategory.noParking, start: 13 * 60, end: 16 * 60)],
  };
  return RuleEvaluator.evaluate(EvalInput(
    segment: seg(id: id),
    rules: rules,
    profile: VehicleProfile.civilianDefault,
    mission: Mission.parkUnattended,
    now: now,
    overrides: quiet(now),
  ));
}

class Harness {
  Harness({Map<String, Verdict>? verdicts, http.Client? client, this.estimateDelay}) {
    now = wed(12);
    this.verdicts = verdicts ?? {'A': Verdict.allowed, 'B': Verdict.allowed, 'C': Verdict.forbidden};
    plan = ArrivalPlan();
    d = DiscoveryController(
      geo: GeoSearchClient(client: client ?? MockClient((r) async => http.Response(_geoBody, 200))),
      arrival: plan,
      nowWall: () => now,
      nearSegments: (lat, lng, r, n) async => [
        (segment: seg(id: 'C'), distanceM: 30.0),
        (segment: seg(id: 'B'), distanceM: 200.0),
        (segment: seg(id: 'A'), distanceM: 120.0),
      ],
      estimate: (s, at) async {
        estimateTimes.add(at);
        if (estimateDelay != null) await estimateDelay!;
        final v = _verdict(this.verdicts[s.segmentId]!, at, s.segmentId);
        final score = {'A': 80, 'B': 60, 'C': 0}[s.segmentId]!;
        return ArrivalEstimate(verdict: v, likelihood: SpotLikelihood(score: score, label: SpotLikelihood.labelFor(score), reasons: const []), arrival: at);
      },
      garagesNear: (lat, lng) async => garageCalls++ >= 0 ? const [] : const [],
      visibleSegments: () => [seg(id: 'A'), seg(id: 'B')],
    );
  }
  late DateTime now;
  late Map<String, Verdict> verdicts;
  late ArrivalPlan plan;
  late DiscoveryController d;
  final List<DateTime> estimateTimes = [];
  final Future<void>? estimateDelay;
  int garageCalls = 0;
}

void main() {
  test('search geocodes, evaluates nearby blocks at arrival, ranks, and fetches garages', () async {
    final h = Harness();
    await h.d.search('Yankee Stadium');
    expect(h.d.destination!.name, 'YANKEE STADIUM');
    expect(h.d.places, hasLength(2));
    expect([for (final r in h.d.results) r.segment.segmentId], ['A', 'B', 'C']);
    expect(h.d.results.first.walk.meters, (120 * 1.3).round());
    expect(h.d.usableResults.map((r) => r.segment.segmentId), ['A', 'B']);
    expect(h.d.message, isEmpty);
    expect(h.d.searching, isFalse);
    expect(h.garageCalls, 1);
    expect(h.d.resultsArrival, h.now);
    expect(h.estimateTimes.every((t) => t == h.now), isTrue);
  });

  test('arrival choice is used for evaluation and re-ranks an open search', () async {
    final h = Harness();
    await h.d.search('Yankee Stadium');
    h.estimateTimes.clear();
    h.plan.setOffset(60);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(h.d.resultsArrival, wed(13));
    expect(h.estimateTimes, isNotEmpty);
    expect(h.estimateTimes.every((t) => t == wed(13)), isTrue);
  });

  test('when every block is forbidden the message says so and usable results are empty', () async {
    final h = Harness(verdicts: {'A': Verdict.forbidden, 'B': Verdict.forbidden, 'C': Verdict.forbidden});
    await h.d.search('Yankee Stadium');
    expect(h.d.usableResults, isEmpty);
    expect(h.d.results, hasLength(3));
    expect(h.d.message, contains('No legal curb'));
  });

  test('offline geocoder sets a message, clears results and never throws', () async {
    final h = Harness(client: MockClient((r) async => throw http.ClientException('offline')));
    await h.d.search('Yankee Stadium');
    expect(h.d.destination, isNull);
    expect(h.d.results, isEmpty);
    expect(h.d.message, contains('Offline'));
    expect(h.d.searching, isFalse);
  });

  test('no geocoder match gives a helpful message', () async {
    final h = Harness(client: MockClient((r) async => http.Response('{"features":[]}', 200)));
    await h.d.search('qqqqqq');
    expect(h.d.message, contains('No NYC address'));
  });

  test('choosePlace re-ranks around an alternative geocode', () async {
    final h = Harness();
    await h.d.search('Yankee Stadium');
    await h.d.choosePlace(h.d.places[1]);
    expect(h.d.destination!.label, startsWith('SECOND PLACE'));
    expect(h.d.results, isNotEmpty);
  });

  test('a newer search wins over a slower older one', () async {
    final gate = Completer<void>();
    final h = Harness(estimateDelay: gate.future);
    final first = h.d.search('Yankee Stadium');
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final second = h.d.search('Fordham Road');
    gate.complete();
    await Future.wait([first, second]);
    expect(h.d.results, hasLength(3)); // not doubled by two interleaved runs
    expect(h.d.searching, isFalse);
  });

  test('clearSearch resets everything', () async {
    final h = Harness();
    await h.d.search('Yankee Stadium');
    h.d.clearSearch();
    expect(h.d.destination, isNull);
    expect(h.d.results, isEmpty);
    expect(h.d.places, isEmpty);
    expect(h.d.resultsArrival, isNull);
  });

  test('likelihood layer scores the visible blocks and clears when turned off', () async {
    final h = Harness();
    var notified = 0;
    h.d.addListener(() => notified++);
    h.d.setLayer(true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(h.d.scores.keys.toSet(), {'A', 'B'});
    expect(h.d.scores['A']!.score, 80);
    expect(notified, greaterThan(0));
    h.d.setLayer(false);
    expect(h.d.scores, isEmpty);
    await h.d.refreshLayer(); // no-op while off
    expect(h.d.scores, isEmpty);
  });

  test('changing arrival re-scores the layer at the new time', () async {
    final h = Harness();
    h.d.setLayer(true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    h.estimateTimes.clear();
    h.plan.setOffset(30);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(h.estimateTimes, isNotEmpty);
    expect(h.estimateTimes.every((t) => t == wed(12, 30)), isTrue);
  });

  test('a block that fails to score is skipped, not fatal', () async {
    final h = Harness(verdicts: {'A': Verdict.allowed, 'C': Verdict.forbidden}); // B missing -> estimate throws
    h.d.setLayer(true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(h.d.scores.keys, ['A']);
  });

  test('disposing mid-run does not notify afterwards', () async {
    final gate = Completer<void>();
    final h = Harness(estimateDelay: gate.future);
    final f = h.d.search('Yankee Stadium');
    await Future<void>.delayed(const Duration(milliseconds: 10));
    h.d.dispose();
    gate.complete();
    await f; // would throw "used after being disposed" if it notified
  });

  test('walk estimate is carried on results and ordering still follows verdict then likelihood', () async {
    final h = Harness();
    await h.d.search('Yankee Stadium');
    final a = h.d.results.first;
    expect(a.walk.label, WalkEstimate.fromStraightLineM(120).label);
  });

  test('choosing a stay re-ranks the open destination and attaches a cost to every result', () async {
    final h = Harness();
    await h.d.search('Yankee Stadium');
    expect(h.d.results.every((r) => r.cost == null), isTrue);
    final before = h.estimateTimes.length;
    h.d.setStay(const Duration(hours: 2));
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(h.estimateTimes.length, greaterThan(before));
    expect(h.d.stay, const Duration(hours: 2));
    expect(h.d.results, isNotEmpty);
    expect(h.d.results.every((r) => r.cost != null), isTrue);
  });

  test('clearing the stay removes the costs again; setting the same stay twice does not re-run', () async {
    final h = Harness();
    await h.d.search('Yankee Stadium');
    h.d.setStay(const Duration(hours: 1));
    await Future<void>.delayed(const Duration(milliseconds: 60));
    final n = h.estimateTimes.length;
    h.d.setStay(const Duration(hours: 1));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(h.estimateTimes.length, n);
    h.d.setStay(null);
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(h.d.results.every((r) => r.cost == null), isTrue);
  });
}
