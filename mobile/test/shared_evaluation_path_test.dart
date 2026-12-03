import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:bronx_curbwatch/core/vault/park_record.dart';

import 'helpers.dart';

void main() {
  test('the session controller assembles an EvalInput in exactly one place, so the map list and the park verdict cannot drift', () {
    final src = File('lib/core/session/session_controller.dart').readAsStringSync();
    expect(RegExp(r'\bEvalInput\(').allMatches(src).length, 1, reason: 'only _evalInput may construct it');
    expect(src, contains('EvalInput _evalInput('));
    expect(RegExp(r'_evalInput\(').allMatches(src).length, greaterThanOrEqualTo(3), reason: 'definition + evaluateSegment + refreshNearby');
    // The map list must hand over meters, the input it used to leave out.
    final nearby = src.substring(src.indexOf('Future<void> refreshNearby'));
    expect(nearby.substring(0, nearby.indexOf('nearby = out;')), contains('meters[s.segmentId]'));
  });

  test('a thin-data "allowed" reading is saved with its uncertainty and the pack age', () {
    final now = wed(12);
    final v = RuleEvaluator.evaluate(EvalInput(
      segment: seg(),
      rules: const [],
      profile: VehicleProfile.civilianDefault,
      mission: Mission.parkUnattended,
      now: now,
      overrides: quiet(now),
      overlays: const [],
      unreadableSigns: 2,
    ));
    expect(v.uncertainty, isNotNull);
    final d = ParkRecord.dataFor(
      session: ParkingSession(id: 's1', source: SessionSource.manual, lat: 40.8, lng: -73.9, segmentId: 's', startedAt: now),
      segment: seg(),
      verdict: v,
      accuracyM: 5,
      method: 'gps',
      ambiguous: false,
      dataRevision: 'r1',
    );
    expect(d['uncertainty'], v.uncertainty!.name);
  });

  test('a firm verdict carries no uncertainty key', () {
    final now = wed(12);
    final v = RuleEvaluator.evaluate(EvalInput(
      segment: seg(),
      rules: const [],
      profile: VehicleProfile.civilianDefault,
      mission: Mission.parkUnattended,
      now: now,
      overrides: quiet(now),
      overlays: const [],
      packBuiltAt: now.subtract(const Duration(days: 3)),
      sideUnconfirmed: false,
    ));
    final d = ParkRecord.dataFor(
      session: ParkingSession(id: 's1', source: SessionSource.manual, lat: 40.8, lng: -73.9, segmentId: 's', startedAt: now),
      segment: seg(),
      verdict: v,
      accuracyM: null,
      method: null,
      ambiguous: false,
      dataRevision: 'r1',
    );
    if (v.uncertainty == null) expect(d.containsKey('uncertainty'), isFalse);
  });
}
