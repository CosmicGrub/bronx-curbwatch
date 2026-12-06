import '../models/override_state.dart';
import 'rule_evaluator.dart';

/// Park-until and the seven-day strip. Pure: no storage, no clock of its own, no Flutter. Both ask the one rule evaluator
/// "if I park here at time T and stay this long, what is the verdict?", so they can never disagree with the map.
class StayPlanner {
  StayPlanner._();

  static const minStay = Duration(minutes: 15);
  static const maxStay = Duration(days: 7);

  /// The real length of a stay from [nowWall] until [untilWall] (both NYC wall clock), measured through the real instant so a
  /// clock change in between counts correctly. Null when [untilWall] is not in the future. Clamped to [minStay]..[maxStay].
  static Duration? stayUntil(DateTime nowWall, DateTime untilWall) {
    if (!untilWall.isAfter(nowWall)) return null;
    final d = NycClock.toInstant(untilWall).difference(NycClock.toInstant(nowWall));
    if (d <= Duration.zero) return null;
    return d < minStay ? minStay : (d > maxStay ? maxStay : d);
  }

  /// Quick choices for park-until, as wall-clock times after [nowWall]: tonight at 8 am (street-sweeping style overnight),
  /// tomorrow 6 pm, and the day after at 8 am. Anything not in the future is left out.
  static List<({String key, DateTime at})> presets(DateTime nowWall) {
    DateTime at(int addDays, int h) => DateTime.utc(nowWall.year, nowWall.month, nowWall.day + addDays, h);
    final out = <({String key, DateTime at})>[
      (key: 'tonight8am', at: at(nowWall.hour < 8 ? 0 : 1, 8)),
      (key: 'tomorrow6pm', at: at(1, 18)),
      (key: 'dayAfter8am', at: at(2, 8)),
    ];
    return [for (final p in out) if (p.at.isAfter(nowWall)) p];
  }
}

enum StripState { ok, unknown, caution, blocked }

/// One stretch of a day with one state, from [startHour] to [endHour] (fractions of a day in hours, 0..24).
class StripRun {
  const StripRun(this.startHour, this.endHour, this.state, this.reason);
  final double startHour;
  final double endHour;
  final StripState state;

  /// Title of the finding that governs this stretch, when there is one.
  final String? reason;
}

class StripDay {
  const StripDay(this.date, this.runs);
  final DateTime date;
  final List<StripRun> runs;

  bool get allOk => runs.every((r) => r.state == StripState.ok);
}

typedef EvalAt = CurbVerdict Function(DateTime wall, Duration stay);

class WeekStrip {
  WeekStrip._();

  /// An "allowed" answer that carries an uncertainty (no sign data, old pack, unreadable signs, unconfirmed side) is "unknown", never
  /// "ok": the strip must not say clear where the map says "Not sure".
  static StripState stateOf(CurbVerdict v) => switch (v.verdict) {
        Verdict.allowed => v.uncertainty == null ? StripState.ok : StripState.unknown,
        Verdict.restricted => StripState.caution,
        Verdict.forbidden => StripState.blocked,
      };

  /// Seven days from the hour containing [startWall]. Each hour slot answers: "park here at the start of this hour for
  /// [slotMinutes] minutes". Neighbouring slots with the same state and reason merge into one run. Hours before [startWall] on
  /// the first day are left out. [evalAt] evaluates one slot (the caller supplies rules, meter and permits).
  static List<StripDay> build({required DateTime startWall, required EvalAt evalAt, int days = 7, int slotMinutes = 60}) {
    final first = DateTime.utc(startWall.year, startWall.month, startWall.day, startWall.hour);
    final slot = Duration(minutes: slotMinutes);
    final out = <StripDay>[];
    for (var d = 0; d < days; d++) {
      final day = DateTime.utc(startWall.year, startWall.month, startWall.day + d);
      final runs = <StripRun>[];
      double? runStart;
      StripState? state;
      String? reason;
      void close(double end) {
        final rs = runStart, st = state;
        if (rs != null && st != null) runs.add(StripRun(rs, end, st, reason));
        runStart = null;
      }

      for (var h = 0; h < 24; h++) {
        final t = DateTime.utc(day.year, day.month, day.day, h);
        if (t.isBefore(first)) continue;
        // The first slot is judged at the real start time (as the map does). Later slots are judged just after the statutory grace
        // window, because "park at 8:00" for a rule that starts at 8:00 is a ticket at 8:05, not a soft warning.
        final at = t == first ? startWall : t.add(const Duration(minutes: RuleEvaluator.graceMinutes + 1));
        final v = evalAt(at, slot);
        final s = stateOf(v);
        final r = s == StripState.ok ? null : (v.governing?.title ?? v.uncertainty?.name);
        if (runStart != null && s == state && r == reason) continue;
        close(h.toDouble());
        runStart = h.toDouble();
        state = s;
        reason = r;
      }
      close(24);
      out.add(StripDay(day, runs));
    }
    return out;
  }

  /// Plain-words summary of one day for a screen reader and for the share text, for example "blocked 8 to 10, caution 10 to 11".
  static String describeDay(StripDay d) {
    String h(double x) => x == x.roundToDouble() ? '${x.round()}' : x.toStringAsFixed(1);
    final bad = d.runs.where((r) => r.state != StripState.ok).toList();
    if (bad.isEmpty) return 'clear all day';
    if (bad.length == 1 && bad.first.state == StripState.unknown && bad.first.startHour == 0 && bad.first.endHour == 24) return 'not sure, read the signs';
    String word(StripState s) => switch (s) {
          StripState.blocked => 'blocked',
          StripState.caution => 'caution',
          _ => 'not sure',
        };
    return bad.map((r) => '${word(r.state)} ${h(r.startHour)} to ${h(r.endHour)}').join(', ');
  }
}
