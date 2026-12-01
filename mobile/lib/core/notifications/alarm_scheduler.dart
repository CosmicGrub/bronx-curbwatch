import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../engine/rule_evaluator.dart';
import '../models/curb_models.dart';
import '../models/override_state.dart';

enum AlarmKind {
  meterWarn15,
  meterWarn5,
  meterExpired,
  moveEveningBefore,
  moveWarn60,
  moveWarn15,
  moveNow,
  permitNightBefore,
  permitWarn60,
  abandonedDay6,
  abandonedFinal,
  meterDrift,
  ticketDue14,
  ticketDue3,
  ticketDue1,
  hearingEve,
  hearingMorning,
}

class PlannedAlarm {
  const PlannedAlarm({required this.kind, required this.whenWall, required this.title, required this.body, this.urgent = true});
  final AlarmKind kind;
  final DateTime whenWall; // NYC wall clock
  final String title;
  final String body;
  final bool urgent;
}

/// Pure planner: which alarms should exist for a parked car. Fully deterministic and unit-tested.
class AlarmPlanner {
  AlarmPlanner._();

  /// Reminders before a parking ticket's response window (penalty day) closes.
  /// [issuedWall] is the NYC wall-clock issue date; reminders fire at 9:00 AM.
  static List<PlannedAlarm> planTicket({
    required String summons,
    required DateTime issuedWall,
    required DateTime wallNow,
    int penaltyDay = 30,
  }) {
    final issueDay = DateTime.utc(issuedWall.year, issuedWall.month, issuedWall.day);
    final due = issueDay.add(Duration(days: penaltyDay));
    final out = <PlannedAlarm>[];
    void add(AlarmKind k, int daysBefore, String title) {
      final when = due.subtract(Duration(days: daysBefore)).add(const Duration(hours: 9));
      if (when.isAfter(wallNow.add(const Duration(seconds: 5)))) {
        out.add(PlannedAlarm(
          kind: k,
          whenWall: when,
          title: title,
          body: 'Summons $summons: pay or dispute by ${due.month}/${due.day} to avoid the late penalty.',
          urgent: daysBefore <= 3,
        ));
      }
    }
    add(AlarmKind.ticketDue14, 14, 'Ticket due in 14 days');
    add(AlarmKind.ticketDue3, 3, 'Ticket due in 3 days');
    add(AlarmKind.ticketDue1, 1, 'Ticket due tomorrow');
    return out;
  }

  /// Reminders for a scheduled dispute hearing (evening before at 7 PM, morning of at 7 AM).
  static List<PlannedAlarm> planHearing({required String summons, required DateTime hearingWall, required DateTime wallNow}) {
    final out = <PlannedAlarm>[];
    void add(AlarmKind k, DateTime when, String title) {
      if (when.isAfter(wallNow.add(const Duration(seconds: 5)))) {
        out.add(PlannedAlarm(kind: k, whenWall: when, title: title, body: 'Summons $summons: bring your evidence and photos.', urgent: true));
      }
    }
    final day = DateTime.utc(hearingWall.year, hearingWall.month, hearingWall.day);
    add(AlarmKind.hearingEve, day.subtract(const Duration(days: 1)).add(const Duration(hours: 19)), 'Dispute hearing tomorrow');
    add(AlarmKind.hearingMorning, day.add(const Duration(hours: 7)), 'Dispute hearing today');
    return out;
  }

  static String _dur(int m) => m % 60 == 0 ? (m == 60 ? '1 hour' : '${m ~/ 60} hours') : '$m minutes';

  static String _hm(DateTime t) {
    final h12 = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return '$h12:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'AM' : 'PM'}';
  }

