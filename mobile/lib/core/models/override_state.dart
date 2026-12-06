import 'dart:convert';

import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'asp_calendar_data.dart';

/// NYC wall-clock helpers.
///
/// The rule engine works on *wall-clock* `DateTime`s: the year/month/day/hour/minute you would read
/// off a clock in New York, stored in a UTC-flagged `DateTime` purely as a timezone-free container.
/// This keeps every comparison independent of the phone's timezone. DST edge hours (two nights a
/// year) are approximated as ordinary hours.
class NycClock {
  NycClock._();
  static bool _init = false;
  static late tz.Location _nyc;

  static void ensureInitialized() {
    if (_init) return;
    tzdata.initializeTimeZones();
    _nyc = tz.getLocation('America/New_York');
    _init = true;
  }

  static tz.Location get location {
    ensureInitialized();
    return _nyc;
  }

  /// Real instant -> NYC wall clock.
  static DateTime toWall(DateTime instant) {
    final t = tz.TZDateTime.from(instant, location);
    return DateTime.utc(t.year, t.month, t.day, t.hour, t.minute, t.second);
  }

  static DateTime nowWall() => toWall(DateTime.now());

  /// NYC wall clock -> real instant (for scheduling notifications / persistence).
  static DateTime toInstant(DateTime wall) =>
      tz.TZDateTime(location, wall.year, wall.month, wall.day, wall.hour, wall.minute, wall.second).toUtc();

  static tz.TZDateTime toTz(DateTime wall) =>
      tz.TZDateTime(location, wall.year, wall.month, wall.day, wall.hour, wall.minute, wall.second);

  static DateTime dateOnly(DateTime wall) => DateTime.utc(wall.year, wall.month, wall.day);
}

enum HolidayType {
  none,
  aspOnly,
  major;

  static HolidayType parse(String? s) => switch ((s ?? '').toUpperCase()) {
        'MAJOR' => HolidayType.major,
        'ASP_ONLY' => HolidayType.aspOnly,
        _ => HolidayType.none,
      };
}

/// Official NYC DOT ASP suspension calendar (religious + legal holidays), bundled for offline use.
Map<DateTime, HolidayEntry> officialAspCalendarMap() => {
      for (final (iso, name, major) in officialAspCalendar)
        () {
          final d = DateTime.parse(iso);
          return DateTime.utc(d.year, d.month, d.day);
        }(): HolidayEntry(name, major ? HolidayType.major : HolidayType.aspOnly),
    };

class HolidayEntry {
  const HolidayEntry(this.name, this.type);
  final String name;
  final HolidayType type;
}

/// Everything dynamic that can override the static sign rules.
class OverrideState {
  OverrideState({
    required this.calendar,
    required this.schoolInSessionToday,
    required this.snowAlert,
    required this.floodWarning,
    required this.stadiumLockoutStart,
    required this.stadiumLockoutEnd,
    required this.nextStadiumLockoutStart,
    required this.tfrActive,
    required this.fetchedAt,
    required this.fromServer,
  });

  /// date-only (UTC-flagged) -> holiday
  final Map<DateTime, HolidayEntry> calendar;
  final bool schoolInSessionToday;
  final bool snowAlert;
  final bool floodWarning;
  final DateTime? stadiumLockoutStart; // wall-clock, active lockout window
  final DateTime? stadiumLockoutEnd;
  final DateTime? nextStadiumLockoutStart;
  final bool tfrActive;
  final DateTime fetchedAt; // real instant
  final bool fromServer;

  HolidayType holidayOn(DateTime wall) => calendar[NycClock.dateOnly(wall)]?.type ?? HolidayType.none;
  HolidayEntry? entryOn(DateTime wall) => calendar[NycClock.dateOnly(wall)];

  /// What this state can honestly say about a moment other than now: the holiday calendar and the school-day rule hold for any
  /// date, but today's snow, flood and flight-restriction flags do not, so they are switched off.
  ///
  /// If [now] is given, today's alerts are kept for moments within the next 24 hours (an active snow emergency or flood warning is
  /// still in force tomorrow morning), so the view is never more permissive than the map in that window.
  OverrideState viewAt(DateTime wall, {DateTime? now}) {
    final soon = now != null && wall.difference(now) < const Duration(hours: 24);
    return OverrideState(
        calendar: calendar,
        schoolInSessionToday: schoolInSessionOn(wall),
        snowAlert: soon && snowAlert,
        floodWarning: soon && floodWarning,
        stadiumLockoutStart: stadiumLockoutStart,
        stadiumLockoutEnd: stadiumLockoutEnd,
        nextStadiumLockoutStart: nextStadiumLockoutStart,
        tfrActive: soon && tfrActive,
        fetchedAt: fetchedAt,
        fromServer: fromServer,
      );
  }

