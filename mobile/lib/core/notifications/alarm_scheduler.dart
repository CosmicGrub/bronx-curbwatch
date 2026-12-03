import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../engine/rule_evaluator.dart';
import '../models/curb_models.dart';
import '../models/override_state.dart';
import '../diagnostics/crash_log.dart';
import '../l10n/curb_l10n.dart';
import '../settings/display_format.dart';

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
    final l = CurbL10n.t;
    void add(AlarmKind k, int daysBefore, String title) {
      final when = due.subtract(Duration(days: daysBefore)).add(const Duration(hours: 9));
      if (when.isAfter(wallNow.add(const Duration(seconds: 5)))) {
        out.add(PlannedAlarm(
          kind: k,
          whenWall: when,
          title: title,
          body: l.alarmTicketBody(summons, '${due.month}/${due.day}'),
          urgent: daysBefore <= 3,
        ));
      }
    }
    add(AlarmKind.ticketDue14, 14, l.alarmTicketDueTitle(14));
    add(AlarmKind.ticketDue3, 3, l.alarmTicketDueTitle(3));
    add(AlarmKind.ticketDue1, 1, l.alarmTicketDueTitle(1));
    return out;
  }

  /// Reminders for a scheduled dispute hearing (evening before at 7 PM, morning of at 7 AM).
  static List<PlannedAlarm> planHearing({required String summons, required DateTime hearingWall, required DateTime wallNow}) {
    final out = <PlannedAlarm>[];
    final l = CurbL10n.t;
    void add(AlarmKind k, DateTime when, String title) {
      if (when.isAfter(wallNow.add(const Duration(seconds: 5)))) {
        out.add(PlannedAlarm(kind: k, whenWall: when, title: title, body: l.alarmHearingBody(summons), urgent: true));
      }
    }
    final day = DateTime.utc(hearingWall.year, hearingWall.month, hearingWall.day);
    add(AlarmKind.hearingEve, day.subtract(const Duration(days: 1)).add(const Duration(hours: 19)), l.alarmHearingEveTitle);
    add(AlarmKind.hearingMorning, day.add(const Duration(hours: 7)), l.alarmHearingMorningTitle);
    return out;
  }

  static String _dur(int m) => m % 60 == 0 ? CurbL10n.t.durationHours(m ~/ 60) : CurbL10n.t.durationMinutes(m);

  static String _hm(DateTime t) => DisplayFormat.clock(t);

  static List<PlannedAlarm> plan({
    required ParkingSession session,
    required CurbVerdict verdict,
    required List<ConstructionPermit> permits,
    required DateTime wallNow,
    String? streetName,
    int leadMin = 60,
    int finalMin = 15,
    int meterLeadMin = 15,
  }) {
    final out = <PlannedAlarm>[];
    final l = CurbL10n.t;
    final has = streetName == null ? 'no' : 'yes';
    final street = streetName ?? '';
    final where = streetName ?? l.yourCar;
    void add(AlarmKind k, DateTime when, String title, String body, {bool urgent = true}) {
      if (when.isAfter(wallNow.add(const Duration(seconds: 5)))) out.add(PlannedAlarm(kind: k, whenWall: when, title: title, body: body, urgent: urgent));
    }

    // Meter: armed from a scanned receipt / ParkNYC session.
    if (session.paidUntil != null) {
      final exp = NycClock.toWall(session.paidUntil!);
      add(AlarmKind.meterWarn15, exp.subtract(Duration(minutes: meterLeadMin)), l.alarmMeterWarnTitle('$meterLeadMin'), l.alarmMeterWarnBody(has, street, _hm(exp)));
      add(AlarmKind.meterWarn5, exp.subtract(const Duration(minutes: 5)), l.alarmMeter5Title, l.alarmMeter5Body(_hm(exp)));
      add(AlarmKind.meterExpired, exp.add(const Duration(minutes: RuleEvaluator.graceMinutes - 1)), l.alarmMeterExpiredTitle,
          l.alarmMeterExpiredBody(_hm(exp.add(const Duration(minutes: RuleEvaluator.graceMinutes)))));
    }

    // Restriction start (ASP, No Parking, truck ban, commercial cap, stadium...)
    final moveBy = verdict.moveBy;
    if (moveBy != null) {
      final label = verdict.governing?.title ?? l.restrictionDefault;
      final eve = DateTime.utc(moveBy.year, moveBy.month, moveBy.day, 19).subtract(const Duration(days: 1));
      if (moveBy.difference(wallNow) > const Duration(hours: 14) && moveBy.hour < 12) {
        add(AlarmKind.moveEveningBefore, eve, l.alarmMoveEveningTitle(_hm(moveBy)), l.alarmMoveEveningBody(has, label, street), urgent: false);
      }
      add(AlarmKind.moveWarn60, moveBy.subtract(Duration(minutes: leadMin)), l.alarmMoveWarn60Title(has, street, _dur(leadMin)), l.alarmRestrictionStartsBody(label, _hm(moveBy)));
      add(AlarmKind.moveWarn15, moveBy.subtract(Duration(minutes: finalMin)), l.alarmMoveWarn15Title('$finalMin'), l.alarmRestrictionStartsBody(label, _hm(moveBy)));
      add(AlarmKind.moveNow, moveBy, l.alarmMoveNowTitle, l.alarmMoveNowBody(label, _hm(moveBy.add(const Duration(minutes: RuleEvaluator.graceMinutes)))));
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
      add(AlarmKind.permitNightBefore, night, l.alarmPermitNightTitle(p.street ?? where),
          l.alarmPermitNightBody(p.purpose ?? l.permitPurposeDefault, _hm(p.start)));
      add(AlarmKind.permitWarn60, p.start.subtract(const Duration(hours: 1)), l.alarmPermitWarn60Title, l.alarmPermitWarn60Body(has, street, _hm(p.start)));
    }

    // 7-day guard.
    final since = NycClock.toWall(session.startedAt);
    add(AlarmKind.abandonedDay6, DateTime.utc(since.year, since.month, since.day, 9).add(const Duration(days: 6)),
        l.alarmDay6Title, l.alarmDay6Body(has, street), urgent: false);
    add(AlarmKind.abandonedFinal, since.add(const Duration(days: 7)).subtract(const Duration(hours: 3)),
        l.alarmFinalTitle, l.alarmFinalBody(has, street));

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
  /// [exactProbe] is a test seam for "may this app schedule exact alarms right now?" (null = ask the Android plugin).
  AlarmScheduler([FlutterLocalNotificationsPlugin? plugin, @visibleForTesting Future<bool?> Function()? exactProbe])
      : _p = plugin ?? FlutterLocalNotificationsPlugin(),
        _exactProbe = exactProbe;

  final FlutterLocalNotificationsPlugin _p;
  final Future<bool?> Function()? _exactProbe;
  bool _ready = false;
  bool _exactAllowed = false;

  bool get exactAlarmsAllowed => _exactAllowed;

  /// Optional quiet-hours hook: when it returns true, NON-urgent immediate notifications are skipped.
  /// Urgent ones never consult it. Set by the settings layer; null (the default) means never suppress.
  bool Function()? calmSuppressor;

  static const _urgent = AndroidNotificationDetails(
    'curb_urgent', 'Move-your-car alerts',
    channelDescription: 'Meter expiry, street cleaning and construction alerts',
    importance: Importance.max, priority: Priority.high, category: AndroidNotificationCategory.alarm,
    icon: 'ic_stat_parking',
    // Private: street and times stay off the lock screen (Android shows a generic "contents hidden" line).
    visibility: NotificationVisibility.private,
  );
  static const _calm = AndroidNotificationDetails(
    'curb_plan', 'Parking plan reminders',
    channelDescription: 'Evening-before and multi-day reminders',
    importance: Importance.defaultImportance, priority: Priority.defaultPriority, icon: 'ic_stat_parking',
    visibility: NotificationVisibility.private,
  );

  Future<void> init({
    void Function(String? payload)? onTap,
    void Function(NotificationResponse response)? onResponse,
    void Function(NotificationResponse response)? onBackgroundResponse,
  }) async {
    if (_ready) return;
    NycClock.ensureInitialized();
    await _p.initialize(
      const InitializationSettings(
        android: AndroidInitializationSettings('ic_stat_parking'),
        iOS: DarwinInitializationSettings(requestAlertPermission: false, requestBadgePermission: false, requestSoundPermission: false),
      ),
      onDidReceiveNotificationResponse: (r) {
        onTap?.call(r.payload);
        onResponse?.call(r);
      },
      onDidReceiveBackgroundNotificationResponse: onBackgroundResponse,
    );
    _ready = true;
  }

  /// Asks for the notification permission and (when [askExact]) sends the user to the "Alarms & reminders" screen if
  /// exact alarms are off. That screen is a full system settings page, so callers must not open it on every launch:
  /// the start-up path asks once (see app_bootstrap_native.dart) and Settings asks whenever the user taps the button.
  Future<void> requestPermissions({bool askExact = true}) async {
    final a = _p.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    await a?.requestNotificationsPermission();
    _exactAllowed = await _canExactNow() ?? true;
    if (!_exactAllowed && askExact) {
      await a?.requestExactAlarmsPermission();
      _exactAllowed = await _canExactNow() ?? false;
    }
    await _p.resolvePlatformSpecificImplementation<IOSFlutterLocalNotificationsPlugin>()?.requestPermissions(alert: true, sound: true, badge: true);
  }

  Future<bool?> _canExactNow() async {
    final probe = _exactProbe;
    if (probe != null) return probe();
    return _p.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.canScheduleExactNotifications();
  }

  /// The permission can be granted (Settings screen opened by [requestPermissions] returns immediately) or revoked at any
  /// time, so it is re-read whenever alarms are scheduled instead of trusting the value from start-up.
  Future<void> _refreshExact() async {
    try {
      final v = await _canExactNow();
      if (v != null) _exactAllowed = v;
    } catch (e, st) {
      CrashLog.recordError('exact alarm check', e, st); // keep the last known value
    }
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

  /// Cancel every scheduled and shown notification (used by "Delete all my data").
  Future<void> cancelAll() => _p.cancelAll();

  /// Replace all scheduled alarms for [sessionId] with [plan].
  Future<int> schedule(String sessionId, List<PlannedAlarm> plan) async {
    await cancelForSession(sessionId);
    await _refreshExact();
    var n = 0;
    for (final a in plan) {
      Future<void> go(bool exact) => _p.zonedSchedule(
            idFor(sessionId, a.kind),
            a.title,
            a.body,
            NycClock.toTz(a.whenWall),
            NotificationDetails(android: a.urgent ? _urgent : _calm, iOS: DarwinNotificationDetails(interruptionLevel: a.urgent ? InterruptionLevel.timeSensitive : InterruptionLevel.active)),
            androidScheduleMode: exact ? AndroidScheduleMode.exactAllowWhileIdle : AndroidScheduleMode.inexactAllowWhileIdle,
            uiLocalNotificationDateInterpretation: UILocalNotificationDateInterpretation.absoluteTime,
            payload: 'session:$sessionId:${a.kind.name}',
          );
      try {
        try {
          await go(_exactAllowed);
        } on PlatformException catch (e) {
          // Exact alarms were revoked between the check and the call: a late alert beats a lost one.
          if (!_exactAllowed || e.code != 'exact_alarms_not_permitted') rethrow;
          _exactAllowed = false;
          await go(false);
        }
        n++;
      } catch (e, st) {
        CrashLog.recordError('alarm schedule ${a.kind.name}', e, st);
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
    icon: 'ic_stat_parking', visibility: NotificationVisibility.private,
  );

  /// Persistent "move by" notification while a parking session is active.
  Future<void> showOngoing(String title, String body) async {
    try {
      await _p.show(_ongoingId, title, body, const NotificationDetails(android: _ongoing, iOS: DarwinNotificationDetails()));
    } catch (e, st) {
      CrashLog.recordError('ongoing notification', e, st);
      debugPrint('ongoing notification failed: $e');
    }
  }

  Future<void> clearOngoing() async {
    try {
      await _p.cancel(_ongoingId);
    } catch (e, st) {
      CrashLog.recordError('clear ongoing notification', e, st);
    }
  }

  @override
  Future<void> showNow(String title, String body, {bool urgent = true}) async {
    if (!urgent && (calmSuppressor?.call() ?? false)) return;
    await _p.show(
        DateTime.now().millisecondsSinceEpoch.remainder(0x7FFFFFF0),
        title,
        body,
        NotificationDetails(android: urgent ? _urgent : _calm, iOS: const DarwinNotificationDetails()),
      );
  }
}
