import 'package:flutter/foundation.dart';

import '../settings/display_format.dart';

/// When the driver expects to arrive: Now, +30 min, +1 h or a custom clock time. All times are NYC wall clock.
/// Holds only the choice; the caller passes the current wall time to [resolve], so this never reads a clock.
class ArrivalPlan extends ChangeNotifier {
  int _offsetMin = 0;
  DateTime? _custom;

  static const presets = <int>[0, 30, 60];

  int get offsetMin => _offsetMin;
  DateTime? get customWall => _custom;
  bool get isNow => _custom == null && _offsetMin == 0;
  bool get isCustom => _custom != null;

  void setOffset(int minutes) {
    final m = minutes < 0 ? 0 : minutes;
    if (_custom == null && m == _offsetMin) return;
    _custom = null;
    _offsetMin = m;
    notifyListeners();
  }

  void setCustom(DateTime wall) {
    if (_custom == wall) return;
    _custom = wall;
    notifyListeners();
  }

  /// Arrival wall time given the current wall time. A custom time that has already passed resolves to [nowWall].
  DateTime resolve(DateTime nowWall) {
    final c = _custom;
    if (c != null) return c.isBefore(nowWall) ? nowWall : c;
    return nowWall.add(Duration(minutes: _offsetMin));
  }

  /// Next occurrence of [hour]:[minute] at or after [nowWall] (today, else tomorrow).
  static DateTime nextClockTime(int hour, int minute, DateTime nowWall) {
    final today = DateTime.utc(nowWall.year, nowWall.month, nowWall.day, hour, minute);
    return today.isBefore(nowWall) ? today.add(const Duration(days: 1)) : today;
  }

  String label(DateTime nowWall) {
    if (_custom != null) return formatArrival(resolve(nowWall), nowWall);
    return switch (_offsetMin) {
      0 => 'Now',
      60 => '+1 h',
      final m when m % 60 == 0 => '+${m ~/ 60} h',
      final m => '+$m min',
    };
  }

  /// "3:30 PM" for today, "Thu 3:30 PM" for another day.
  static String formatArrival(DateTime t, DateTime nowWall) {
    final clock = DisplayFormat.clock(t);
    final sameDay = t.year == nowWall.year && t.month == nowWall.month && t.day == nowWall.day;
    return sameDay ? clock : '${const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][t.weekday - 1]} $clock';
  }
}
