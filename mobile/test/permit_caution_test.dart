import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';

import 'helpers.dart';

void main() {
  test('an active construction permit alone is a caution, never a hard no-stopping or a tow claim', () {
    final now = wed(12);
    final v = RuleEvaluator.evaluate(EvalInput(
      segment: seg(),
      rules: const [],
      profile: VehicleProfile.civilianDefault,
      mission: Mission.parkUnattended,
      now: now,
      overrides: quiet(now),
      overlays: const [],
      permits: [
        ConstructionPermit(permitId: 'p1', segmentId: 's', street: 'Main St', start: now.subtract(const Duration(days: 2)), end: now.add(const Duration(days: 3)), purpose: 'Sidewalk shed'),
      ],
    ));
    expect(v.verdict, isNot(Verdict.forbidden));
    final f = v.findings.where((f) => f.title.toLowerCase().contains('permit')).toList();
    expect(f, isNotEmpty);
    expect(f.every((x) => x.severity == FindingSeverity.soft), isTrue);
    expect(f.any((x) => x.detail.toLowerCase().contains('towed')), isFalse);
  });
}
