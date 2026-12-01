import 'package:bronx_curbwatch/core/models/street_risk.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('hour labels wrap midnight and noon correctly', () {
    expect(StreetRisk.hourLabel(8), '8 AM-9 AM');
    expect(StreetRisk.hourLabel(12), '12 PM-1 PM');
    expect(StreetRisk.hourLabel(23), '11 PM-12 AM');
    expect(StreetRisk.hourLabel(0), '12 AM-1 AM');
  });
  test('violation codes have labels, unknown codes fall back', () {
    expect(StreetRisk.codeLabel(21), 'Street cleaning');
    expect(StreetRisk.codeLabel(40), 'Fire hydrant');
    expect(StreetRisk.codeLabel(999), 'Violation 999');
  });
  test('level labels', () {
    const r = StreetRisk(level: 'high', total: 10, perSegment: 2, topCodes: [], peakHours: []);
    expect(r.levelLabel, 'Higher ticket activity');
  });
}
