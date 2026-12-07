import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../l10n/curb_l10n.dart';
import '../sync/nyc_open_data.dart';
import '../diagnostics/crash_log.dart';

/// What a prompt notification asks the app to do when the user taps it or one of its actions.
enum PromptKind { parkHere, endSession, plateWatch }

/// Action ids used by [PromptNotifier]; the empty / null action id is a plain tap on the body.
class PromptActions {
  PromptActions._();
  static const park = 'park';
  static const dismiss = 'dismiss';
  static const end = 'end';
  static const keep = 'keep';
}

/// Notification payload. Encoded as `curbprompt:<json>` so it can never be confused with the
/// `session:<id>:<kind>` payloads of [AlarmScheduler].
class PromptPayload {
  const PromptPayload({required this.kind, this.segmentId, this.lat, this.lng, this.sessionId});
  final PromptKind kind;
  final String? segmentId;
  final double? lat;
  final double? lng;
  final String? sessionId;

  static const _prefix = 'curbprompt:';

  String encode() => '$_prefix${jsonEncode({
        'k': kind.name,
        if (segmentId != null) 's': segmentId,
        if (lat != null) 'la': lat,
        if (lng != null) 'ln': lng,
        if (sessionId != null) 'sid': sessionId,
      })}';

  static PromptPayload? tryDecode(String? raw) {
    if (raw == null || !raw.startsWith(_prefix)) return null;
    try {
      final m = jsonDecode(raw.substring(_prefix.length));
      if (m is! Map) return null;
      final kind = PromptKind.values.where((k) => k.name == m['k']).firstOrNull;
      if (kind == null) return null;
      return PromptPayload(
        kind: kind,
        segmentId: m['s'] as String?,
        lat: (m['la'] as num?)?.toDouble(),
        lng: (m['ln'] as num?)?.toDouble(),
        sessionId: m['sid'] as String?,
      );
    } catch (e, st) {
      CrashLog.recordError('notification payload', e, st);
      return null;
    }
  }
}

/// Pure notification copy (unit-tested).
class PromptText {
  PromptText._();

  static ({String title, String body}) parkHere({
    required String street,
    required String side,
    required String verdict, // allowed | unsure | restricted | forbidden
    required String headline,
    String? moveByLabel,
    bool ambiguousSide = false,
    String? extraLine,
  }) {
    final l = CurbL10n.t;
    final b = StringBuffer(l.promptParkHereLead(CurbL10n.isolate(street), side, headline));
    if (!headline.endsWith('.')) b.write('.');
    if (moveByLabel != null) b.write(' ${l.promptMoveBy(moveByLabel)}');
    if (ambiguousSide) b.write(' ${l.promptSideUncertain}');
    if (extraLine != null && extraLine.isNotEmpty) b.write(' $extraLine');
    return (title: l.promptParkHereTitle(verdict == 'allowed' || verdict == 'restricted' || verdict == 'unsure' ? verdict : 'forbidden'), body: b.toString());
  }

  /// English text, kept for callers that compare it; the spoken/written note comes from [CurbL10n].
  static String get estimateNote => CurbL10n.t.promptEstimateNote;

  /// For an allowed curb: how hard spots on this block usually are.
  static String oddsLine(String likelihoodLabel) => CurbL10n.t.promptOdds(likelihoodLabel, estimateNote);

  /// For a restricted or forbidden curb: the best legal block nearby.
  static String nearestLegalLine({required String street, required String walkLabel, required String likelihoodLabel}) =>
      CurbL10n.t.promptNearestLegal(CurbL10n.isolate(street), walkLabel, likelihoodLabel, estimateNote);

  /// Same line for the on-wheels experience: straight-line driving distance (feet / miles) instead of minutes of walking.
  static String nearestLegalLineDriving({required String street, required String distanceText, required String likelihoodLabel}) =>
      CurbL10n.t.promptNearestLegalDrive(CurbL10n.isolate(street), distanceText, likelihoodLabel, estimateNote);

