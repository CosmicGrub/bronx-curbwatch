import 'dart:convert';

import 'package:bronx_curbwatch/core/models/override_state.dart';
import 'package:flutter_test/flutter_test.dart';

/// A cached overrides document must never describe a different day, and a stale one loses its weather and stadium parts.
void main() {
  final wallToday = DateTime.utc(2026, 12, 1); // NYC wall clock date (date-only)
  String doc({required String date, required String validUntil, String holiday = 'none'}) => jsonEncode({
        'nyc_local_date': date,
        'valid_until': validUntil,
        'asp': {'name': holiday == 'none' ? null : 'Test holiday', 'holiday_type': holiday, 'upcoming_7d': []},
        'weather': {'snow_emergency_possible': true, 'flood_warning': false},
        'stadium': {'tfr_active': true},
      });

  test('a document for another day is dropped (a cached holiday must not suspend ASP on later days)', () {
    final yesterday = doc(date: '2026-11-30', validUntil: '2026-11-30T15:00:00Z', holiday: 'major');
    expect(OverrideState.tryDecodeCached(yesterday, wallToday, DateTime.utc(2026, 12, 1, 15)), isNull);
  });

  test("today's fresh document is used in full", () {
    final s = OverrideState.tryDecodeCached(doc(date: '2026-12-01', validUntil: '2026-12-01T15:15:00Z'), wallToday, DateTime.utc(2026, 12, 1, 15, 5))!;
    expect(s.snowAlert, isTrue);
    expect(s.tfrActive, isTrue);
  });

  test("today's expired document keeps the day's ASP status but loses weather and stadium", () {
    final s = OverrideState.tryDecodeCached(doc(date: '2026-12-01', validUntil: '2026-12-01T15:15:00Z', holiday: 'major'), wallToday, DateTime.utc(2026, 12, 1, 20))!;
    expect(s.snowAlert, isFalse);
    expect(s.tfrActive, isFalse);
    expect(s.aspSuspendedOn(wallToday), isTrue);
  });

  test('missing or corrupt cache gives null', () {
    expect(OverrideState.tryDecodeCached(null, wallToday, DateTime.utc(2026, 12, 1)), isNull);
    expect(OverrideState.tryDecodeCached('{not json', wallToday, DateTime.utc(2026, 12, 1)), isNull);
    expect(OverrideState.tryDecodeCached(jsonEncode({'asp': {}}), wallToday, DateTime.utc(2026, 12, 1)), isNull);
  });
}
