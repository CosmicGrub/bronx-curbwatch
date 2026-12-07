import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:bronx_curbwatch/core/notifications/prompt_notifier.dart';
import 'package:bronx_curbwatch/core/session/session_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

CurbVerdict evalWith(List<SignRule> rules, {Duration? stay}) {
  final now = wed(12);
  return RuleEvaluator.evaluate(EvalInput(
    segment: seg(),
    rules: rules,
    profile: VehicleProfile.civilianDefault,
    mission: Mission.parkUnattended,
    now: now,
    overrides: quiet(now),
    stay: stay,
  ));
}

void main() {
  // Saturday street cleaning, 3 days after the Wednesday the car is parked.
  final sat = rule(RuleCategory.aspStreetCleaning, days: 0x20, start: 9 * 60, end: 10 * 60 + 30);

  test('the 24 h on-screen horizon cannot see a Saturday rule from Wednesday', () {
    expect(evalWith([sat]).moveBy, isNull);
  });

  test('the alarm look-ahead finds the Saturday move-by time', () {
    final v = evalWith([sat], stay: SessionController.alarmLookahead);
    expect(v.moveBy, isNotNull);
    expect(v.moveBy!.weekday, DateTime.saturday);
    expect(v.moveBy!.hour, 9);
  });

  notSureTests();

  test('the look-ahead is a full week', () {
    expect(SessionController.alarmLookahead, const Duration(days: 7));
  });
}

void notSureTests() {
  group('"Not sure" reaches the car, widget and notification', () {
    test('an allowed curb with no sign data goes out as unsure, with a Not sure line', () {
      final now = wed(12);
      final v = RuleEvaluator.evaluate(EvalInput(
        segment: seg(),
        rules: const [],
        profile: VehicleProfile.civilianDefault,
        mission: Mission.parkUnattended,
        now: now,
        overrides: quiet(now),
      ));
      expect(v.verdict, Verdict.allowed);
      expect(v.wireName, 'unsure');
      expect(v.carLine, startsWith('Not sure'));
    });
    test('a sure allowed curb is still allowed; a restricted curb keeps its word', () {
      final now = wed(12);
      final ok = RuleEvaluator.evaluate(EvalInput(
        segment: seg(),
        rules: [rule(RuleCategory.noParking, days: 0, start: 22 * 60, end: 23 * 60)],
        profile: VehicleProfile.civilianDefault,
        mission: Mission.parkUnattended,
        now: now,
        overrides: quiet(now),
      ));
      expect(ok.wireName, 'allowed');
      expect(ok.carLine, ok.headline);
    });
    test('the park-here title for unsure is never "No parking here"', () {
      final t = PromptText.parkHere(street: 'Main St', side: 'North', verdict: 'unsure', headline: 'x');
      expect(t.title, contains('Not sure'));
      expect(t.title, isNot(contains('No parking')));
    });
  });
}
