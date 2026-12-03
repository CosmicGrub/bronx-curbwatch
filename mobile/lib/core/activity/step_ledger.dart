/// Turns readings of the phone's step sensor into steps per day.
///
/// The sensor (Android TYPE_STEP_COUNTER) gives ONE cumulative number: steps since the phone last restarted. It keeps counting
/// while this app is closed, so we only need to read it now and then and credit the difference. A restart sets it back to zero,
/// which shows up as a reading smaller than the last one: the new reading is then all steps taken since the restart.
///
/// Honest limits: steps between two readings are credited to the day of the LATER reading (so a walk across midnight with no
/// reading in between lands on one day), and steps taken while the phone was off or the sensor was reset between readings are
/// lost. The count is the phone's own sensor; it is not a medical measurement.
class StepSnapshot {
  const StepSnapshot(this.total, this.at);
  final int total;
  final DateTime at;
}

class StepCredit {
  const StepCredit(this.day, this.steps);
  final String day;
  final int steps;
}

class StepLedger {
  /// Largest credit accepted from one reading. A reading after a very long gap (or a sensor glitch) must not invent a
  /// marathon: 30,000 steps in one gap is already generous for the 15-minute-to-few-hour gaps we expect; anything above it is
  /// capped and flagged by the caller's log rather than trusted.
  static const maxCreditPerReading = 60000;

  /// Local calendar day key like 2026-12-03.
  static String dayKey(DateTime local) =>
      '${local.year.toString().padLeft(4, '0')}-${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')}';

  /// Steps to credit for [now] given the previous reading ([last], null the first time). The first reading only sets the
  /// baseline: nothing is credited, because we do not know when those steps were taken.
  static StepCredit? credit({required StepSnapshot? last, required StepSnapshot now}) {
    if (last == null) return null;
    if (now.at.isBefore(last.at)) return null; // clock went backwards: wait for the next sane reading
    final delta = now.total >= last.total ? now.total - last.total : now.total; // smaller = the phone restarted
    if (delta <= 0) return null;
    return StepCredit(dayKey(now.at.toLocal()), delta > maxCreditPerReading ? maxCreditPerReading : delta);
  }

  /// Turns Health Connect's per-day totals (index 0 = today, 1 = yesterday, ...) into ledger days. Missing or negative
  /// entries are dropped; a day is never lowered later (the database keeps the larger value).
  static Map<String, int> watchDays(List<int?> countsNewestFirst, DateTime nowLocal) {
    final out = <String, int>{};
    for (var i = 0; i < countsNewestFirst.length; i++) {
      final c = countsNewestFirst[i];
      if (c == null || c < 0) continue;
      out[dayKey(DateTime(nowLocal.year, nowLocal.month, nowLocal.day - i))] = c > 200000 ? 200000 : c;
    }
    return out;
  }
}
