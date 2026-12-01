// ignore_for_file: deprecated_member_use
import 'dart:io';

import 'package:bronx_curbwatch/core/engine/destination_ranker.dart';
import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/override_state.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:bronx_curbwatch/core/notifications/alarm_scheduler.dart';
import 'package:bronx_curbwatch/core/session/arrival_plan.dart';
import 'package:bronx_curbwatch/core/settings/app_settings.dart';
import 'package:bronx_curbwatch/core/settings/display_format.dart';
import 'package:bronx_curbwatch/core/settings/quiet_hours.dart';
import 'package:bronx_curbwatch/core/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers.dart';
import '../fake_session.dart';

CurbVerdict _verdict(DateTime? moveBy) => CurbVerdict(
      verdict: moveBy == null ? Verdict.allowed : Verdict.restricted,
      headline: 'x',
      findings: const [],
      governing: null,
      moveBy: moveBy,
      graceUntil: null,
      meterPlan: null,
      fits: true,
      usableFeet: 100,
      requiredFeet: 18,
      sweeperMythLocked: false,
    );

ParkingSession _session(DateTime started, {DateTime? paidUntil}) =>
    ParkingSession(id: 's', segmentId: 'S1', lat: 40.85, lng: -73.88, startedAt: started, source: SessionSource.manual, paidUntil: paidUntil);

