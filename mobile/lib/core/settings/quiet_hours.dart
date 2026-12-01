import '../notifications/alarm_scheduler.dart';

/// Pure quiet-hours filter for planned alarms. Only changes WHEN a notification is shown (or drops it); it never
/// changes what the rule engine says. Critical (urgent) alarms are untouched unless [appliesToCritical] is set.
class QuietHours {
  const QuietHours({required this.enabled, required this.startMin, required this.endMin, this.appliesToCritical = false});
  final bool enabled;
  final int startMin;
  final int endMin;
  final bool appliesToCritical;

  static const off = QuietHours(enabled: false, startMin: 22 * 60, endMin: 7 * 60);

  /// True when [wall]'s time of day is inside the window (handles windows that cross midnight; start == end = never).
  bool isQuiet(DateTime wall) {
    if (!enabled || startMin == endMin) return false;
    final m = wall.hour * 60 + wall.minute;
    return startMin < endMin ? (m >= startMin && m < endMin) : (m >= startMin || m < endMin);
  }

  /// End of the quiet window that contains [wall].
  DateTime windowEnd(DateTime wall) {
    final m = wall.hour * 60 + wall.minute;
    var day = DateTime.utc(wall.year, wall.month, wall.day);
    if (startMin > endMin && m >= startMin) day = day.add(const Duration(days: 1));
    return day.add(Duration(minutes: endMin));
  }

  /// A deferred reminder must still arrive at least this long before the next critical alert of the same plan.
  static const Duration safeMargin = Duration(minutes: 15);

  /// Non-critical alarms inside the window move to the window's end, but ONLY when that is still at least [safeMargin]
  /// before the next critical (urgent) alarm in the same plan (the move-by, meter or deadline warnings). Otherwise the
  /// reminder is dropped: a "move tomorrow by 8:00" note delivered at 9:00 would be false comfort. Critical ones stay
  /// (or are dropped when [appliesToCritical]: a "move now" alert after the fact is useless).
  List<PlannedAlarm> apply(List<PlannedAlarm> plan) {
    if (!enabled) return plan;
    final out = <PlannedAlarm>[];
    for (final a in plan) {
      if (!isQuiet(a.whenWall)) {
        out.add(a);
      } else if (a.urgent) {
        if (!appliesToCritical) out.add(a);
      } else {
        final moved = windowEnd(a.whenWall);
        DateTime? deadline;
        for (final o in plan) {
          if (o.urgent && o.whenWall.isAfter(a.whenWall) && (deadline == null || o.whenWall.isBefore(deadline))) deadline = o.whenWall;
        }
        if (deadline != null && moved.add(safeMargin).isAfter(deadline)) continue; // would arrive too late to help
        out.add(PlannedAlarm(kind: a.kind, whenWall: moved, title: a.title, body: a.body, urgent: a.urgent));
      }
    }
    out.sort((a, b) => a.whenWall.compareTo(b.whenWall));
    return out;
  }
}
