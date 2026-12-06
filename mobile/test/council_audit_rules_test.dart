import 'package:bronx_curbwatch/core/engine/destination_ranker.dart';
import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/engine/spot_likelihood.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

CurbVerdict eval(List<SignRule> rules, {MeterZone? meter, String id = 'S1'}) {
  final now = wed(12);
  return RuleEvaluator.evaluate(EvalInput(
    segment: seg(id: id),
    rules: rules,
    meter: meter,
    profile: VehicleProfile.civilianDefault,
    mission: Mission.parkUnattended,
    now: now,
    overrides: quiet(now),
  ));
}

void main() {
  const zone = MeterZone(zoneId: '200012', segmentId: 'S1', lat: 40.85, lng: -73.88, rateCentsPerHour: 150, maxMinutes: 120);

  group('council audit: meter zone with no meter sign rule', () {
    test('with other sign rules: still allowed, but the meter is named (information only)', () {
      final v = eval([rule(RuleCategory.noParking, days: 0, start: 22 * 60, end: 23 * 60)], meter: zone);
      expect(v.verdict, Verdict.allowed);
      expect(v.findings.any((f) => f.severity == FindingSeverity.info && f.title.contains('Meter on this block')), isTrue);
    });
    test('with no sign rules at all: the meter no longer hides "no sign data"', () {
      final v = eval(const [], meter: zone);
      expect(v.uncertainty, Uncertainty.noSignData);
    });
    test('a block that has a metered rule gets no such notice', () {
      final v = eval([rule(RuleCategory.metered, start: 8 * 60, end: 18 * 60, paid: true, maxStay: 120)], meter: zone);
      expect(v.findings.any((f) => f.title.contains('Meter on this block')), isFalse);
    });
  });

  group('council audit: ranking prefers sure over not-sure within a verdict', () {
    DestinationCandidate cand(String id, CurbVerdict v, int score) => DestinationCandidate(
          segment: seg(id: id),
          verdict: v,
          likelihood: SpotLikelihood(score: score, label: SpotLikelihood.labelFor(score), reasons: const []),
          walk: WalkEstimate.fromStraightLineM(50),
          straightLineM: 50,
        );
    test('a no-sign-data curb with a higher score ranks after a checked curb', () {
      final unsure = eval(const [], id: 'U');
      final sure = eval([rule(RuleCategory.noParking, days: 0, start: 22 * 60, end: 23 * 60)], id: 'K');
      expect(unsure.uncertainty, isNotNull);
      expect(sure.uncertainty, isNull);
      final r = DestinationRanker.rank([cand('U', unsure, 95), cand('K', sure, 40)]);
      expect([for (final c in r) c.segment.segmentId], ['K', 'U']);
    });
  });
}