  bool aspSuspendedOn(DateTime wall) => holidayOn(wall) != HolidayType.none;

  /// DOE school day heuristic (weekdays between the first Thursday after Labor Day and June 26,
  /// excluding calendar holidays and the winter recess).
  bool schoolInSessionOn(DateTime wall) => _heuristicSchool(wall) && holidayOn(wall) == HolidayType.none;
  bool metersSuspendedOn(DateTime wall) => holidayOn(wall) == HolidayType.major;

  bool stadiumLockoutActiveAt(DateTime wall) =>
      stadiumLockoutStart != null &&
      stadiumLockoutEnd != null &&
      !wall.isBefore(stadiumLockoutStart!) &&
      wall.isBefore(stadiumLockoutEnd!);

  /// Offline fallback: statutory holidays only, no weather / stadium knowledge.
  factory OverrideState.offlineFallback(DateTime wallNow) => OverrideState(
        calendar: {for (final y in [wallNow.year - 1, wallNow.year, wallNow.year + 1]) ...statutoryHolidays(y), ...officialAspCalendarMap()},
        schoolInSessionToday: _heuristicSchool(wallNow),
        snowAlert: false,
        floodWarning: false,
        stadiumLockoutStart: null,
        stadiumLockoutEnd: null,
        nextStadiumLockoutStart: null,
        tfrActive: false,
        fetchedAt: DateTime.now().toUtc(),
        fromServer: false,
      );

  /// Parse `/v1/status/overrides`, layering server holidays over the statutory table.
  factory OverrideState.fromServerJson(Map<String, Object?> j, DateTime wallNow) {
    final cal = {for (final y in [wallNow.year - 1, wallNow.year, wallNow.year + 1]) ...statutoryHolidays(y), ...officialAspCalendarMap()};
    final asp = (j['asp'] as Map?)?.cast<String, Object?>() ?? const {};
    final todayName = asp['name'] as String?;
    final todayType = HolidayType.parse(asp['holiday_type'] as String?);
    cal[NycClock.dateOnly(wallNow)] = todayType == HolidayType.none
        ? (cal[NycClock.dateOnly(wallNow)] ?? const HolidayEntry('', HolidayType.none))
        : HolidayEntry(todayName ?? 'ASP suspension', todayType);
    if (cal[NycClock.dateOnly(wallNow)]!.type == HolidayType.none) cal.remove(NycClock.dateOnly(wallNow));
    for (final u in ((asp['upcoming_7d'] as List?) ?? const [])) {
      final m = (u as Map).cast<String, Object?>();
      final d = DateTime.parse(m['date'] as String);
      cal[DateTime.utc(d.year, d.month, d.day)] = HolidayEntry((m['name'] as String?) ?? 'ASP suspension', HolidayType.parse(m['type'] as String?));
    }
    final weather = (j['weather'] as Map?)?.cast<String, Object?>() ?? const {};
    final stadium = (j['stadium'] as Map?)?.cast<String, Object?>() ?? const {};
    DateTime? wall(Object? iso) => iso == null ? null : NycClock.toWall(DateTime.parse(iso as String).toUtc());
    final active = (stadium['active'] as Map?)?.cast<String, Object?>();
    final next = (stadium['next'] as Map?)?.cast<String, Object?>();
    return OverrideState(
      calendar: cal,
      schoolInSessionToday: ((j['school'] as Map?)?['in_session'] as bool?) ?? _heuristicSchool(wallNow),
      snowAlert: (weather['snow_emergency_possible'] as bool?) ?? false,
      floodWarning: (weather['flood_warning'] as bool?) ?? false,
      stadiumLockoutStart: wall(active?['lockout_start']),
      stadiumLockoutEnd: wall(active?['lockout_end']),
      nextStadiumLockoutStart: wall(next?['lockout_start']),
      tfrActive: (stadium['tfr_active'] as bool?) ?? false,
      fetchedAt: DateTime.now().toUtc(),
      fromServer: true,
    );
  }

  static bool _heuristicSchool(DateTime w) {
    if (w.weekday >= 6) return false;
    final labor = nthWeekday(w.year, 9, DateTime.monday, 1);
    final start = labor.add(Duration(days: ((DateTime.thursday - labor.weekday) % 7)));
    if (w.month >= 7 && w.isBefore(start)) return false;
    if (!w.isBefore(DateTime.utc(w.year, 6, 27)) && w.isBefore(DateTime.utc(w.year, 9, 1))) return false;
    if ((w.month == 12 && w.day >= 24) || (w.month == 1 && w.day == 1)) return false;
    return true;
  }

