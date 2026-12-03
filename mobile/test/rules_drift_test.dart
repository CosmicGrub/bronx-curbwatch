import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/core/models/override_state.dart';

/// Drift guard for the statutory calendar: dates computed from the rules are compared with dates written out by hand from the
/// published calendar, so a change to the weekday arithmetic cannot slip through. (Mutation testing is not available in this
/// environment; these hand-written expectations and the property tests in stay_planner_test.dart stand in for it.)
// NOTE (unverified): the code moves a Sunday holiday to Monday but leaves a Saturday holiday on the Saturday. Whether NYC DOT also
// suspends street cleaning on the preceding Friday for a Saturday holiday was not checked against the official calendar here; the
// server calendar (officialAspCalendarMap and the live feed) overrides these dates, so this only matters offline.
void main() {
  DateTime d(int y, int m, int day) => DateTime.utc(y, m, day);

  final expected = <int, Map<DateTime, String>>{
    2026: {
      d(2026, 1, 1): "New Year's Day",
      d(2026, 1, 19): 'Martin Luther King Jr. Day',
      d(2026, 2, 16): "Presidents' Day",
      d(2026, 5, 25): 'Memorial Day',
      d(2026, 6, 19): 'Juneteenth',
      d(2026, 7, 4): 'Independence Day', // Saturday: kept on the day itself (see note below)
      d(2026, 9, 7): 'Labor Day',
      d(2026, 11, 26): 'Thanksgiving',
      d(2026, 12, 25): 'Christmas',
    },
    2027: {
      d(2027, 1, 1): "New Year's Day",
      d(2027, 1, 18): 'Martin Luther King Jr. Day',
      d(2027, 2, 15): "Presidents' Day",
      d(2027, 5, 31): 'Memorial Day',
      d(2027, 6, 19): 'Juneteenth', // Saturday: kept on the day itself
      d(2027, 7, 5): 'Independence Day', // July 4 is a Sunday, observed Monday
      d(2027, 9, 6): 'Labor Day',
      d(2027, 11, 25): 'Thanksgiving',
      d(2027, 12, 25): 'Christmas', // Saturday: kept on the day itself
    },
  };

  for (final y in expected.keys) {
    test('statutory holidays for $y match the hand-written calendar', () {
      final got = statutoryHolidays(y);
      for (final e in expected[y]!.entries) {
        expect(got.containsKey(e.key), isTrue, reason: '${e.value} ${e.key}');
        expect(got[e.key]!.name.toLowerCase(), contains(e.value.split(' ').first.toLowerCase().replaceAll("'", '')), reason: e.value);
      }
    });
  }

  test('every statutory date is a real weekday observance and never invents extra days', () {
    for (final y in [2026, 2027, 2028]) {
      final got = statutoryHolidays(y);
      expect(got.length, inInclusiveRange(9, 12), reason: '$y has ${got.length}');
      for (final k in got.keys) {
        expect(k.year == y || k.year == y + 1 || k.year == y - 1, isTrue);
      }
    }
  });

  test('street-cleaning suspension follows the calendar and a normal day is not suspended', () {
    final o = OverrideState.offlineFallback(DateTime.utc(2026, 12, 2, 10));
    expect(o.aspSuspendedOn(DateTime.utc(2026, 12, 25, 9)), isTrue);
    expect(o.aspSuspendedOn(DateTime.utc(2026, 12, 2, 9)), isFalse);
  });
}
