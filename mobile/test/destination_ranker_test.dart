import 'package:bronx_curbwatch/core/engine/destination_ranker.dart';
import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/engine/spot_likelihood.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:bronx_curbwatch/core/session/arrival_plan.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

CurbVerdict verdict(Verdict want, {String id = 'S1'}) {
  final now = wed(12);
  final rules = switch (want) {
    Verdict.allowed => <SignRule>[],
    Verdict.forbidden => [rule(RuleCategory.noStopping)],
    Verdict.restricted => [rule(RuleCategory.noParking, start: 13 * 60, end: 16 * 60)],
  };
  final v = RuleEvaluator.evaluate(EvalInput(
    segment: seg(id: id),
    rules: rules,
    profile: VehicleProfile.civilianDefault,
    mission: Mission.parkUnattended,
    now: now,
    overrides: quiet(now),
  ));
  expect(v.verdict, want, reason: 'fixture must produce $want');
  return v;
}

DestinationCandidate cand(String id, Verdict v, int score, double straightM) => DestinationCandidate(
      segment: seg(id: id),
      verdict: verdict(v, id: id),
      likelihood: SpotLikelihood(score: score, label: SpotLikelihood.labelFor(score), reasons: const []),
      walk: WalkEstimate.fromStraightLineM(straightM),
      straightLineM: straightM,
    );

void main() {
  group('DestinationRanker', () {
    test('verdict first: legal beats restricted beats no parking even with worse likelihood and walk', () {
      final r = DestinationRanker.rank([
        cand('F', Verdict.forbidden, 99, 10),
        cand('R', Verdict.restricted, 90, 20),
        cand('A', Verdict.allowed, 10, 300),
      ]);
      expect([for (final c in r) c.segment.segmentId], ['A', 'R', 'F']);
    });

    test('within a verdict, higher likelihood first, then shorter walk', () {
      final r = DestinationRanker.rank([
        cand('far-hi', Verdict.allowed, 80, 300),
        cand('near-lo', Verdict.allowed, 40, 20),
        cand('near-hi', Verdict.allowed, 80, 100),
      ]);
      expect([for (final c in r) c.segment.segmentId], ['near-hi', 'far-hi', 'near-lo']);
    });

    test('complete ties break on segment id and the result is order independent', () {
      final a = cand('B', Verdict.allowed, 50, 100), b = cand('A', Verdict.allowed, 50, 100), c = cand('C', Verdict.allowed, 50, 100);
      final one = DestinationRanker.rank([a, b, c]).map((x) => x.segment.segmentId).toList();
      final two = DestinationRanker.rank([c, a, b]).map((x) => x.segment.segmentId).toList();
      expect(one, ['A', 'B', 'C']);
      expect(two, one);
    });

    test('does not mutate its input and handles empty', () {
      final input = [cand('B', Verdict.allowed, 10, 5), cand('A', Verdict.allowed, 90, 5)];
      DestinationRanker.rank(input);
      expect(input.first.segment.segmentId, 'B');
      expect(DestinationRanker.rank(const []), isEmpty);
    });

    test('usable is false only for forbidden', () {
      expect(cand('A', Verdict.allowed, 1, 1).usable, isTrue);
      expect(cand('R', Verdict.restricted, 1, 1).usable, isTrue);
      expect(cand('F', Verdict.forbidden, 1, 1).usable, isFalse);
    });
  });

  group('WalkEstimate', () {
    test('straight line is inflated by 1.3 and divided by 80 m/min, rounded up', () {
      final w = WalkEstimate.fromStraightLineM(100);
      expect(w.meters, 130);
      expect(w.minutes, 2);
      expect(WalkEstimate.fromStraightLineM(800).meters, 1040);
      expect(WalkEstimate.fromStraightLineM(800).minutes, 13);
      expect(WalkEstimate.fromStraightLineM(61.5).minutes, 1); // 79.95 m
    });

    test('zero, tiny and negative distances never go negative', () {
      expect(WalkEstimate.fromStraightLineM(0).minutes, 0);
      expect(WalkEstimate.fromStraightLineM(0).label, '~1 min walk');
      expect(WalkEstimate.fromStraightLineM(-50).meters, 0);
    });

    test('label and the approximation note', () {
      expect(WalkEstimate.fromStraightLineM(400).label, '~7 min walk');
      expect(WalkEstimate.note, contains('approximate'));
      expect(WalkEstimate.note, contains('80 m'));
    });
  });

  group('ArrivalPlan', () {
    final now = wed(15, 10);

    test('defaults to Now and resolves to the current time', () {
      final p = ArrivalPlan();
      expect(p.isNow, isTrue);
      expect(p.resolve(now), now);
      expect(p.label(now), 'Now');
    });

    test('presets add minutes and notify listeners once per change', () {
      final p = ArrivalPlan();
      var n = 0;
      p.addListener(() => n++);
      p.setOffset(30);
      p.setOffset(30);
      expect(n, 1);
      expect(p.resolve(now), wed(15, 40));
      expect(p.label(now), '+30 min');
      p.setOffset(60);
      expect(p.resolve(now), wed(16, 10));
      expect(p.label(now), '+1 h');
      expect(p.isNow, isFalse);
    });

    test('custom time overrides presets and presets clear it', () {
      final p = ArrivalPlan()..setOffset(30);
      p.setCustom(wed(18, 5));
      expect(p.isCustom, isTrue);
      expect(p.resolve(now), wed(18, 5));
      expect(p.label(now), '6:05 PM');
      p.setOffset(0);
      expect(p.isCustom, isFalse);
      expect(p.isNow, isTrue);
    });

    test('a custom time that has already passed resolves to now', () {
      final p = ArrivalPlan()..setCustom(wed(9));
      expect(p.resolve(now), now);
    });

    test('nextClockTime picks today if still ahead, otherwise tomorrow', () {
      expect(ArrivalPlan.nextClockTime(18, 0, now), wed(18));
      expect(ArrivalPlan.nextClockTime(8, 0, now), DateTime.utc(2026, 12, 3, 8));
      expect(ArrivalPlan.nextClockTime(15, 10, now), now);
    });

    test('labels for another day include the weekday; negative offsets clamp to zero', () {
      expect(ArrivalPlan.formatArrival(DateTime.utc(2026, 12, 3, 8, 5), now), 'Thu 8:05 AM');
      expect(ArrivalPlan.formatArrival(wed(0, 0), now), '12:00 AM');
      final p = ArrivalPlan()..setOffset(-20);
      expect(p.isNow, isTrue);
    });
  });
}