  static List<PlannedAlarm> plan({
    required ParkingSession session,
    required CurbVerdict verdict,
    required List<ConstructionPermit> permits,
    required DateTime wallNow,
    String? streetName,
    int leadMin = 60,
    int finalMin = 15,
  }) {
    final out = <PlannedAlarm>[];
    final where = streetName ?? 'your car';
    void add(AlarmKind k, DateTime when, String title, String body, {bool urgent = true}) {
      if (when.isAfter(wallNow.add(const Duration(seconds: 5)))) out.add(PlannedAlarm(kind: k, whenWall: when, title: title, body: body, urgent: urgent));
    }

    // Meter: armed from a scanned receipt / ParkNYC session.
    if (session.paidUntil != null) {
      final exp = NycClock.toWall(session.paidUntil!);
      add(AlarmKind.meterWarn15, exp.subtract(const Duration(minutes: 15)), 'Meter expires in 15 min', 'Re-pay or move $where before ${_hm(exp)}.');
      add(AlarmKind.meterWarn5, exp.subtract(const Duration(minutes: 5)), 'Meter expires in 5 min', 'Last chance to re-pay: expires ${_hm(exp)}.');
      add(AlarmKind.meterExpired, exp.add(const Duration(minutes: RuleEvaluator.graceMinutes - 1)), 'Meter expired: grace ending',
          'The 5-minute grace period ends at ${_hm(exp.add(const Duration(minutes: RuleEvaluator.graceMinutes)))}.');
    }

    // Restriction start (ASP, No Parking, truck ban, commercial cap, stadium...)
    final moveBy = verdict.moveBy;
    if (moveBy != null) {
      final label = verdict.governing?.title ?? 'A parking restriction';
      final eve = DateTime.utc(moveBy.year, moveBy.month, moveBy.day, 19).subtract(const Duration(days: 1));
      if (moveBy.difference(wallNow) > const Duration(hours: 14) && moveBy.hour < 12) {
        add(AlarmKind.moveEveningBefore, eve, 'Move your car tomorrow by ${_hm(moveBy)}', '$label at $where. Set your plan tonight.', urgent: false);
      }
      add(AlarmKind.moveWarn60, moveBy.subtract(Duration(minutes: leadMin)), 'Move $where within ${_dur(leadMin)}', '$label starts ${_hm(moveBy)}.');
      add(AlarmKind.moveWarn15, moveBy.subtract(Duration(minutes: finalMin)), 'Move now: $finalMin minutes left', '$label starts ${_hm(moveBy)}.');
      add(AlarmKind.moveNow, moveBy, 'Restriction starting', '$label starts now. Grace ends ${_hm(moveBy.add(const Duration(minutes: RuleEvaluator.graceMinutes)))}.');
    }

    // Night-before construction watchdog (7:00 PM the evening before the permit starts).
    final permit = permits.where((p) => p.end.isAfter(wallNow) && p.start.isAfter(wallNow)).toList()
      ..sort((a, b) => a.start.compareTo(b.start));
    if (permit.isNotEmpty) {
      final p = permit.first;
      final day = DateTime.utc(p.start.year, p.start.month, p.start.day);
      var night = day.subtract(const Duration(days: 1)).add(const Duration(hours: 19));
      if (!night.isAfter(wallNow) && p.start.difference(wallNow) > const Duration(hours: 2)) {
        night = wallNow.add(const Duration(minutes: 1)); // permit appeared after 7 PM: warn immediately
      }
      add(AlarmKind.permitNightBefore, night, 'Street work tomorrow at ${p.street ?? where}',
          '${p.purpose ?? 'DOT construction permit'} starts ${_hm(p.start)}. Move your car tonight.');
      add(AlarmKind.permitWarn60, p.start.subtract(const Duration(hours: 1)), 'Construction starts in 1 hour', 'Move $where before ${_hm(p.start)}.');
    }

    // 7-day guard.
    final since = NycClock.toWall(session.startedAt);
    add(AlarmKind.abandonedDay6, DateTime.utc(since.year, since.month, since.day, 9).add(const Duration(days: 6)),
        'Parked 6 days', 'Move $where within 24 hours (7-day vehicle guard).', urgent: false);
    add(AlarmKind.abandonedFinal, since.add(const Duration(days: 7)).subtract(const Duration(hours: 3)),
        'Parked almost 7 days', 'Move $where now to stay under the 7-day limit.');

    out.sort((a, b) => a.whenWall.compareTo(b.whenWall));
    return out;
  }
}

abstract class Notifier {
  Future<void> showNow(String title, String body, {bool urgent = true});
}

/// Doze-proof local alarms (`SCHEDULE_EXACT_ALARM` + `exactAllowWhileIdle`), rescheduled after reboot by the
/// plugin's boot receiver declared in AndroidManifest.xml.
class AlarmScheduler implements Notifier {
  AlarmScheduler([FlutterLocalNotificationsPlugin? plugin]) : _p = plugin ?? FlutterLocalNotificationsPlugin();

  final FlutterLocalNotificationsPlugin _p;
  bool _ready = false;
  bool _exactAllowed = false;

