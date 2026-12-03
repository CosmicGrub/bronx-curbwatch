import 'package:bronx_curbwatch/core/activity/step_ledger.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final t0 = DateTime(2026, 12, 3, 9);
  StepSnapshot s(int total, [int minutes = 0]) => StepSnapshot(total, t0.add(Duration(minutes: minutes)));

  test('the first reading is only a baseline', () => expect(StepLedger.credit(last: null, now: s(5000)), isNull));

  test('later readings credit the difference to the day of the later reading', () {
    final c = StepLedger.credit(last: s(5000), now: s(5600, 30))!;
    expect(c.steps, 600);
    expect(c.day, '2026-12-03');
  });

  test('a phone restart (counter back to a small number) credits everything since the restart', () {
    final c = StepLedger.credit(last: s(48000), now: s(220, 120))!;
    expect(c.steps, 220);
  });

  test('no movement, same value, or a clock that went backwards credits nothing', () {
    expect(StepLedger.credit(last: s(5000), now: s(5000, 10)), isNull);
    expect(StepLedger.credit(last: s(5000, 60), now: s(5400, 0)), isNull);
  });

  test('an implausible jump is capped, not trusted', () {
    expect(StepLedger.credit(last: s(0), now: s(900000, 60))!.steps, StepLedger.maxCreditPerReading);
  });

  test('a walk across midnight with no reading in between lands on the later day', () {
    final last = StepSnapshot(1000, DateTime(2026, 12, 3, 23, 50));
    final now = StepSnapshot(1800, DateTime(2026, 12, 4, 0, 20));
    expect(StepLedger.credit(last: last, now: now)!.day, '2026-12-04');
  });

  test('dayKey pads month and day', () => expect(StepLedger.dayKey(DateTime(2026, 3, 7)), '2026-03-07'));

  test('watch day totals map newest-first counts onto calendar days, skip gaps, cap nonsense', () {
    final m = StepLedger.watchDays([4200, null, 9000, -5, 999999], DateTime(2026, 3, 2, 15));
    expect(m, {'2026-03-02': 4200, '2026-02-28': 9000, '2026-02-26': 200000});
  });
}
