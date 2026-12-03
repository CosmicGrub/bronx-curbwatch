import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';

import 'helpers.dart';

CurbVerdict _at(DateTime now, List<SignRule> rules) => RuleEvaluator.evaluate(EvalInput(
      segment: seg(),
      rules: rules,
      profile: VehicleProfile.civilianDefault,
      mission: Mission.parkUnattended,
      now: now,
      overrides: quiet(now),
    ));

void main() {
  // 2027-03-14 is the spring-forward Sunday (2:00 -> 3:00). A real 24-hour stay that starts Saturday 23:30 ends Monday 00:30 on the
  // wall clock (25 wall hours), so a rule that starts Monday 00:15 falls inside the stay. A wall-clock "+24 h" ended Sunday 23:30 and missed it.
  test('spring forward: a rule 24 real hours out is not missed', () {
    final monday = rule(RuleCategory.noParking, days: 0x01, start: 15, end: 120); // Monday 00:15-02:00
    final v = _at(DateTime.utc(2027, 3, 13, 23, 30), [monday]);
    expect(v.verdict, isNot(Verdict.allowed));
  });

  test('spring forward: a rule beyond 24 real hours is still ignored', () {
    final monday = rule(RuleCategory.noParking, days: 0x01, start: 45, end: 120); // starts 00:45, after the stay ends at 00:30
    expect(_at(DateTime.utc(2027, 3, 13, 23, 30), [monday]).verdict, Verdict.allowed);
  });

  // 2027-11-07 is the fall-back Sunday (2:00 -> 1:00). 24 real hours from Saturday 23:30 end Sunday 22:30 on the wall clock (23 wall hours).
  test('fall back: a rule just beyond 24 real hours is not counted', () {
    final sun = rule(RuleCategory.noParking, days: 0x40, start: 22 * 60 + 45, end: 23 * 60 + 30); // Sunday 22:45
    expect(_at(DateTime.utc(2027, 11, 6, 23, 30), [sun]).verdict, Verdict.allowed);
  });

  test('ordinary day: unchanged (24 wall hours)', () {
    final thu = rule(RuleCategory.noParking, days: 0x08, start: 23 * 60, end: 23 * 60 + 50); // Thursday 23:00
    expect(_at(DateTime.utc(2026, 12, 2, 23, 30), [thu]).verdict, isNot(Verdict.allowed)); // Wed 23:30 + 24 h = Thu 23:30 covers 23:00
  });
}