  bool get exactAlarmsAllowed => _exactAllowed;

  static const _urgent = AndroidNotificationDetails(
    'curb_urgent', 'Move-your-car alerts',
    channelDescription: 'Meter expiry, street cleaning and construction alerts',
    importance: Importance.max, priority: Priority.high, category: AndroidNotificationCategory.alarm,
    icon: 'ic_stat_parking', visibility: NotificationVisibility.public,
  );
  static const _calm = AndroidNotificationDetails(
    'curb_plan', 'Parking plan reminders',
    channelDescription: 'Evening-before and multi-day reminders',
    importance: Importance.defaultImportance, priority: Priority.defaultPriority, icon: 'ic_stat_parking',
  );

  Future<void> init({void Function(String? payload)? onTap}) async {
    if (_ready) return;
    NycClock.ensureInitialized();
    await _p.initialize(
      const InitializationSettings(
        android: AndroidInitializationSettings('ic_stat_parking'),
        iOS: DarwinInitializationSettings(requestAlertPermission: false, requestBadgePermission: false, requestSoundPermission: false),
      ),
      onDidReceiveNotificationResponse: (r) => onTap?.call(r.payload),
    );
    _ready = true;
  }

  Future<void> requestPermissions() async {
    final a = _p.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    await a?.requestNotificationsPermission();
    _exactAllowed = await a?.canScheduleExactNotifications() ?? true;
    if (!_exactAllowed) {
      await a?.requestExactAlarmsPermission();
      _exactAllowed = await a?.canScheduleExactNotifications() ?? false;
    }
    await _p.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()?.requestPermissions(alert: true, sound: true, badge: true);
  }

  static int _fnv(String s) {
    var h = 0x811c9dc5;
    for (final c in s.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0xFFFFFFFF;
    }
    return h;
  }

  static int idFor(String sessionId, AlarmKind kind) => ((_fnv(sessionId) & 0x7FFFFFF0) | 0) + kind.index;

  Future<void> cancelForSession(String sessionId) async {
    for (final k in AlarmKind.values) {
      await _p.cancel(idFor(sessionId, k));
    }
  }

  /// Replace all scheduled alarms for [sessionId] with [plan].
  Future<int> schedule(String sessionId, List<PlannedAlarm> plan) async {
    await cancelForSession(sessionId);
    var n = 0;
    for (final a in plan) {
      try {
        await _p.zonedSchedule(
          idFor(sessionId, a.kind),
          a.title,
          a.body,
          NycClock.toTz(a.whenWall),
          NotificationDetails(android: a.urgent ? _urgent : _calm, iOS: DarwinNotificationDetails(interruptionLevel: a.urgent ? InterruptionLevel.timeSensitive : InterruptionLevel.active)),
          androidScheduleMode: _exactAllowed ? AndroidScheduleMode.exactAllowWhileIdle : AndroidScheduleMode.inexactAllowWhileIdle,
          uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
          payload: 'session:$sessionId:${a.kind.name}',
        );
        n++;
      } catch (e) {
        debugPrint('alarm schedule failed (${a.kind.name}): $e');
      }
    }
    return n;
  }

  static const _ongoingId = 0x1CB0;
  static const _ongoing = AndroidNotificationDetails(
    'curb_ongoing', 'Parked car status',
    channelDescription: 'Always-on reminder of when you must move your car',
    importance: Importance.low, priority: Priority.low, ongoing: true, autoCancel: false, onlyAlertOnce: true,
    icon: 'ic_stat_parking', visibility: NotificationVisibility.public,
  );

  /// Persistent "move by" notification while a parking session is active.
  Future<void> showOngoing(String title, String body) async {
    try {
      await _p.show(_ongoingId, title, body, const NotificationDetails(android: _ongoing, iOS: DarwinNotificationDetails()));
    } catch (e) {
      debugPrint('ongoing notification failed: $e');
    }
  }

  Future<void> clearOngoing() async {
    try {
      await _p.cancel(_ongoingId);
    } catch (_) {}
  }

  @override
  Future<void> showNow(String title, String body, {bool urgent = true}) => _p.show(
        DateTime.now().millisecondsSinceEpoch.remainder(0x7FFFFFF0),
        title,
        body,
        NotificationDetails(android: urgent ? _urgent : _calm, iOS: const DarwinNotificationDetails()),
      );
}
