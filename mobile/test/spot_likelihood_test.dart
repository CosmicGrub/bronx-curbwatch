import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/engine/spot_likelihood.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/street_risk.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

SpotLikelihoodInput input({
  Verdict verdict = Verdict.allowed,
  double usable = 100,
  double required = 18,
  DateTime? arrival,
  String zone = 'R',
  bool meter = false,
  String? ticket,
  List<int> peak = const [],
  int roadway = 0,
  int sidewalk = 0,
  int permits = 0,
  int ruleCount = -1,
  int? moveIn,
}) =>
    SpotLikelihoodInput(
      verdict: verdict,
      usableFeet: usable,
      requiredFeet: required,
      arrival: arrival ?? wed(12),
      zoneType: zone,
      hasMeter: meter,
      ticketLevel: ticket,
      peakTicketHours: peak,
      roadwayClosures: roadway,
      sidewalkClosures: sidewalk,
      activePermits: permits,
      ruleCount: ruleCount,
      minutesUntilMoveBy: moveIn,
    );

void main() {
  group('hard gates', () {
    test('forbidden verdict scores 0 and Hard regardless of other signals', () {
      final l = SpotLikelihood.estimate(input(verdict: Verdict.forbidden, usable: 300, ticket: 'low', meter: true));
      expect(l.score, 0);
      expect(l.label, LikelihoodLabel.hard);
      expect(l.reasons.single, contains('Not legal'));
    });

    test('curb shorter than the vehicle needs scores 5 and says why', () {
      final l = SpotLikelihood.estimate(input(usable: 15, required: 18));
      expect(l.score, 5);
      expect(l.label, LikelihoodLabel.hard);
      expect(l.reasons.single, contains('15 ft usable'));
      expect(l.reasons.single, contains('18 ft needed'));
    });

    test('exact fit is not rejected by the length gate', () {
      final l = SpotLikelihood.estimate(input(usable: 18, required: 18));
      expect(l.score, greaterThan(5));
    });
  });

  group('scoring', () {
    test('long legal curb on a weekday afternoon is Easy (exact 91)', () {
      final l = SpotLikelihood.estimate(input());
      expect(l.score, 91);
      expect(l.label, LikelihoodLabel.easy);
      expect(l.reasons.first, contains('Long curb'));
    });

    test('tight fit in the evening on a residential block is Moderate (exact 48)', () {
      final l = SpotLikelihood.estimate(input(usable: 22, arrival: wed(22)));
      expect(l.score, 48);
      expect(l.label, LikelihoodLabel.moderate);
      expect(l.reasons, contains('Tight fit: only 4 ft to spare'));
      expect(l.reasons, contains('Residents are usually home at this hour'));
    });

    test('roadway closure costs 25 points, sidewalk work 5', () {
      expect(SpotLikelihood.estimate(input(roadway: 1)).score, 66);
      expect(SpotLikelihood.estimate(input(sidewalk: 1)).score, 86);
    });

    test('closure count does not stack beyond one penalty', () {
      expect(SpotLikelihood.estimate(input(roadway: 3)).score, SpotLikelihood.estimate(input(roadway: 1)).score);
    });

    test('active permit costs 12', () {
      expect(SpotLikelihood.estimate(input(permits: 2)).score, 79);
    });

    test('ticket pressure: high lowers, low raises, peak hour lowers further', () {
      expect(SpotLikelihood.estimate(input(ticket: 'high')).score, 81);
      expect(SpotLikelihood.estimate(input(ticket: 'low')).score, 96);
      expect(SpotLikelihood.estimate(input(ticket: 'typical')).score, 91);
      expect(SpotLikelihood.estimate(input(ticket: 'high', peak: [12])).score, 75);
      expect(SpotLikelihood.estimate(input(peak: [9])).score, 91, reason: 'peak hour elsewhere is ignored');
    });

    test('commercial zone: busy in business hours, quiet after hours', () {
      expect(SpotLikelihood.estimate(input(zone: 'C')).score, 75);
      expect(SpotLikelihood.estimate(input(zone: 'C', arrival: wed(21))).score, 93);
    });

    test('weekend daytime is not treated as a weekday', () {
      final sat = DateTime.utc(2026, 12, 5, 12);
      expect(SpotLikelihood.estimate(input(arrival: sat)).score, 85); // no weekday-daytime bonus
    });

    test('restricted verdict starts lower and move-by soon is penalised', () {
      final l = SpotLikelihood.estimate(input(verdict: Verdict.restricted, moveIn: 30));
      expect(l.score, 61);
      expect(l.label, LikelihoodLabel.moderate);
      expect(l.reasons.any((r) => r.contains('move within 30 min')), isTrue);
    });

    test('meter adds a small bonus and the score is clamped to 100', () {
      final l = SpotLikelihood.estimate(input(meter: true, ticket: 'low'));
      expect(l.score, 100);
      expect(l.label, LikelihoodLabel.easy);
    });

    test('score never leaves 0..100 across a sweep of hostile combinations', () {
      for (final v in Verdict.values) {
        for (final usable in [0.0, 10, 18, 22, 60, 500]) {
          for (final z in ['R', 'C', 'M']) {
            for (final h in [0, 3, 8, 12, 17, 20, 23]) {
              final l = SpotLikelihood.estimate(input(
                verdict: v,
                usable: usable.toDouble(),
                zone: z,
                arrival: wed(h),
                roadway: 1,
                permits: 1,
                ticket: 'high',
                peak: [h],
                moveIn: 1,
                ruleCount: 0,
              ));
              expect(l.score, inInclusiveRange(0, 100));
              expect(l.label, SpotLikelihood.labelFor(l.score));
              expect(l.reasons, isNotEmpty);
            }
          }
        }
      }
    });

    test('no posted rules on file is mentioned', () {
      final l = SpotLikelihood.estimate(input(ruleCount: 0));
      expect(l.score, 88);
      expect(l.reasons.any((r) => r.contains('No posted rules')), isTrue);
    });
  });

  group('labels and determinism', () {
    test('thresholds', () {
      expect(SpotLikelihood.labelFor(100), LikelihoodLabel.easy);
      expect(SpotLikelihood.labelFor(65), LikelihoodLabel.easy);
      expect(SpotLikelihood.labelFor(64), LikelihoodLabel.moderate);
      expect(SpotLikelihood.labelFor(40), LikelihoodLabel.moderate);
      expect(SpotLikelihood.labelFor(39), LikelihoodLabel.hard);
      expect(SpotLikelihood.labelFor(0), LikelihoodLabel.hard);
    });

    test('slotsFor', () {
      expect(SpotLikelihood.slotsFor(100, 18), 5);
      expect(SpotLikelihood.slotsFor(17.9, 18), 0);
      expect(SpotLikelihood.slotsFor(10, 0), 0);
    });

    test('same input gives identical output, reasons ordered by effect size', () {
      final i = input(roadway: 1, ticket: 'high', peak: [12], permits: 1);
      final a = SpotLikelihood.estimate(i), b = SpotLikelihood.estimate(i);
      expect(a.score, b.score);
      expect(a.reasons, b.reasons);
      expect(a.reasons.first, contains('Street work')); // -25 is the largest effect
    });

    test('the estimate disclaimer says it is not live availability', () {
      expect(SpotLikelihood.disclaimer, contains('Not live availability'));
      expect(SpotLikelihood.disclaimer, contains('Estimate'));
    });
  });

  group('fromVerdict', () {
    CurbVerdict verdictFor(List<SignRule> rules, DateTime now, {CurbSegment? s}) => RuleEvaluator.evaluate(EvalInput(
          segment: s ?? seg(),
          rules: rules,
          profile: VehicleProfile.civilianDefault,
          mission: Mission.parkUnattended,
          now: now,
          overrides: quiet(now),
        ));

    test('legal 100 ft curb with a 15 ft car matches the hand-computed score', () {
      final v = verdictFor(const [], wed(12));
      final l = SpotLikelihood.estimate(SpotLikelihoodInput.fromVerdict(verdict: v, arrival: wed(12)));
      expect(l.score, 91);
    });

    test('a no-stopping verdict flows through as forbidden', () {
      final v = verdictFor([rule(RuleCategory.noStopping, start: 7 * 60, end: 19 * 60)], wed(10));
      final l = SpotLikelihood.estimate(SpotLikelihoodInput.fromVerdict(verdict: v, arrival: wed(10)));
      expect(l.score, 0);
    });

    test('risk, closures and permits are carried into the input', () {
      final v = verdictFor(const [], wed(12));
      const risk = StreetRisk(level: 'high', total: 50, perSegment: 5, topCodes: [], peakHours: [12]);
      final i = SpotLikelihoodInput.fromVerdict(verdict: v, arrival: wed(12), risk: risk, roadwayClosures: 1, activePermits: 1);
      expect(i.ticketLevel, 'high');
      expect(i.peakTicketHours, [12]);
      expect(i.roadwayClosures, 1);
      expect(i.activePermits, 1);
      expect(SpotLikelihood.estimate(i).score, 91 - 10 - 6 - 25 - 12);
    });

    test('move-by minutes are measured from the arrival time', () {
      final v = verdictFor([rule(RuleCategory.noParking, start: 14 * 60, end: 16 * 60)], wed(12));
      expect(v.moveBy, isNotNull);
      final i = SpotLikelihoodInput.fromVerdict(verdict: v, arrival: wed(12));
      expect(i.minutesUntilMoveBy, v.moveBy!.difference(wed(12)).inMinutes);
    });
  });
}