  static ({String title, String body}) parkHereNoVerdict() => (title: CurbL10n.t.promptNoVerdictTitle, body: CurbL10n.t.promptNoVerdictBody);

  static ({String title, String body}) endSession({required String street, required bool carReconnected}) => (
        title: CurbL10n.t.promptEndTitle(CurbL10n.isolate(street)),
        body: carReconnected ? CurbL10n.t.promptEndBodyReconnected : CurbL10n.t.promptEndBodyDriving,
      );

  static ({String title, String body}) newSummonses(List<OpenSummons> items) {
    final l = CurbL10n.t;
    if (items.length == 1) {
      final s = items.first;
      final due = s.amountDue > 0 ? '${l.promptAmountDue(CurbL10n.money(s.amountDue))} ' : '';
      final what = s.violation.isEmpty ? l.promptViolationDefault : s.violation.toLowerCase();
      return (title: l.promptSummonsOneTitle, body: l.promptSummonsOneBody(s.summonsNumber, what, due));
    }
    final total = items.fold<double>(0, (a, s) => a + s.amountDue);
    return (title: l.promptSummonsManyTitle(items.length), body: l.promptSummonsManyBody(CurbL10n.money(total)));
  }
}

/// Drops duplicate deliveries of the same notification tap (a cold start can deliver it both through the
/// launch details and through the response callback). Pure: the clock is injected.
class TapDeduper {
  TapDeduper({DateTime Function()? clock, this.window = const Duration(seconds: 5)}) : _clock = clock ?? DateTime.now;
  final DateTime Function() _clock;
  final Duration window;
  final Map<String, DateTime> _seen = {};

  /// True the first time a (id, action, payload) is seen inside [window].
  bool firstTime({int? id, String? actionId, String? payload}) {
    final now = _clock();
    _seen.removeWhere((_, t) => now.difference(t) > window);
    final key = '$id|$actionId|$payload';
    if (_seen.containsKey(key)) return false;
    _seen[key] = now;
    return true;
  }
}

/// Top-level so Android can invoke it when a notification action without UI is tapped while the app is
/// not running. Dismiss needs no work; registering it keeps the plugin from reporting a missing callback.
@pragma('vm:entry-point')
void curbNotificationBackgroundHandler(NotificationResponse response) {}

/// Posts the automation notifications on their own channels (separate from [AlarmScheduler]'s alarms,
/// so a user can mute "Park here?" prompts without silencing meter and street-cleaning alerts).
///
/// It deliberately does NOT call `initialize`: the plugin is a process-wide singleton initialised once by
/// [AlarmScheduler.init] (main isolate) or by [initForBackground] (WorkManager isolate).
class PromptNotifier {
  PromptNotifier([FlutterLocalNotificationsPlugin? plugin]) : _p = plugin ?? FlutterLocalNotificationsPlugin();
  final FlutterLocalNotificationsPlugin _p;

  static const parkPromptId = 0x1CB1;
  static const endPromptId = 0x1CB2;
  static const plateWatchId = 0x1CB3;

  static const _promptChannel = AndroidNotificationDetails(
    'curb_prompt', 'Park here? prompts',
    channelDescription: 'Asks whether you just parked, or whether to end your parking session. Never starts anything without your tap.',
    importance: Importance.high, priority: Priority.high, icon: 'ic_stat_parking', autoCancel: true, timeoutAfter: 20 * 60 * 1000,
    // Private: street and curb side stay off the lock screen (Android shows a generic "contents hidden" line).
    visibility: NotificationVisibility.private,
  );
  static const _plateChannel = AndroidNotificationDetails(
    'curb_plate_watch', 'New ticket watch',
    channelDescription: 'Checked about every 12 hours when you turn on the plate watch. Timing is not guaranteed.',
    importance: Importance.defaultImportance, priority: Priority.defaultPriority, icon: 'ic_stat_parking',
    visibility: NotificationVisibility.private,
  );

