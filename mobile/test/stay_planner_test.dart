import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/engine/stay_planner.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/override_state.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';

import 'helpers.dart';

CurbVerdict _eval(DateTime now, List<SignRule> rules, {Duration? stay}) => RuleEvaluator.evaluate(EvalInput(
      segment: seg(),
      rules: rules,
      profile: VehicleProfile.civilianDefault,
      mission: Mission.parkUnattended,
      now: now,
      overrides: quiet(now),
      stay: stay,
    ));

CurbVerdict _unsure(CurbVerdict v) => CurbVerdict(
    verdict: v.verdict,
    headline: v.headline,
    findings: v.findings,
    governing: v.governing,
    moveBy: v.moveBy,
    graceUntil: v.graceUntil,
    meterPlan: v.meterPlan,
    fits: v.fits,
    usableFeet: v.usableFeet,
    requiredFeet: v.requiredFeet,
    sweeperMythLocked: v.sweeperMythLocked,
    uncertainty: Uncertainty.noSignData);

void main() {
  group('stay override in the evaluator', () {
    // 2026-12-02 is a Wednesday. No parking Wed 18:00-19:00.
    final wed = rule(RuleCategory.noParking, days: 0x04, start: 18 * 60, end: 19 * 60);
    final now = DateTime.utc(2026, 12, 2, 10);

    test('a short stay does not reach a later restriction', () {
      expect(_eval(now, [wed], stay: const Duration(hours: 2)).verdict, Verdict.allowed);
    });
    test('a long stay does reach it', () {
      expect(_eval(now, [wed], stay: const Duration(hours: 10)).verdict, isNot(Verdict.allowed));
    });
    test('null stay equals the mission horizon', () {
      expect(_eval(now, [wed]).verdict, _eval(now, [wed], stay: Mission.parkUnattended.horizon).verdict);
    });
  });

  group('StayPlanner.stayUntil', () {
    final now = DateTime.utc(2026, 12, 2, 10);
    test('past or equal is null', () {
      expect(StayPlanner.stayUntil(now, now), isNull);
      expect(StayPlanner.stayUntil(now, now.subtract(const Duration(hours: 1))), isNull);
    });
    test('ordinary span', () => expect(StayPlanner.stayUntil(now, DateTime.utc(2026, 12, 2, 14)), const Duration(hours: 4)));
    test('very short is raised to the minimum', () => expect(StayPlanner.stayUntil(now, now.add(const Duration(minutes: 3))), StayPlanner.minStay));
    test('very long is capped at seven days', () => expect(StayPlanner.stayUntil(now, DateTime.utc(2027, 1, 20, 10)), StayPlanner.maxStay));
    test('spring forward counts real hours (wall 23:30 Sat to 00:30 Mon is 24 real hours)', () {
      final d = StayPlanner.stayUntil(DateTime.utc(2027, 3, 13, 23, 30), DateTime.utc(2027, 3, 15, 0, 30));
      expect(d, const Duration(hours: 24)); // 25 wall hours minus the skipped hour
    });
  });

  group('StayPlanner.presets', () {
    test('all in the future and distinct', () {
      for (final h in [0, 7, 8, 12, 23]) {
        final now = DateTime.utc(2026, 12, 2, h, 30);
        final ps = StayPlanner.presets(now);
        expect(ps, isNotEmpty);
        for (final p in ps) {
          expect(p.at.isAfter(now), isTrue, reason: 'hour $h ${p.key}');
        }
        expect({for (final p in ps) p.at}.length, ps.length);
      }
    });
    test('before 8 am, "8 am" means this morning', () {
      final ps = StayPlanner.presets(DateTime.utc(2026, 12, 2, 6));
      expect(ps.first.at, DateTime.utc(2026, 12, 2, 8));
    });
  });

  group('WeekStrip', () {
    final wed = rule(RuleCategory.noParking, days: 0x04, start: 8 * 60, end: 10 * 60); // Wed 08-10
    final start = DateTime.utc(2026, 12, 2, 0); // Wednesday
    List<StripDay> build() => WeekStrip.build(startWall: start, evalAt: (t, stay) => _eval(t, [wed], stay: stay));

    test('seven days, each covering 24 hours with no gaps', () {
      final days = build();
      expect(days.length, 7);
      for (final d in days) {
        expect(d.runs.first.startHour, 0);
        expect(d.runs.last.endHour, 24);
        for (var i = 1; i < d.runs.length; i++) {
          expect(d.runs[i].startHour, d.runs[i - 1].endHour);
        }
      }
    });
    test('the Wednesday block shows as not clear, other days are clear', () {
      final days = build();
      expect(days[0].allOk, isFalse);
      expect(days[1].allOk, isTrue);
      expect(WeekStrip.describeDay(days[1]), 'clear all day');
      expect(WeekStrip.describeDay(days[0]), contains('blocked'));
    });
    test('hours before the start are left out on day one', () {
      final late = WeekStrip.build(startWall: DateTime.utc(2026, 12, 2, 15), evalAt: (t, stay) => _eval(t, [wed], stay: stay));
      expect(late.first.runs.first.startHour, 15);
    });
    test('an allowed answer with an uncertainty is "unknown", never clear', () {
      final days = WeekStrip.build(
          startWall: start,
          days: 1,
          evalAt: (t, stay) => _unsure(_eval(t, [], stay: stay)));
      expect(days.first.allOk, isFalse);
      expect(days.first.runs.single.state, StripState.unknown);
      expect(WeekStrip.describeDay(days.first), 'not sure, read the signs');
    });
    test('a rule that starts on the hour is not softened by grace in later slots', () {
      final r = rule(RuleCategory.noParking, days: 0x08, start: 9 * 60, end: 10 * 60); // Thursday 09:00-10:00
      final days = WeekStrip.build(startWall: DateTime.utc(2026, 12, 2, 0), days: 2, evalAt: (t, stay) => _eval(t, [r], stay: stay));
      final thu = days[1];
      final nine = thu.runs.firstWhere((x) => x.startHour <= 9 && x.endHour > 9);
      expect(nine.state, isNot(StripState.ok));
    });
    test('each slot is asked for the slot length', () {
      final seen = <Duration>{};
      WeekStrip.build(startWall: start, days: 1, slotMinutes: 30, evalAt: (t, stay) {
        seen.add(stay);
        return _eval(t, [wed], stay: stay);
      });
      expect(seen, {const Duration(minutes: 30)});
    });
  });

  group('property: adding a restriction never makes a verdict more permissive', () {
    // Preconditions: same segment, same time, same stay; the added rule is an extra no-parking/no-standing/no-stopping rule.
    int rank(Verdict v) => switch (v) { Verdict.allowed => 0, Verdict.restricted => 1, Verdict.forbidden => 2 };
    final cats = [RuleCategory.noParking, RuleCategory.noStanding, RuleCategory.noStopping];
    test('across days, hours, stays and categories', () {
      var checked = 0;
      for (final cat in cats) {
        for (var day = 0; day < 7; day++) {
          for (var start = 0; start < 24 * 60; start += 180) {
            final extra = rule(cat, days: 1 << day, start: start, end: (start + 120).clamp(0, 1440));
            for (var h = 0; h < 24; h += 5) {
              for (final stay in [const Duration(hours: 1), const Duration(hours: 12), const Duration(days: 3)]) {
                final t = DateTime.utc(2026, 12, 7 + h ~/ 24, h); // a Monday onward
                final base = _eval(t, [], stay: stay);
                final more = _eval(t, [extra], stay: stay);
                expect(rank(more.verdict), greaterThanOrEqualTo(rank(base.verdict)), reason: '$cat day $day start $start hour $h stay $stay');
                checked++;
              }
            }
          }
        }
      }
      expect(checked, greaterThan(500));
    });
    test('a longer stay is never more permissive than a shorter one', () {
      final rules = [
        rule(RuleCategory.noParking, days: 0x04, start: 8 * 60, end: 10 * 60),
        rule(RuleCategory.noStanding, days: 0x20, start: 0, end: 1440),
      ];
      for (var h = 0; h < 24; h += 3) {
        final t = DateTime.utc(2026, 12, 2, h);
        var last = 0;
        for (final stay in [const Duration(minutes: 30), const Duration(hours: 3), const Duration(hours: 24), const Duration(days: 4)]) {
          final r = rank(_eval(t, rules, stay: stay).verdict);
          expect(r, greaterThanOrEqualTo(last), reason: 'hour $h stay $stay');
          last = r;
        }
      }
    });
  });

  group('OverrideState.viewAt', () {
    test('drops today-only weather flags and keeps the holiday calendar', () {
      final now = DateTime.utc(2026, 12, 2, 10);
      final o = OverrideState(
        calendar: OverrideState.offlineFallback(now).calendar,
        schoolInSessionToday: true,
        snowAlert: true,
        floodWarning: true,
        stadiumLockoutStart: null,
        stadiumLockoutEnd: null,
        nextStadiumLockoutStart: null,
        tfrActive: true,
        fetchedAt: DateTime.utc(2026, 12, 2),
        fromServer: true,
      );
      final v = o.viewAt(DateTime.utc(2026, 12, 25, 10));
      expect(v.snowAlert, isFalse);
      expect(v.floodWarning, isFalse);
      expect(v.tfrActive, isFalse);
      expect(v.aspSuspendedOn(DateTime.utc(2026, 12, 25)), isTrue);
      expect(v.calendar, o.calendar);
    });
    test('with now given, alerts carry for the next 24 hours and no further', () {
      final now = DateTime.utc(2026, 12, 2, 10);
      final o = OverrideState(
        calendar: OverrideState.offlineFallback(now).calendar,
        schoolInSessionToday: true,
        snowAlert: true,
        floodWarning: true,
        stadiumLockoutStart: null,
        stadiumLockoutEnd: null,
        nextStadiumLockoutStart: null,
        tfrActive: false,
        fetchedAt: now,
        fromServer: true,
      );
      expect(o.viewAt(DateTime.utc(2026, 12, 3, 8), now: now).snowAlert, isTrue);
      expect(o.viewAt(DateTime.utc(2026, 12, 3, 8), now: now).floodWarning, isTrue);
      expect(o.viewAt(DateTime.utc(2026, 12, 3, 10), now: now).snowAlert, isFalse);
    });
  });
}
