import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

// "2 HR PARKING 8AM-7PM" free time-limit sign, every day.
final twoHour = rule(RuleCategory.metered, start: 8 * 60, end: 19 * 60, maxStay: 120);

CurbVerdict eval({Duration? stay, DateTime? parkedSince, DateTime? now}) {
  final n = now ?? wed(12);
  return RuleEvaluator.evaluate(EvalInput(
    segment: seg(),
    rules: [twoHour],
    profile: VehicleProfile.civilianDefault,
    mission: Mission.parkUnattended,
    now: n,
    overrides: quiet(n),
    stay: stay,
    parkedSince: parkedSince,
  ));
}

void main() {
  group('free time-limit signs are checked against the stay', () {
    test('a 1 hour stay under a 2 hour sign is not forbidden', () {
      expect(eval(stay: const Duration(hours: 1)).verdict, isNot(Verdict.forbidden));
    });
    test('a 3 hour stay under a 2 hour sign is forbidden with an over-the-limit finding', () {
      final v = eval(stay: const Duration(hours: 3));
      expect(v.verdict, Verdict.forbidden);
      expect(v.findings.any((f) => f.title.contains('over the')), isTrue);
    });
    test('a stay that runs past the end of the sign hours is judged only inside them', () {
      // parked 17:00, stay 5 h: only 2 h fall inside the 8-19 window, so it is within the 2 h limit
      expect(eval(stay: const Duration(hours: 5), now: wed(17)).verdict, isNot(Verdict.forbidden));
    });
    test('a parked car gets a move-by time at parked-since plus the limit', () {
      final v = eval(parkedSince: wed(11));
      expect(v.moveBy, wed(13));
    });
    test('a car already past the limit is forbidden', () {
      expect(eval(parkedSince: wed(8, 30), now: wed(12)).verdict, Verdict.forbidden);
    });
    test('a car parked overnight is timed from when the sign hours begin', () {
      final v = eval(parkedSince: wed(2), now: wed(8, 30));
      expect(v.moveBy, wed(10));
    });
  });
}
