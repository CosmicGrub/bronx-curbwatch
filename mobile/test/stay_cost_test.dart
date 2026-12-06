import 'package:bronx_curbwatch/core/engine/destination_ranker.dart';
import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/engine/spot_likelihood.dart';
import 'package:bronx_curbwatch/core/engine/stay_cost.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

MeterPlan plan({int maxStay = 120, int? rate = 450, int startH = 8, int endH = 18, bool limitKnown = true, bool isPaid = true}) => MeterPlan(
      windowStart: DateTime.utc(2026, 12, 9, startH),
      windowEnd: DateTime.utc(2026, 12, 9, endH),
      maxStayMin: maxStay,
      rateCentsPerHour: rate,
      canPayAhead: false,
      limitKnown: limitKnown,
      isPaid: isPaid,
    );

void main() {
  final at = DateTime.utc(2026, 12, 9, 10); // a Wednesday, 10:00 wall clock

  group('StayCost.of', () {
    test('no meter plan is no cost', () {
      expect(StayCost.of(null, at, const Duration(hours: 2)).kind, StayCostKind.none);
      expect(StayCost.of(null, at, const Duration(hours: 2)).label, isNull);
    });
    test('prices only the minutes inside the meter window, rounding up to the cent', () {
      final c = StayCost.of(plan(rate: 450), at, const Duration(hours: 1, minutes: 20));
      expect(c.kind, StayCostKind.priced);
      expect(c.cents, 600); // 80 min at 450 c/h
    });
    test('a stay that runs past closing is billed only until closing', () {
      final c = StayCost.of(plan(rate: 450, endH: 11), at, const Duration(hours: 3));
      expect(c.cents, 450);
    });
    test('a stay wholly outside the window costs nothing', () {
      expect(StayCost.of(plan(startH: 12), at, const Duration(hours: 1)).kind, StayCostKind.none);
      expect(StayCost.of(plan(endH: 10), at, const Duration(hours: 1)).kind, StayCostKind.none);
    });
    test('pay-ahead: only the part after the meter starts is billed', () {
      final c = StayCost.of(plan(startH: 11, rate: 600), at, const Duration(hours: 2));
      expect(c.cents, 600); // 11:00 to 12:00
    });
    test('longer than the meter limit means you would have to move the car', () {
      final c = StayCost.of(plan(maxStay: 60), at, const Duration(hours: 2));
      expect(c.kind, StayCostKind.exceedsMax);
      expect(c.fitsStay, isFalse);
      expect(c.label, contains('60 min'));
    });
    test('the stay exactly at the limit still fits', () {
      expect(StayCost.of(plan(maxStay: 120), at, const Duration(hours: 2)).fitsStay, isTrue);
    });
    test('no rate in the data says so instead of guessing a price', () {
      final c = StayCost.of(plan(rate: null), at, const Duration(hours: 1));
      expect(c.kind, StayCostKind.rateUnknown);
      expect(c.cents, isNull);
      expect(c.label, contains('not in the app'));
    });
    test('the price line always says where the rate came from', () {
      expect(StayCost.of(plan(), at, const Duration(hours: 1)).label, contains('rate from the app'));
    });
  });

  group('ranking with a stay', () {
    CurbVerdict ok(String id) => RuleEvaluator.evaluate(EvalInput(
          segment: seg(id: id), rules: const [], profile: VehicleProfile.civilianDefault, mission: Mission.parkUnattended, now: wed(12), overrides: quiet(wed(12))));
    DestinationCandidate c(String id, int score, StayCost? cost) => DestinationCandidate(
          segment: seg(id: id),
          verdict: ok(id),
          likelihood: SpotLikelihood(score: score, label: SpotLikelihood.labelFor(score), reasons: const []),
          walk: WalkEstimate.fromStraightLineM(50),
          straightLineM: 50,
          cost: cost,
        );
    test('a curb whose meter limit is too short for the stay ranks after one that fits, whatever its likelihood', () {
      final r = DestinationRanker.rank([
        c('short', 90, const StayCost(StayCostKind.exceedsMax, maxStayMin: 60)),
        c('fits', 40, const StayCost(StayCostKind.priced, cents: 300)),
      ]);
      expect([for (final x in r) x.segment.segmentId], ['fits', 'short']);
    });
    test('without a stay the order is unchanged', () {
      final r = DestinationRanker.rank([c('lo', 40, null), c('hi', 90, null)]);
      expect([for (final x in r) x.segment.segmentId], ['hi', 'lo']);
    });
  });

  group('council fixes', () {
    test('an invented placeholder limit is never shown as a limit', () {
      final c = StayCost.of(plan(maxStay: 120, limitKnown: false), at, const Duration(hours: 4));
      expect(c.kind, StayCostKind.priced);
      expect(c.label, isNot(contains('limit')));
    });
    test('a free time-limit sign has no meter cost but still enforces a known limit', () {
      expect(StayCost.of(plan(isPaid: false), at, const Duration(hours: 1)).kind, StayCostKind.none);
      expect(StayCost.of(plan(isPaid: false, maxStay: 60), at, const Duration(hours: 2)).kind, StayCostKind.exceedsMax);
    });
    test('an inverted meter window is unclear, never free', () {
      final c = StayCost.of(plan(startH: 18, endH: 8), at, const Duration(hours: 1));
      expect(c.kind, StayCostKind.unclear);
      expect(c.label, contains('unclear'));
    });
    test('a stay running into the next day says only the first meter period is counted', () {
      final c = StayCost.of(plan(maxStay: 600), DateTime.utc(2026, 12, 9, 17), const Duration(hours: 8));
      expect(c.label, contains('first meter period only'));
    });
    test('partial minutes round up', () {
      final c = StayCost.of(plan(rate: 600), at, const Duration(minutes: 1, seconds: 1));
      expect(c.cents, 20); // 2 billable minutes at \$6/h
    });
    test('the limit message is attributed to the app\'s data', () {
      expect(StayCost.of(plan(maxStay: 60), at, const Duration(hours: 2)).label, contains('per the app\'s data'));
    });
  });
}
