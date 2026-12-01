// Team X-A regression tests: engine edge cases and discovery races found in the hostile audit.
import 'dart:async';

import 'package:bronx_curbwatch/core/engine/destination_ranker.dart';
import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/engine/spot_likelihood.dart';
import 'package:bronx_curbwatch/core/session/discovery_controller.dart';
import 'package:bronx_curbwatch/core/sync/geosearch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'discovery_controller_test.dart' show Harness;
import 'helpers.dart';

SpotLikelihoodInput _in({double usable = 100, double required = 21}) =>
    SpotLikelihoodInput(verdict: Verdict.allowed, usableFeet: usable, requiredFeet: required, arrival: wed(12));

void main() {
  geosearchTests();
  group('X-A: non-finite curb lengths never throw', () {
    test('NaN / infinite usable or required feet give a calm hard-to-park estimate', () {
      for (final (u, r) in [(double.nan, 21.0), (100.0, double.nan), (double.infinity, 21.0), (100.0, double.infinity), (double.nan, double.nan)]) {
        final e = SpotLikelihood.estimate(_in(usable: u, required: r));
        expect(e.score, inInclusiveRange(0, 100), reason: '$u/$r');
        expect(e.reasons, isNotEmpty);
      }
    });

    test('slotsFor tolerates NaN, infinity, zero and negative', () {
      expect(SpotLikelihood.slotsFor(double.nan, 20), 0);
      expect(SpotLikelihood.slotsFor(100, double.nan), 0);
      expect(SpotLikelihood.slotsFor(double.infinity, 20), 0);
      expect(SpotLikelihood.slotsFor(-5, 20), 0);
      expect(SpotLikelihood.slotsFor(100, 0), 0);
      expect(SpotLikelihood.slotsFor(100, 20), 5);
    });

    test('score stays in 0..100 at both extremes and a forbidden curb is exactly 0', () {
      final best = SpotLikelihood.estimate(SpotLikelihoodInput(
          verdict: Verdict.allowed, usableFeet: 400, requiredFeet: 20, arrival: wed(12), ticketLevel: 'low', hasMeter: true));
      expect(best.score, 100);
      final worst = SpotLikelihood.estimate(SpotLikelihoodInput(
          verdict: Verdict.restricted, usableFeet: 22, requiredFeet: 21, arrival: wed(20), ticketLevel: 'high', roadwayClosures: 1,
          sidewalkClosures: 1, activePermits: 1, ruleCount: 0, minutesUntilMoveBy: 5, peakTicketHours: const [20]));
      expect(worst.score, 0);
      expect(SpotLikelihood.estimate(SpotLikelihoodInput(verdict: Verdict.forbidden, usableFeet: 400, requiredFeet: 20, arrival: wed(12))).score, 0);
    });
  });

  group('X-A: WalkEstimate is total', () {
    test('NaN / infinite distance and zero or NaN speed fall back instead of throwing', () {
      expect(WalkEstimate.fromStraightLineM(double.nan).minutes, 0);
      expect(WalkEstimate.fromStraightLineM(double.infinity).meters, 0);
      expect(WalkEstimate.fromStraightLineM(100, metersPerMinute: 0).minutes, WalkEstimate.fromStraightLineM(100).minutes);
      expect(WalkEstimate.fromStraightLineM(100, metersPerMinute: double.nan).minutes, WalkEstimate.fromStraightLineM(100).minutes);
      expect(WalkEstimate.fromStraightLineM(100, metersPerMinute: -3).minutes, WalkEstimate.fromStraightLineM(100).minutes);
    });
  });

  group('X-A: discovery races', () {
    test('changing the arrival time while the geocoder is still answering does not drop the new search', () async {
      final geoGate = Completer<http.Response>();
      var geoCalls = 0;
      final h = Harness(client: MockClient((r) {
        geoCalls++;
        if (geoCalls == 1) {
          return Future.value(http.Response(
              '{"features":[{"geometry":{"coordinates":[-73.92,40.82]},"properties":{"label":"FIRST, Bronx, NY, USA"}}]}', 200));
        }
        return geoGate.future;
      }));
      await h.d.search('First Place'); // establishes an old destination
      expect(h.d.destination!.label, startsWith('FIRST'));
      final second = h.d.search('Second Place'); // waiting on the network
      await Future<void>.delayed(const Duration(milliseconds: 5));
      h.plan.setOffset(60); // user changes arrival while the geocoder is still busy
      await Future<void>.delayed(const Duration(milliseconds: 20));
      geoGate.complete(http.Response(
          '{"features":[{"geometry":{"coordinates":[-73.9,40.85]},"properties":{"label":"SECOND, Bronx, NY, USA"}}]}', 200));
      await second;
      expect(h.d.destination!.label, startsWith('SECOND'), reason: 'the newest search must win');
      expect(h.d.resultsArrival, wed(13), reason: 'and it must use the new arrival time');
      expect(h.d.searching, isFalse);
    });

    test('a failing garage lookup keeps the curb results and does not claim the curb data was unreadable', () async {
      final h = Harness();
      final d = DiscoveryController(
        geo: GeoSearchClient(client: MockClient((r) async => http.Response(
            '{"features":[{"geometry":{"coordinates":[-73.9,40.85]},"properties":{"label":"X, Bronx, NY, USA"}}]}', 200))),
        arrival: h.plan,
        nowWall: () => h.now,
        nearSegments: (lat, lng, r, n) async => [(segment: seg(id: 'A'), distanceM: 50.0)],
        estimate: h.d.estimate,
        garagesNear: (lat, lng) async => throw StateError('garage db closed'),
        visibleSegments: () => const [],
      );
      await d.search('some address');
      expect(d.results, hasLength(1));
      expect(d.message, isEmpty);
      expect(d.destinationGarages, isEmpty);
      d.dispose();
    });
  });
}

void geosearchTests() {
  test('X-A: an over-long destination is clipped before it becomes a URL', () {
    final u = GeoSearchClient.uriFor('x' * 5000);
    expect(u.queryParameters['text']!.length, GeoSearchClient.maxChars);
    expect(u.toString().length, lessThan(400));
  });
}
