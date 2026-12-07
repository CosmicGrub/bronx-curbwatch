// ignore_for_file: deprecated_member_use
import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/l10n/curb_l10n.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:bronx_curbwatch/core/theme/app_theme.dart';
import 'package:bronx_curbwatch/features/map/verdict_hero.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

CurbVerdict eval(List<SignRule> rules, {DateTime? now, MeterZone? meter}) {
  final n = now ?? wed(12);
  return RuleEvaluator.evaluate(EvalInput(
    segment: seg(),
    rules: rules,
    profile: VehicleProfile.civilianDefault,
    mission: Mission.parkUnattended,
    now: n,
    overrides: quiet(n),
    overlays: const [],
    permits: const [],
    meter: meter,
  ));
}

/// A sign that exists but never applies, so the block has sign data and the verdict is a trustworthy "allowed".
final _neverActive = [rule(RuleCategory.noParking, start: 8 * 60, end: 10 * 60, days: 0)];

void main() {
  group('Not sure', () {
    test('no sign data at all: "Not sure" in the caution family, engine verdict still allowed', () {
      final v = eval(const []);
      expect(v.verdict, Verdict.allowed);
      expect(v.uncertainty, Uncertainty.noSignData);
      final s = VerdictSummary.from(v, nowWall: wed(12));
      expect(s.answer, 'Not sure');
      expect(s.verdict, Verdict.restricted);
      expect(s.reason, contains('Read the posted signs'));
    });

    test('a block with sign data and a fresh pack stays a plain "Yes"', () {
      final v = eval(_neverActive);
      expect(v.uncertainty, isNull);
      expect(VerdictSummary.from(v, nowWall: wed(12)).answer, 'Yes');
    });

    test('an old pack under an allowed answer says how old', () {
      final n = wed(12);
      final v = RuleEvaluator.evaluate(EvalInput(
        segment: seg(), rules: _neverActive, profile: VehicleProfile.civilianDefault, mission: Mission.parkUnattended,
        now: n, overrides: quiet(n), overlays: const [], permits: const [], packBuiltAt: n.subtract(const Duration(days: 60)),
      ));
      expect(v.uncertainty, Uncertainty.oldPack);
      expect(v.packAgeDays, 60);
      expect(VerdictSummary.from(v, nowWall: n).reason, contains('60 days old'));
    });

    test('signs the data could not read: "Not sure", and it outranks the other reasons', () {
      final n = wed(12);
      final v = RuleEvaluator.evaluate(EvalInput(
        segment: seg(), rules: _neverActive, profile: VehicleProfile.civilianDefault, mission: Mission.parkUnattended,
        now: n, overrides: quiet(n), overlays: const [], permits: const [], unreadableSigns: 2,
        packBuiltAt: n.subtract(const Duration(days: 60)),
      ));
      expect(v.verdict, Verdict.allowed);
      expect(v.uncertainty, Uncertainty.unreadableSigns);
      final s = VerdictSummary.from(v, nowWall: n);
      expect(s.answer, 'Not sure');
      expect(s.reason, contains('could not be read'));
    });

    test('an unconfirmed curb side: "Not sure", outranking every other reason, never softening a restriction', () {
      final n = wed(12);
      EvalInput inp(List rules, {bool side = true}) => EvalInput(
            segment: seg(), rules: List.of(rules.cast()), profile: VehicleProfile.civilianDefault, mission: Mission.parkUnattended,
            now: n, overrides: quiet(n), overlays: const [], permits: const [], unreadableSigns: 2, sideUnconfirmed: side,
            packBuiltAt: n.subtract(const Duration(days: 60)));
      final v = RuleEvaluator.evaluate(inp(_neverActive));
      expect(v.uncertainty, Uncertainty.sideUnconfirmed);
      final s = VerdictSummary.from(v, nowWall: n);
      expect(s.answer, 'Not sure');
      expect(s.reason, contains('which side of the street'));
      expect(RuleEvaluator.evaluate(inp(_neverActive, side: false)).uncertainty, Uncertainty.unreadableSigns);
      final r = RuleEvaluator.evaluate(inp([rule(RuleCategory.noStanding)]));
      expect(r.uncertainty, isNull);
      expect(r.verdict, isNot(Verdict.allowed));
    });

    test('unreadable signs never soften a real restriction', () {
      final n = wed(12);
      final v = RuleEvaluator.evaluate(EvalInput(
        segment: seg(), rules: [rule(RuleCategory.noStanding)], profile: VehicleProfile.civilianDefault, mission: Mission.parkUnattended,
        now: n, overrides: quiet(n), overlays: const [], permits: const [], unreadableSigns: 3,
      ));
      expect(v.uncertainty, isNull);
      expect(v.verdict, isNot(Verdict.allowed));
    });

    test('a restriction is never softened to "Not sure"', () {
      final v = eval([rule(RuleCategory.noStanding)]);
      expect(v.verdict, Verdict.forbidden);
      expect(v.uncertainty, isNull);
      expect(VerdictSummary.from(v, nowWall: wed(12)).answer, 'No');
    });
  });

  group('VerdictSummary', () {
    test('allowed: "Yes" and the evaluator headline as the reason', () {
      final v = eval(_neverActive);
      final s = VerdictSummary.from(v, nowWall: wed(12));
      expect(s.answer, 'Yes');
      expect(s.reason, v.headline);
      expect(s.verdict, Verdict.allowed);
    });

    test('forbidden: "No" and the governing finding as the reason', () {
      final v = eval([rule(RuleCategory.noStanding, text: 'NO STANDING ANYTIME')]);
      expect(v.verdict, Verdict.forbidden);
      final s = VerdictSummary.from(v, nowWall: wed(12));
      expect(s.answer, 'No');
      expect(s.reason, contains(v.governing!.title));
      expect(s.reason.contains('"'), isFalse, reason: 'raw sign quotes are left for the details list');
      expect(s.reason, endsWith('.'));
    });

    test('restricted with a move-by time: "Yes, but" with the move-by clock (4 h away, so no countdown)', () {
      final v = eval([rule(RuleCategory.noParking, start: 16 * 60, end: 18 * 60, text: 'NO PARKING 4PM-6PM')]);
      expect(v.verdict, Verdict.restricted);
      expect(v.moveBy, isNotNull);
      final s = VerdictSummary.from(v, nowWall: wed(12));
      expect(s.answer, 'Yes, but');
      expect(s.kind, Answer.limits);
      expect(s.timeLine, 'Move by 4:00 PM');
      expect(s.reason, contains('No Parking'));
    });

    test('a move-by on another day carries the weekday', () {
      final v = eval([rule(RuleCategory.noParking, start: 8 * 60, end: 10 * 60, days: 1 << 3, text: 'NO PARKING 8AM-10AM THU')]); // Thursday only
      expect(v.verdict, Verdict.restricted);
      final s = VerdictSummary.from(v, nowWall: wed(12));
      expect(s.answer, 'Yes, but');
      expect(s.timeLine, 'Move by Thu 8:00 AM');
    });

    test('restricted without a move-by time (meter only): "Yes, with limits"', () {
      final v = eval([rule(RuleCategory.metered, paid: true, maxStay: 120, text: 'METER')]);
      expect(v.verdict, Verdict.restricted);
      expect(v.moveBy, isNull);
      final s = VerdictSummary.from(v, nowWall: wed(12));
      expect(s.answer, 'Yes, but');
      expect(s.timeLine, isNull);
    });

    test('the summary never changes the verdict: every input verdict maps to its own colour and answer family', () {
      final cases = {
        Verdict.allowed: eval(_neverActive),
        Verdict.restricted: eval([rule(RuleCategory.noParking, start: 16 * 60, end: 18 * 60)]),
        Verdict.forbidden: eval([rule(RuleCategory.noStopping)]),
      };
      for (final e in cases.entries) {
        expect(VerdictSummary.from(e.value, nowWall: wed(12)).verdict, e.key);
        expect(e.value.verdict, e.key);
      }
    });

    test('reason is at most two sentences and never cut with an ellipsis', () {
      final v = eval([rule(RuleCategory.noStopping)]);
      final r = VerdictSummary.from(v, nowWall: wed(12)).reason;
      expect(r.contains('…'), isFalse);
      expect(r.endsWith('.'), isTrue);
      expect(RegExp(r'[.!?](\s|$)').allMatches(r).length, lessThanOrEqualTo(2));
    });

    test('formatTime', () {
      expect(VerdictSummary.formatTime(DateTime.utc(2026, 12, 2, 0, 5), wed(12)), '12:05 AM');
      expect(VerdictSummary.formatTime(DateTime.utc(2026, 12, 2, 13, 30), wed(12)), '1:30 PM');
      expect(VerdictSummary.formatTime(DateTime.utc(2026, 12, 3, 13, 30), wed(12)), 'Thu 1:30 PM');
    });
  });

  group('VerdictHero widget', () {
    Widget host(Widget w, {double scale = 1}) => MediaQuery(
          data: MediaQueryData(size: const Size(360, 700), textScaler: TextScaler.linear(scale)),
          child: MaterialApp(theme: buildAppTheme(), home: Scaffold(body: SingleChildScrollView(child: w))),
        );

    testWidgets('hero at 1.6x has the answer first for TalkBack and no overflow', (t) async {
      final h = t.ensureSemantics();
      await t.pumpWidget(host(VerdictHero(verdict: eval([rule(RuleCategory.noStopping)]), nowWall: wed(12)), scale: 1.6));
      expect(t.takeException(), isNull);
      expect(find.bySemanticsLabel(RegExp(r'^No\. ')), findsOneWidget);
      h.dispose();
    });

    testWidgets('shows a large answer, the verdict word and a Why line', (t) async {
      final v = eval([rule(RuleCategory.noParking, start: 16 * 60, end: 18 * 60)]);
      await t.pumpWidget(host(VerdictHero(verdict: v, nowWall: wed(12), notes: const ['Move by Wed 4:00 PM'])));
      expect(find.byKey(const ValueKey('verdict-answer')), findsOneWidget);
      expect(t.widget<Text>(find.byKey(const ValueKey('verdict-answer'))).data, 'Yes, but');
      expect(t.widget<Text>(find.byKey(const ValueKey('verdict-answer'))).style!.fontSize, greaterThanOrEqualTo(36));
      expect(find.textContaining('Why:', findRichText: true), findsOneWidget);
      expect(find.text('Can I park here?'), findsOneWidget);
      expect(find.byKey(const ValueKey('verdict-time')), findsOneWidget);
      expect(find.text('Move by Wed 4:00 PM'), findsOneWidget);
      expect(find.byIcon(Icons.hourglass_bottom), findsOneWidget);
    });

    for (final e in {Verdict.allowed: 'Yes', Verdict.forbidden: 'No'}.entries) {
      testWidgets('${e.key.name} at text scale 1.6 wraps without overflow', (t) async {
        final v = e.key == Verdict.allowed ? eval(_neverActive) : eval([rule(RuleCategory.noStanding)]);
        await t.pumpWidget(host(VerdictHero(verdict: v, nowWall: wed(12)), scale: 1.6));
        expect(t.takeException(), isNull);
        expect(t.widget<Text>(find.byKey(const ValueKey('verdict-answer'))).data, e.value);
      });
    }

    testWidgets('X-app: TalkBack hears the "English governs" note when a translation is active (and nothing extra in English)', (t) async {
      final v = eval([rule(RuleCategory.noParking, start: 16 * 60, end: 18 * 60)]);
      final handle = t.ensureSemantics();
      addTearDown(() => CurbL10n.configure(''));
      await t.pumpWidget(host(VerdictHero(verdict: v, nowWall: wed(12))));
      expect(find.bySemanticsLabel(RegExp('Machine translation')), findsNothing, reason: 'English users hear no change');
      CurbL10n.configure('es');
      await t.pumpWidget(host(VerdictHero(verdict: v, nowWall: wed(12))));
      expect(find.bySemanticsLabel(RegExp('Machine translation. If it differs from the English, the English is correct.')), findsOneWidget);
      handle.dispose();
    });

    testWidgets('long "Until Thu 8:00 AM" wraps at 1.6x on a narrow screen', (t) async {
      final v = eval([rule(RuleCategory.noParking, start: 8 * 60, end: 10 * 60, days: 1 << 3)]);
      t.view.physicalSize = const Size(320, 640);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(host(VerdictHero(verdict: v, nowWall: wed(12)), scale: 1.6));
      expect(t.takeException(), isNull);
    });
  });

  group('wave G: four answers, one time rule', () {
    test('every answer has its own icon shape and word', () {
      final icons = {for (final a in Answer.values) CurbColors.iconForAnswer(a)};
      final words = {for (final a in Answer.values) CurbColors.wordForAnswer(a)};
      expect(icons.length, Answer.values.length);
      expect(words.length, Answer.values.length);
    });

    test('time rule: countdown under 3 h, weekday clock beyond, plain "now" once passed', () {
      final now = wed(12);
      expect(VerdictSummary.moveLine(now.add(const Duration(minutes: 42)), now), 'Move in 42 min (12:42 PM)');
      expect(VerdictSummary.moveLine(now.add(const Duration(hours: 4)), now), 'Move by 4:00 PM');
      expect(VerdictSummary.moveLine(now.add(const Duration(days: 1, hours: 2)), now), 'Move by Thu 2:00 PM');
      expect(VerdictSummary.moveLine(now.subtract(const Duration(minutes: 5)), now), 'Move now. It was 11:55 AM.');
    });

    test('no reason is ever cut with an ellipsis', () {
      for (final c in RuleCategory.values) {
        final r = VerdictSummary.from(eval([rule(c)]), nowWall: wed(12)).reason;
        expect(r.contains('…'), isFalse, reason: c.name);
      }
    });

  });
}