  /// Rebuilds the cached overrides document. Safe against reuse: a document that does not describe TODAY (NYC date) is
  /// dropped, because `fromServerJson` pins the document's ASP status to the current date and would otherwise turn a
  /// holiday cached last week into "ASP suspended today". A same-day document whose `valid_until` has passed keeps its
  /// ASP calendar (it cannot change within the day) but loses the weather and stadium parts, which can.
  static OverrideState? tryDecodeCached(String? s, DateTime wallNow, DateTime nowUtc, {Duration skew = const Duration(minutes: 10)}) {
    if (s == null) return null;
    try {
      final j = (jsonDecode(s) as Map).cast<String, Object?>();
      final today = '${wallNow.year.toString().padLeft(4, '0')}-${wallNow.month.toString().padLeft(2, '0')}-${wallNow.day.toString().padLeft(2, '0')}';
      if (j['nyc_local_date'] != today) return null;
      final until = DateTime.tryParse('${j['valid_until']}')?.toUtc();
      final fresh = until != null && !nowUtc.toUtc().isAfter(until.add(skew));
      if (!fresh) {
        j
          ..remove('weather')
          ..remove('stadium');
      }
      return OverrideState.fromServerJson(j, wallNow);
    } catch (_) {
      // silent-ok: pure model file (no I/O imports). A corrupt cache returns null and the caller keeps the statutory table.
      return null;
    }
  }

  static OverrideState? tryDecode(String? s, DateTime wallNow) {
    if (s == null) return null;
    try {
      return OverrideState.fromServerJson((jsonDecode(s) as Map).cast<String, Object?>(), wallNow);
    } catch (_) {
      // silent-ok: pure model file (no I/O imports). A corrupt cache returns null and the caller refetches/falls back.
      return null;
    }
  }
}

DateTime nthWeekday(int year, int month, int weekday, int n) {
  var d = DateTime.utc(year, month, 1);
  d = d.add(Duration(days: (weekday - d.weekday) % 7));
  return d.add(Duration(days: 7 * (n - 1)));
}

DateTime lastWeekday(int year, int month, int weekday) {
  var d = DateTime.utc(month == 12 ? year + 1 : year, month == 12 ? 1 : month + 1, 1).subtract(const Duration(days: 1));
  d = d.subtract(Duration(days: (d.weekday - weekday) % 7));
  return d;
}

DateTime _observed(DateTime d) => d.weekday == DateTime.sunday ? d.add(const Duration(days: 1)) : d;

/// Federal / NYC legal holidays. MAJOR = ASP and meters suspended; ASP_ONLY = ASP suspended, meters stay in
/// effect. Religious-observance suspensions change yearly and arrive through the server calendar.
Map<DateTime, HolidayEntry> statutoryHolidays(int year) {
  final h = <DateTime, HolidayEntry>{};
  void add(DateTime d, String name, HolidayType t) => h[DateTime.utc(d.year, d.month, d.day)] = HolidayEntry(name, t);
  add(_observed(DateTime.utc(year, 1, 1)), "New Year's Day", HolidayType.major);
  add(nthWeekday(year, 1, DateTime.monday, 3), 'Martin Luther King Jr. Day', HolidayType.aspOnly);
  add(nthWeekday(year, 2, DateTime.monday, 3), "Presidents' Day", HolidayType.aspOnly);
  add(lastWeekday(year, 5, DateTime.monday), 'Memorial Day', HolidayType.aspOnly);
  add(_observed(DateTime.utc(year, 6, 19)), 'Juneteenth', HolidayType.aspOnly);
  add(_observed(DateTime.utc(year, 7, 4)), 'Independence Day', HolidayType.aspOnly);
  add(nthWeekday(year, 9, DateTime.monday, 1), 'Labor Day', HolidayType.aspOnly);
  add(nthWeekday(year, 10, DateTime.monday, 2), "Columbus / Indigenous Peoples' Day", HolidayType.aspOnly);
  add(_observed(DateTime.utc(year, 11, 11)), 'Veterans Day', HolidayType.aspOnly);
  add(nthWeekday(year, 11, DateTime.thursday, 4), 'Thanksgiving', HolidayType.major);
  add(_observed(DateTime.utc(year, 12, 25)), 'Christmas Day', HolidayType.major);
  return h;
}
