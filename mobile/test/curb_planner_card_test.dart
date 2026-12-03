// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/engine/stay_planner.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:bronx_curbwatch/features/map/curb_planner_card.dart';

import 'helpers.dart';

final _now = DateTime.utc(2026, 12, 2, 10); // Wednesday
final _wed = rule(RuleCategory.noParking, days: 0x04, start: 18 * 60, end: 19 * 60);

CurbVerdict _eval(DateTime t, Duration stay) => RuleEvaluator.evaluate(EvalInput(
    segment: seg(), rules: [_wed], profile: VehicleProfile.civilianDefault, mission: Mission.parkUnattended, now: t, overrides: quiet(t), stay: stay));

Widget _host({Future<CurbVerdict> Function(Duration)? stayVerdict, Future<List<StripDay>> Function()? loadStrip}) => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: CurbPlannerCard(
            nowWall: () => _now,
            stayVerdict: stayVerdict ?? (s) async => _eval(_now, s),
            loadStrip: loadStrip ?? () async => WeekStrip.build(startWall: _now, evalAt: _eval),
          ),
        ),
      ),
    );

void main() {
  testWidgets('choosing "Tomorrow 6 pm" shows a verdict line', (t) async {
    await t.pumpWidget(_host());
    await t.tap(find.byKey(const ValueKey('until-tomorrow6pm')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('until-result')), findsOneWidget);
  });

  testWidgets('a stay that reaches the no-parking window gives a heads-up with the rule', (t) async {
    // Wed 10:00 until Thu 18:00 (tomorrow 6 pm preset) covers Wed 18:00-19:00.
    await t.pumpWidget(_host());
    await t.tap(find.byKey(const ValueKey('until-tomorrow6pm')));
    await t.pumpAndSettle();
    expect(find.textContaining('Heads up if you stay until'), findsOneWidget);
    expect(find.textContaining('No Parking'), findsOneWidget);
  });

  testWidgets('a failing evaluator shows a message instead of crashing', (t) async {
    await t.pumpWidget(_host(stayVerdict: (_) async => throw StateError('x')));
    await t.tap(find.byKey(const ValueKey('until-tomorrow6pm')));
    await t.pumpAndSettle();
    expect(find.text('Could not check that time. Try again.'), findsOneWidget);
  });

  testWidgets('week strip loads only when opened and lists seven days', (t) async {
    var loads = 0;
    await t.pumpWidget(_host(loadStrip: () async {
      loads++;
      return WeekStrip.build(startWall: _now, evalAt: _eval);
    }));
    expect(loads, 0);
    await t.tap(find.byKey(const ValueKey('week-strip-tile')));
    await t.pumpAndSettle();
    expect(loads, 1);
    expect(find.textContaining('Wed 2'), findsWidgets);
    expect(find.textContaining('caution'), findsWidgets); // words, not only colour
  });

  testWidgets('a strip failure shows a message', (t) async {
    await t.pumpWidget(_host(loadStrip: () async => throw StateError('x')));
    await t.tap(find.byKey(const ValueKey('week-strip-tile')));
    await t.pumpAndSettle();
    expect(find.text('Could not build the week view.'), findsOneWidget);
  });
}