void main() {
  setUp(DisplayFormat.reset);
  tearDown(DisplayFormat.reset);

  group('default settings reproduce today\'s behaviour (golden values)', () {
    test('alert plan with default parameters is identical to the plan with no parameters', () {
      NycClock.ensureInitialized();
      final now = wed(12);
      final exp = wed(13);
      List<String> sig(List<PlannedAlarm> p) => [for (final a in p) '${a.kind.name}|${a.whenWall.toIso8601String()}|${a.title}|${a.body}|${a.urgent}'];
      final plain = AlarmPlanner.plan(session: _session(NycClock.toInstant(now), paidUntil: NycClock.toInstant(exp)), verdict: _verdict(wed(18)), permits: const [], wallNow: now);
      const d = AppSettings.defaults;
      final viaSettings = AlarmPlanner.plan(
          session: _session(NycClock.toInstant(now), paidUntil: NycClock.toInstant(exp)), verdict: _verdict(wed(18)), permits: const [], wallNow: now, leadMin: 60, finalMin: 15, meterLeadMin: d.meterWarnLeadMin);
      expect(sig(viaSettings), sig(plain));
      final filtered = QuietHours.off.apply(plain);
      expect(sig(filtered), sig(plain));
      expect(plain.firstWhere((a) => a.kind == AlarmKind.meterWarn15).title, 'Meter expires in 15 min');
      expect(plain.firstWhere((a) => a.kind == AlarmKind.meterWarn15).whenWall, wed(12, 45));
      expect(plain.firstWhere((a) => a.kind == AlarmKind.moveWarn60).whenWall, wed(17));
      expect(plain.firstWhere((a) => a.kind == AlarmKind.moveWarn15).whenWall, wed(17, 45));
      expect(plain.firstWhere((a) => a.kind == AlarmKind.moveWarn15).title, 'Move now: 15 minutes left');
    });

    test('walking estimate: 80 m per minute, same label and note', () {
      expect(AppSettings.defaults.walkMetersPerMinute, WalkEstimate.metersPerMinute);
      final a = WalkEstimate.fromStraightLineM(400);
      final b = WalkEstimate.fromStraightLineM(400, metersPerMinute: AppSettings.defaults.walkMetersPerMinute);
      expect((a.meters, a.minutes), (b.meters, b.minutes));
      expect((a.meters, a.minutes), (520, 7)); // 400 x 1.3 = 520 m, 520 / 80 = 6.5 -> 7
      expect(WalkEstimate.noteFor(80), WalkEstimate.note);
    });

    test('display helpers print what the app printed before', () {
      expect(DisplayFormat.clock(wed(17, 5)), '5:05 PM');
      expect(DisplayFormat.clock(wed(0, 30)), '12:30 AM');
      expect(DisplayFormat.clock(wed(12)), '12:00 PM');
      expect(DisplayFormat.length(21.4), '21 ft');
      expect(DisplayFormat.distance(240.4), '240 m');
      expect(DisplayFormat.distanceSpoken(240.4), '240 meters');
    });

    test('the default arrival is Now and formatArrival is unchanged', () {
      expect(ArrivalPlan().label(wed(12)), 'Now');
      expect(ArrivalPlan.formatArrival(wed(15, 30), wed(12)), '3:30 PM');
    });

    test('default palette is the original colour set', () {
      expect(CurbColors.palette, same(CurbPalette.dark));
      expect(CurbColors.allowed, const Color(0xFF1E9E5A));
      expect(CurbColors.restricted, const Color(0xFFE6A100));
      expect(CurbColors.forbidden, const Color(0xFFD64545));
      expect(CurbColors.ink, const Color(0xFF10151C));
      expect(CurbColors.surface, const Color(0xFF171E27));
      expect(CurbColors.surfaceHi, const Color(0xFF212A36));
      expect(CurbColors.accent, const Color(0xFF4DA3FF));
      expect(CurbColors.hexForVerdict(Verdict.allowed), '#1e9e5a');
    });

    test('no vehicle length override means the locked profile is used unchanged', () {
      final c = fakeSession();
      expect(c.effectiveProfile, same(c.profile));
    });
  });

  group('settings change inputs and presentation only', () {
    test('vehicle length override changes the profile length input, not the locked profile', () async {
      final c = fakeSession();
      await c.settings.load();
      await c.settings.update((s) => s.copyWith(vehicleLengthOverrideFt: 24));
      expect(c.effectiveProfile.lengthFeet, 24);
      expect(c.profile.lengthFeet, 15);
      expect(c.effectiveProfile.vehicleClass, c.profile.vehicleClass);
    });

    test('a longer vehicle can only fit fewer curbs (fit check follows the input)', () {
      final s = seg(usable: 30);
      EvalInput input(double len) => EvalInput(
            segment: s,
            rules: const [],
            profile: const VehicleProfileForTest().withLength(len),
            mission: Mission.parkUnattended,
            now: wed(12),
            overrides: quiet(wed(12)),
            overlays: const [],
          );
      expect(RuleEvaluator.evaluate(input(15)).fits, isTrue);
      expect(RuleEvaluator.evaluate(input(40)).fits, isFalse);
    });

    test('walking speed scales minutes but never meters', () {
      final slow = WalkEstimate.fromStraightLineM(400, metersPerMinute: WalkSpeed.slow.metersPerMinute);
      final fast = WalkEstimate.fromStraightLineM(400, metersPerMinute: WalkSpeed.fast.metersPerMinute);
      expect(slow.meters, fast.meters);
      expect(slow.minutes, 9); // 520 / 60
      expect(fast.minutes, 6); // 520 / 100
      expect(WalkEstimate.noteFor(60), contains('60 m per minute'));
    });

    test('meter reminder lead moves only the first meter alarm', () {
      final now = wed(12);
      List<PlannedAlarm> plan(int lead) => AlarmPlanner.plan(
          session: _session(NycClock.toInstant(now), paidUntil: NycClock.toInstant(wed(13))), verdict: _verdict(null), permits: const [], wallNow: now, meterLeadMin: lead);
      expect(plan(30).firstWhere((a) => a.kind == AlarmKind.meterWarn15).whenWall, wed(12, 30));
      expect(plan(30).firstWhere((a) => a.kind == AlarmKind.meterWarn15).title, 'Meter expires in 30 min');
      expect(plan(30).firstWhere((a) => a.kind == AlarmKind.meterWarn5).whenWall, wed(12, 55));
      expect(plan(30).firstWhere((a) => a.kind == AlarmKind.meterExpired).whenWall, plan(15).firstWhere((a) => a.kind == AlarmKind.meterExpired).whenWall);
    });

    test('24-hour and metric display', () {
      DisplayFormat.configure(const AppSettings(timeFormat: TimeFormat.h24, units: UnitSystem.metric));
      expect(DisplayFormat.clock(wed(17, 5)), '17:05');
      expect(DisplayFormat.clock(wed(0, 30)), '00:30');
      expect(DisplayFormat.length(15), '5 m');
      expect(DisplayFormat.length(15, decimals: 1), '4.6 m');
      expect(DisplayFormat.distance(240), '240 m');
      DisplayFormat.configure(const AppSettings(units: UnitSystem.imperial));
      expect(DisplayFormat.length(15), '15 ft');
      expect(DisplayFormat.distance(100), '328 ft');
      expect(DisplayFormat.distance(1000), '0.6 mi');
      expect(DisplayFormat.distanceSpoken(100), '328 feet');
    });

    test('24-hour clock reaches alert text', () {
      DisplayFormat.configure(const AppSettings(timeFormat: TimeFormat.h24));
      final now = wed(12);
      final plan = AlarmPlanner.plan(session: _session(NycClock.toInstant(now)), verdict: _verdict(wed(18)), permits: const [], wallNow: now);
      expect(plan.firstWhere((a) => a.kind == AlarmKind.moveWarn60).body, contains('18:00'));
    });

    test('the rule engine imports nothing from settings (it stays pure)', () {
      for (final f in ['lib/core/engine/rule_evaluator.dart', 'lib/core/engine/spot_likelihood.dart']) {
        final text = File(f).readAsStringSync();
        expect(text, isNot(contains('settings/')), reason: f);
        expect(text, isNot(contains('DisplayFormat')), reason: f);
      }
    });

    test('same verdict for the same input regardless of display settings', () {
      EvalInput input() => EvalInput(segment: seg(), rules: [rule(RuleCategory.noParking, start: 480, end: 1080)], profile: VehicleProfile.civilianDefault, mission: Mission.parkUnattended, now: wed(12), overrides: quiet(wed(12)), overlays: const []);
      final before = RuleEvaluator.evaluate(input());
      DisplayFormat.configure(const AppSettings(timeFormat: TimeFormat.h24, units: UnitSystem.metric));
      final after = RuleEvaluator.evaluate(input());
      expect((after.verdict, after.headline, after.moveBy), (before.verdict, before.headline, before.moveBy));
    });
  });
}

/// Tiny helper so the test reads clearly (VehicleProfile has no const-friendly length setter).
class VehicleProfileForTest {
  const VehicleProfileForTest();
  VehicleProfile withLength(double ft) => VehicleProfile.civilianDefault.copyWith(lengthFeet: ft);
}
