import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:bronx_curbwatch/core/models/override_state.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

CurbVerdict run(
  List<SignRule> rules, {
  required DateTime now,
  Mission mission = Mission.parkUnattended,
  VehicleProfile profile = VehicleProfile.civilianDefault,
  CurbSegmentOverride? s,
  double? hydrantFt,
}) =>
    RuleEvaluator.evaluate(EvalInput(
      segment: s?.segment ?? seg(),
      rules: rules,
      profile: profile,
      mission: mission,
      now: now,
      overrides: quiet(now),
      hydrantDistanceFt: hydrantFt,
    ));

class CurbSegmentOverride {
  const CurbSegmentOverride(this.segment);
  final CurbSegment segment;
}

void main() {
  officialCalendarTests();
  group('precedence and missions', () {
    test('no rules is legal', () {
      expect(run(const [], now: wed(12)).verdict, Verdict.allowed);
    });

    test('No Stopping binds every mission, including quick drop-off', () {
      final r = [rule(RuleCategory.noStopping, start: 7 * 60, end: 19 * 60)];
      for (final m in Mission.values.where((m) => m != Mission.spotSniper)) {
        expect(run(r, now: wed(10), mission: m).verdict, Verdict.forbidden, reason: m.name);
      }
    });

    test('No Standing allows quick drop-off but not unattended parking', () {
      final r = [rule(RuleCategory.noStanding, start: 7 * 60, end: 19 * 60)];
      expect(run(r, now: wed(10), mission: Mission.quickDropOff).verdict, isNot(Verdict.forbidden));
      expect(run(r, now: wed(10)).verdict, Verdict.forbidden);
    });

    test('No Stopping outranks ASP when both apply', () {
      final r = [
        rule(RuleCategory.aspStreetCleaning, start: 10 * 60, end: 11 * 60 + 30),
        rule(RuleCategory.noStopping, start: 9 * 60, end: 12 * 60),
      ];
      final v = run(r, now: wed(10));
      expect(v.verdict, Verdict.forbidden);
      expect(v.category, RuleCategory.noStopping);
    });

    test('a restriction starting later today makes a legal curb "restricted"', () {
      final r = [rule(RuleCategory.noParking, start: 16 * 60, end: 18 * 60)];
      final v = run(r, now: wed(12));
      expect(v.verdict, Verdict.restricted);
      expect(v.moveBy, isNotNull);
      expect(v.moveBy!.hour, 16);
    });

    test('quick drop-off ignores a restriction hours away', () {
      final r = [rule(RuleCategory.noParking, start: 16 * 60, end: 18 * 60)];
      expect(run(r, now: wed(12), mission: Mission.quickDropOff).verdict, Verdict.allowed);
    });
  });

  group('grace period', () {
    final r = [rule(RuleCategory.noParking, start: 10 * 60, end: 12 * 60)];

    test('inside the 5 minute grace after No Parking begins is not forbidden', () {
      final v = run(r, now: wed(10, 3));
      expect(v.verdict, isNot(Verdict.forbidden));
      expect(v.graceUntil, isNotNull);
    });

    test('after grace it is forbidden', () {
      expect(run(r, now: wed(10, 6)).verdict, Verdict.forbidden);
    });

    test('grace never applies to No Stopping', () {
      final s = [rule(RuleCategory.noStopping, start: 10 * 60, end: 12 * 60)];
      expect(run(s, now: wed(10, 2)).verdict, Verdict.forbidden);
    });

    test('grace never applies to No Standing', () {
      final s = [rule(RuleCategory.noStanding, start: 10 * 60, end: 12 * 60)];
      expect(run(s, now: wed(10, 2)).verdict, Verdict.forbidden);
    });
  });

  group('geometry', () {
    test('curb shorter than vehicle + 3 ft does not fit', () {
      final v = run(const [], now: wed(12), s: CurbSegmentOverride(seg(usable: 17.9)));
      expect(v.fits, isFalse);
      expect(v.verdict, Verdict.forbidden);
    });

    test('curb exactly vehicle + 3 ft fits', () {
      final v = run(const [], now: wed(12), s: CurbSegmentOverride(seg(usable: 18.0)));
      expect(v.fits, isTrue);
    });

    test('inside 15 ft of a hydrant is forbidden', () {
      expect(run(const [], now: wed(12), hydrantFt: 10).verdict, Verdict.forbidden);
      expect(run(const [], now: wed(12), hydrantFt: 40).verdict, Verdict.allowed);
    });
  });

  group('vehicle class', () {
    final truck = VehicleProfile.civilianDefault.copyWith(
      vehicleClass: VehicleClass.commercialUnaltered,
      lengthFeet: 18,
    );

    test('trucks are banned from residential curbs 9 PM to 5 AM', () {
      expect(run(const [], now: wed(22), profile: truck).verdict, Verdict.forbidden);
      expect(run(const [], now: wed(3), profile: truck).verdict, Verdict.forbidden);
    });

    test('IBZ is exempt from the overnight truck ban', () {
      final v = run(const [], now: wed(22), profile: truck, s: CurbSegmentOverride(seg(zone: 'M')));
      expect(v.verdict, isNot(Verdict.forbidden));
    });

    test('parkway curbs forbid commercial vehicles', () {
      final v = run(const [], now: wed(12), profile: truck, s: CurbSegmentOverride(seg(parkway: true)));
      expect(v.verdict, Verdict.forbidden);
    });

    test('commercial loading only is forbidden to civilians, allowed to trucks', () {
      final r = [rule(RuleCategory.commercialLoadingOnly, start: 7 * 60, end: 19 * 60)];
      expect(run(r, now: wed(10)).verdict, Verdict.forbidden);
      expect(run(r, now: wed(10), profile: truck, mission: Mission.activeLoading).verdict, isNot(Verdict.forbidden));
    });
  });

  group('ASP', () {
    test('ASP window forbids unattended parking', () {
      final r = [rule(RuleCategory.aspStreetCleaning, days: 0x15, start: 9 * 60, end: 10 * 60 + 30)]; // Mon/Wed/Fri
      expect(run(r, now: wed(9, 30)).verdict, Verdict.forbidden);
    });

    test('ASP does not bind a quick drop-off', () {
      final r = [rule(RuleCategory.aspStreetCleaning, days: 0x15, start: 9 * 60, end: 10 * 60 + 30)];
      expect(run(r, now: wed(9, 30), mission: Mission.quickDropOff).verdict, isNot(Verdict.forbidden));
    });

    test('ASP rule on another weekday does not bind today (only warns about tomorrow)', () {
      final r = [rule(RuleCategory.aspStreetCleaning, days: 0x0A, start: 9 * 60, end: 10 * 60 + 30)]; // Tue/Thu
      final v = run(r, now: wed(9, 30));
      expect(v.verdict, Verdict.restricted); // Thursday 9:00 AM is inside the 24 h park horizon
      expect(v.moveBy!.day, 3);
      expect(run(r, now: wed(9, 30), mission: Mission.activeLoading).verdict, Verdict.allowed);
    });
  });
}

void officialCalendarTests() {
  group('Official ASP calendar (bundled)', () {
    final o = OverrideState.offlineFallback(DateTime.utc(2026, 12, 1, 10));
    test('religious holiday is ASP-only suspension', () {
      expect(o.calendar[DateTime.utc(2026, 12, 8)]?.type, HolidayType.aspOnly);
      expect(o.calendar[DateTime.utc(2026, 12, 8)]?.name, 'Immaculate Conception');
    });
    test('major legal holiday suspends meters too', () {
      expect(o.calendar[DateTime.utc(2026, 12, 25)]?.type, HolidayType.major);
    });
    test('next year table is bundled', () {
      expect(o.calendar.keys.any((d) => d.year == 2027), isTrue);
    });
  });
}
