import 'package:bronx_curbwatch/core/models/override_state.dart';
import 'package:bronx_curbwatch/core/notifications/alarm_scheduler.dart';
import 'package:bronx_curbwatch/core/settings/quiet_hours.dart';
import 'package:flutter_test/flutter_test.dart';

PlannedAlarm _a(AlarmKind k, DateTime w, {bool urgent = true}) => PlannedAlarm(kind: k, whenWall: w, title: 't', body: 'b', urgent: urgent);

void main() {
  const q = QuietHours(enabled: true, startMin: 18 * 60, endMin: 9 * 60);

  test('evening-before reminder for an 08:00 move-by is dropped, not delivered at 09:00', () {
    final moveBy = DateTime.utc(2026, 12, 3, 8);
    final out = q.apply([
      _a(AlarmKind.moveEveningBefore, DateTime.utc(2026, 12, 2, 19), urgent: false),
      _a(AlarmKind.moveWarn60, moveBy.subtract(const Duration(hours: 1))),
      _a(AlarmKind.moveNow, moveBy),
    ]);
    expect(out.map((a) => a.kind), [AlarmKind.moveWarn60, AlarmKind.moveNow]);
  });

  test('deferred reminder is kept when it still lands a safe margin before the next critical alert', () {
    final out = q.apply([
      _a(AlarmKind.moveEveningBefore, DateTime.utc(2026, 12, 2, 19), urgent: false),
      _a(AlarmKind.moveWarn60, DateTime.utc(2026, 12, 3, 11)),
    ]);
    expect(out.first.kind, AlarmKind.moveEveningBefore);
    expect(out.first.whenWall, DateTime.utc(2026, 12, 3, 9));
  });

  test('exactly less than the margin before the critical alert is dropped; exactly the margin is kept', () {
    final tooClose = q.apply([_a(AlarmKind.abandonedDay6, DateTime.utc(2026, 12, 2, 20), urgent: false), _a(AlarmKind.abandonedFinal, DateTime.utc(2026, 12, 3, 9, 14))]);
    expect(tooClose.map((a) => a.kind), [AlarmKind.abandonedFinal]);
    final ok = q.apply([_a(AlarmKind.abandonedDay6, DateTime.utc(2026, 12, 2, 20), urgent: false), _a(AlarmKind.abandonedFinal, DateTime.utc(2026, 12, 3, 9, 15))]);
    expect(ok.length, 2);
  });

  test('critical alerts still drop only with the explicit opt-in, and the deadline uses the original plan', () {
    const strict = QuietHours(enabled: true, startMin: 18 * 60, endMin: 9 * 60, appliesToCritical: true);
    final out = strict.apply([
      _a(AlarmKind.moveEveningBefore, DateTime.utc(2026, 12, 2, 19), urgent: false),
      _a(AlarmKind.moveWarn60, DateTime.utc(2026, 12, 3, 7)),
    ]);
    expect(out, isEmpty, reason: 'critical dropped by opt-in, reminder dropped as too late');
  });

  test('a non-critical alarm with no critical alarm after it is simply deferred', () {
    final out = q.apply([_a(AlarmKind.ticketDue14, DateTime.utc(2026, 12, 2, 23), urgent: false)]);
    expect(out.single.whenWall, DateTime.utc(2026, 12, 3, 9));
  });

  test('window crossing midnight, alarm after midnight: deferred to same morning unless a critical alert is near', () {
    final out = q.apply([
      _a(AlarmKind.abandonedDay6, DateTime.utc(2026, 12, 3, 1), urgent: false),
      _a(AlarmKind.moveNow, DateTime.utc(2026, 12, 3, 9, 10)),
    ]);
    expect(out.map((a) => a.kind), [AlarmKind.moveNow]);
  });

  group('DST days (wall-clock arithmetic, NYC)', () {
    setUp(NycClock.ensureInitialized);

    test('spring forward 2026-03-08: deferral stays on the wall clock and never moves earlier in real time', () {
      final orig = DateTime.utc(2026, 3, 8, 1, 30);
      final out = q.apply([_a(AlarmKind.abandonedDay6, orig, urgent: false)]);
      expect(out.single.whenWall, DateTime.utc(2026, 3, 8, 9));
      expect(NycClock.toInstant(out.single.whenWall).isAfter(NycClock.toInstant(orig)), isTrue);
    });

    test('fall back 2026-11-01: 08:00 move-by after the 25-hour night still drops the evening reminder', () {
      final moveBy = DateTime.utc(2026, 11, 1, 8);
      final out = q.apply([
        _a(AlarmKind.moveEveningBefore, DateTime.utc(2026, 10, 31, 19), urgent: false),
        _a(AlarmKind.moveWarn60, moveBy.subtract(const Duration(hours: 1))),
      ]);
      expect(out.map((a) => a.kind), [AlarmKind.moveWarn60]);
    });

    test('window starting on the spring-forward night ends at the next 09:00 wall time', () {
      expect(q.windowEnd(DateTime.utc(2026, 3, 7, 23)), DateTime.utc(2026, 3, 8, 9));
      expect(q.windowEnd(DateTime.utc(2026, 3, 8, 3)), DateTime.utc(2026, 3, 8, 9));
    });
  });
}
