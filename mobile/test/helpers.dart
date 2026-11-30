import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/override_state.dart';

CurbSegment seg({
  String id = 'S1',
  double usable = 100,
  String zone = 'R',
  bool parkway = false,
  String sideLabel = 'N',
  String? opp = 'S2',
}) =>
    CurbSegment(
      segmentId: id,
      boroCode: 'B',
      street: 'Test Ave',
      fromStreet: 'A St',
      toStreet: 'B St',
      sideLabel: sideLabel,
      sideName: 'North',
      oppositeSegmentId: opp,
      lat: 40.85,
      lng: -73.88,
      bearingDeg: 180,
      lengthFt: 200,
      usableCurbLengthFt: usable,
      zoneType: zone,
      isParkway: parkway,
      aceRoutes: const [],
      floodProne: false,
      feederM: 400,
    );

SignRule rule(
  RuleCategory c, {
  int days = 0x7F,
  int start = 0,
  int end = 1440,
  int? maxStay,
  bool paid = false,
  String text = '',
}) =>
    SignRule(
      ruleId: 'r-${c.dbName}-$start',
      segmentId: 'S1',
      category: c,
      daysMask: days,
      startMin: start,
      endMin: end,
      maxStayMin: maxStay,
      isPaid: paid,
      schoolDaysOnly: false,
      permitExempt: const {},
      rawText: text,
    );

/// Wed 2 Dec 2026 at the given NYC wall-clock time (a plain weekday, no holiday).
DateTime wed(int h, [int m = 0]) => DateTime.utc(2026, 12, 2, h, m);

OverrideState quiet(DateTime wall) => OverrideState.offlineFallback(wall);