  /// False only when Android reports notifications as blocked. Unknown (not Android, plugin error) counts as allowed.
  Future<bool> notificationsAllowed() async {
    try {
      return await _p.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.areNotificationsEnabled() ?? true;
    } catch (e, st) {
      CrashLog.recordError('notification permission check', e, st);
      return true;
    }
  }

  /// Initialise the plugin inside a background isolate (no tap routing there).
  Future<void> initForBackground() => _p.initialize(
        const InitializationSettings(android: AndroidInitializationSettings('ic_stat_parking')),
      );

  Future<void> showParkPrompt({required String title, required String body, required PromptPayload payload}) async {
    try {
      await _p.show(
        parkPromptId, title, body,
        NotificationDetails(
          android: AndroidNotificationDetails(
            _promptChannel.channelId, _promptChannel.channelName,
            channelDescription: _promptChannel.channelDescription,
            importance: _promptChannel.importance, priority: _promptChannel.priority, icon: _promptChannel.icon,
            autoCancel: true, timeoutAfter: _promptChannel.timeoutAfter, visibility: _promptChannel.visibility,
            styleInformation: BigTextStyleInformation(body),
            actions: const [
              AndroidNotificationAction(PromptActions.park, 'Park here', showsUserInterface: true, cancelNotification: true),
              AndroidNotificationAction(PromptActions.dismiss, 'Dismiss', cancelNotification: true),
            ],
          ),
        ),
        payload: payload.encode(),
      );
    } catch (e, st) {
      CrashLog.recordError('park prompt', e, st);
      debugPrint('park prompt failed: $e');
    }
  }

  Future<void> showEndSessionPrompt({required String title, required String body, required PromptPayload payload}) async {
    try {
      await _p.show(
        endPromptId, title, body,
        NotificationDetails(
          android: AndroidNotificationDetails(
            _promptChannel.channelId, _promptChannel.channelName,
            channelDescription: _promptChannel.channelDescription,
            importance: _promptChannel.importance, priority: _promptChannel.priority, icon: _promptChannel.icon,
            autoCancel: true, timeoutAfter: 10 * 60 * 1000, visibility: _promptChannel.visibility,
            styleInformation: BigTextStyleInformation(body),
            actions: const [
              AndroidNotificationAction(PromptActions.end, 'End session', showsUserInterface: true, cancelNotification: true),
              AndroidNotificationAction(PromptActions.keep, 'Keep parked', cancelNotification: true),
            ],
          ),
        ),
        payload: payload.encode(),
      );
    } catch (e, st) {
      CrashLog.recordError('end prompt', e, st);
      debugPrint('end prompt failed: $e');
    }
  }

  Future<void> showPlateWatch({required String title, required String body}) async {
    try {
      await _p.show(
        plateWatchId, title, body,
        NotificationDetails(
          android: AndroidNotificationDetails(
            _plateChannel.channelId, _plateChannel.channelName,
            channelDescription: _plateChannel.channelDescription,
            importance: _plateChannel.importance, priority: _plateChannel.priority, icon: _plateChannel.icon,
            visibility: _plateChannel.visibility,
            styleInformation: BigTextStyleInformation(body),
          ),
        ),
        payload: const PromptPayload(kind: PromptKind.plateWatch).encode(),
      );
    } catch (e, st) {
      CrashLog.recordError('plate watch notification', e, st);
      debugPrint('plate watch notification failed: $e');
    }
  }

  Future<void> cancelPrompts() async {
    try {
      await _p.cancel(parkPromptId);
      await _p.cancel(endPromptId);
    } catch (e, st) {
      CrashLog.recordError('cancel prompts', e, st);
    }
  }

  Future<void> cancelEndPrompt() async {
    try {
      await _p.cancel(endPromptId);
    } catch (e, st) {
      CrashLog.recordError('cancel end prompt', e, st);
    }
  }

  Future<void> cancelParkPrompt() async {
    try {
      await _p.cancel(parkPromptId);
    } catch (e, st) {
      CrashLog.recordError('cancel park prompt', e, st);
    }
  }
}
