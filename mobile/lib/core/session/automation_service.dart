import '../settings/display_format.dart';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../diagnostics/crash_log.dart';
import '../location/activity_recognition_service.dart';
import '../location/bluetooth_auto_pin_service.dart';
import '../location/parking_detector.dart';
import '../location/speed_feed.dart';
import '../engine/destination_ranker.dart';
import '../engine/rule_evaluator.dart';
import '../models/curb_models.dart';
import '../models/override_state.dart';
import '../notifications/prompt_notifier.dart';
import '../sync/plate_watch.dart';
import 'discovery_controller.dart';
import 'experience_mode.dart';
import 'session_controller.dart';

/// Routes notification taps that arrive before the [AutomationService] exists (cold start from a
/// notification action). `main.dart` passes [PromptRouter.onResponse] to `AlarmScheduler.init`.
class PromptRouter {
  PromptRouter._();
  static AutomationService? _target;
  static final List<NotificationResponse> _early = [];

  static void onResponse(NotificationResponse r) {
    final t = _target;
    if (t == null) {
      if (_early.length < 5) _early.add(r);
    } else {
      unawaited(t.handleResponse(r));
    }
  }

  /// Called when [s] is disposed: a late tap must not be routed to a dead service.
  static void unbind(AutomationService s) {
    if (identical(_target, s)) _target = null;
  }

  /// True when a service is bound (tests).
  @visibleForTesting
  static bool get isBound => _target != null;

  static void bind(AutomationService s) {
    _target = s;
    final pending = List.of(_early);
    _early.clear();
    for (final r in pending) {
      unawaited(s.handleResponse(r));
    }
  }
}

/// Opt-in automation glue (R3 motion parking detection, R4 "Park here?" prompts, R10 plate watch).
/// Decisions live in [ParkingDetector] and [PlateWatchDiff]; this class only wires platform pieces to them.
///
/// Privacy: activity transitions and locations stay on the device. The only network call is the plate
/// lookup to data.cityofnewyork.us, and only with both the plate-lookup consent and the plate-watch switch on.
class AutomationService extends ChangeNotifier {
  AutomationService(
    this.c, {
    ActivityRecognitionService? activity,
    PromptNotifier? notifier,
    PlateWatchScheduler? plateScheduler,
    FlutterLocalNotificationsPlugin? plugin,
    SpeedFeed? speedFeed,
  })  : activity = activity ?? ActivityRecognitionService(),
        notifier = notifier ?? PromptNotifier(),
        plateScheduler = plateScheduler ?? PlateWatchScheduler(),
        _plugin = plugin ?? FlutterLocalNotificationsPlugin() {
    _speed = (speedFeed ?? SpeedFeed())..onSpeed = _onSpeed;
  }

  final SessionController c;
  final ActivityRecognitionService activity;
  final PromptNotifier notifier;
  final PlateWatchScheduler plateScheduler;
  final FlutterLocalNotificationsPlugin _plugin;

  static const motionKey = 'motion_parking';
  static const minStopKey = 'motion_min_stop_min';
  static const allowedMinStop = [1, 2, 5];
  List<int> get allowedMinStopOptions => allowedMinStop;

  bool motionEnabled = false;
  bool plateWatchEnabled = false;
  int minStopMinutes = 2;
  String note = '';

  /// Short-lived GPS speed feed: on only while a prompt candidate / end-offer is pending (see [_syncSpeedFeed]).
  late final SpeedFeed _speed;
  bool get speedFeedRunning => _speed.running;

  late ParkingDetector _detector = _newDetector();
  StreamSubscription<ActivityTransition>? _sub;
  Timer? _timer;
  String? _lastSessionId;
  bool _disposed = false;
  bool _pumping = false;

  ParkingDetector _newDetector() =>
      ParkingDetector(config: ParkingDetectorConfig(minStop: Duration(minutes: minStopMinutes)));

  // ----------------------------------------------------------------------------------------------
  // Lifecycle
  // ----------------------------------------------------------------------------------------------

  Future<void> init() async {
    motionEnabled = (await c.db.getSetting(motionKey)) == '1';
    plateWatchEnabled = (await c.db.getSetting(plateWatchSettingKey)) == '1';
    final m = int.tryParse(await c.db.getSetting(minStopKey) ?? '');
    if (m != null && allowedMinStop.contains(m)) minStopMinutes = m;
    _detector = _newDetector();
    c.addListener(_syncSession);
    _syncSession();
    PromptRouter.bind(this);

    if (motionEnabled) {
      // Permission may have been revoked in system settings: fall back to off instead of failing silently.
      if (await activity.hasPermission()) {
        await _startMotion();
      } else {
        motionEnabled = false;
        await c.db.setSetting(motionKey, '0');
        note = 'Motion parking detection was turned off because the Activity recognition permission is not granted.';
      }
    }
    if (plateWatchEnabled) {
      if (c.plateLookupConsent) {
        await plateScheduler.enable(); // re-assert the schedule (update policy keeps timing)
      } else {
        plateWatchEnabled = false;
        await c.db.setSetting(plateWatchSettingKey, '0');
        await plateScheduler.disable();
      }
    }

    // Cold start from a notification action (app was not running).
    try {
      final d = await _plugin.getNotificationAppLaunchDetails();
      final r = d?.notificationResponse;
      if (d != null && d.didNotificationLaunchApp && r != null) unawaited(handleResponse(r));
    } catch (e, st) {
      CrashLog.recordError('notification launch details', e, st); // not fatal: the user can still open the app normally
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    PromptRouter.unbind(this);
    _timer?.cancel();
    _sub?.cancel();
    unawaited(_speed.dispose());
    unawaited(activity.dispose()); // closes the events stream and clears the native method-call handler
    c.removeListener(_syncSession);
    super.dispose();
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  // ----------------------------------------------------------------------------------------------
  // Settings (each switch is opt-in, default off)
  // ----------------------------------------------------------------------------------------------

  Future<void> setMotionEnabled(bool v) async {
    if (v == motionEnabled) return;
    if (v) {
      if (!await activity.isSupported()) {
        note = 'Activity recognition is not available on this phone (it needs Google Play services).';
        _safeNotify();
        return;
      }
      if (!await activity.ensurePermission()) {
        note = 'Permission denied. Motion detection needs "Physical activity" access; you can allow it in Android settings.';
        _safeNotify();
        return;
      }
      if (!await _startMotion()) {
        note = 'Could not start activity recognition on this phone.';
        _safeNotify();
        return;
      }
      motionEnabled = true;
      note = 'Motion parking detection is on.';
      if (!await _notificationsAllowed()) {
        // Without this the switch looks on but every prompt is silently dropped by Android.
        note = 'Motion parking detection is on, but notifications are blocked for CurbWatch, so "Park here?" prompts cannot appear. Allow notifications in Android settings.';
      }
    } else {
      motionEnabled = false;
      await _stopMotion();
      await notifier.cancelPrompts();
      note = 'Motion parking detection is off.';
    }
    await c.db.setSetting(motionKey, motionEnabled ? '1' : '0');
    _safeNotify();
  }

  /// False only when Android reports notifications as blocked (Android 13+ runtime permission or the app switch).
  Future<bool> _notificationsAllowed() async {
    try {
      return await _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.areNotificationsEnabled() ?? true;
    } catch (e, st) {
      CrashLog.recordError('notification permission check', e, st);
      return true;
    }
  }

  Future<void> setMinStopMinutes(int m) async {
    if (!allowedMinStop.contains(m)) return;
    minStopMinutes = m;
    await c.db.setSetting(minStopKey, '$m');
    _detector = _newDetector();
    _syncSession(force: true);
    _safeNotify();
  }

  Future<void> setPlateWatchEnabled(bool v) async {
    if (v == plateWatchEnabled) return;
    if (v) {
      if (!c.plateLookupConsent) {
        note = 'Turn on plate lookups first (Ticket vault > Check my plate) and give consent.';
        _safeNotify();
        return;
      }
      if (!c.profile.hasPlate) {
        note = 'Lock your vehicle profile with a license plate first.';
        _safeNotify();
        return;
      }
      if (!await plateScheduler.enable()) {
        note = 'Could not schedule the background check on this device.';
        _safeNotify();
        return;
      }
      plateWatchEnabled = true;
      // New baseline: tickets that already exist will not trigger notifications.
      await c.db.setSetting(plateWatchSeenKey, '');
      note = 'Plate watch is on. The first check records your current tickets silently.';
    } else {
      plateWatchEnabled = false;
      await plateScheduler.disable();
      note = 'Plate watch is off.';
    }
    await c.db.setSetting(plateWatchSettingKey, plateWatchEnabled ? '1' : '0');
    _safeNotify();
  }

  Future<bool> _startMotion() async {
    final ok = await activity.start();
    if (!ok) return false;
    _sub ??= activity.events.listen((t) {
      _detector.onActivity(t);
      unawaited(_pump());
    });
    await activity.attachAndDrain(); // replay events queued while Flutter was not running
    await _pump();
    return true;
  }

  Future<void> _stopMotion() async {
    await activity.stop();
    await _sub?.cancel();
    _sub = null;
    _timer?.cancel();
    _detector = _newDetector();
    _syncSession(force: true);
    _syncSpeedFeed();
  }

  // ----------------------------------------------------------------------------------------------
  // Inputs from the rest of the app
  // ----------------------------------------------------------------------------------------------

  /// Android Auto / car-surface connection change from [AutomotiveBridge].
  Future<void> onCarConnection(bool connected) async {
    if (!motionEnabled) return;
    double? lat, lng, acc;
    if (!connected) {
      final fix = await c.fusion.gps.currentFix(); // the phone is still at the car when the cable comes out
      lat = fix?.lat;
      lng = fix?.lng;
      acc = fix?.accuracyM;
    }
    _detector.onCarConnection(connected: connected, at: DateTime.now().toUtc(), lat: lat, lng: lng, accuracyM: acc);
    await _pump();
  }

  /// Car-stereo Bluetooth event. A disconnect is already handled by the existing auto-pin, whose
  /// session suppresses a duplicate motion prompt; a reconnect arms the "end session?" offer.
  void onBluetoothEvent(BtEvent e) {
    if (!motionEnabled || e.type != BtEventType.connected) return;
    _detector.onCarConnection(connected: true, at: e.at);
    unawaited(_pump());
  }

  void _syncSession({bool force = false}) {
    final s = c.session;
    if (!force && s?.id == _lastSessionId) return;
    _lastSessionId = s?.id;
    _detector.setActiveSession(s == null ? null : ActiveSessionRef(id: s.id, lat: s.lat, lng: s.lng));
    if (s == null) {
      unawaited(notifier.cancelEndPrompt());
    } else {
      unawaited(notifier.cancelParkPrompt());
    }
    _syncSpeedFeed();
  }

  /// A speed sample from the feed. Moving fast again cancels a pending candidate; the detector decides.
  void _onSpeed(double mps) {
    if (_disposed || !motionEnabled) return;
    _detector.onSpeed(mps, DateTime.now().toUtc());
    unawaited(_pump());
  }

  /// Cheap, battery-conscious speed input (closes limitation L23): GPS speed runs ONLY while the detector has a
  /// pending decision (a parking candidate waiting out its stop window, or an end-of-session offer) and motion
  /// detection is on. It stops the moment the decision is made, and never runs when the opt-in is off.
  void _syncSpeedFeed() {
    final want = !_disposed && motionEnabled && (_detector.hasCandidate || _detector.hasPendingEndOffer);
    if (want) {
      _speed.start();
    } else {
      unawaited(_speed.stop());
    }
  }

  // ----------------------------------------------------------------------------------------------
  // Detector pump
  // ----------------------------------------------------------------------------------------------

  Future<void> _pump() async {
    if (_pumping || _disposed || !motionEnabled) return;
    _pumping = true;
    try {
      ({double lat, double lng})? cur;
      if (_detector.needsLocationCheck) {
        final f = await c.fusion.gps.currentFix();
        if (f != null) cur = (lat: f.lat, lng: f.lng);
      }
      for (final o in _detector.tick(current: cur)) {
        switch (o) {
          case PossibleParking():
            await _postParkPrompt(o);
          case OfferEndSession():
            await _postEndPrompt(o);
        }
      }
    } catch (e, st) {
      CrashLog.recordError('automation pump', e, st);
      debugPrint('automation pump failed: $e');
    } finally {
      _pumping = false;
      _rearm();
    }
  }

  void _rearm() {
    _syncSpeedFeed();
    _timer?.cancel();
    if (_disposed || !motionEnabled) return;
    final d = _detector.nextDeadline;
    if (d == null) return;
    var wait = d.difference(DateTime.now());
    if (wait < const Duration(seconds: 1)) wait = const Duration(seconds: 1);
    _timer = Timer(wait, () => unawaited(_pump()));
  }

  /// "Park here?" for a position read in the foreground (a cue that was recorded earlier without one). Never starts a session.
  Future<void> promptParkHereAt({required double lat, required double lng, required double accuracyM, required DateTime at}) =>
      _postParkPrompt(PossibleParking(signal: ParkingSignal.motion, at: at, lat: lat, lng: lng, accuracyM: accuracyM, fixAgeMs: 0));

  /// Evaluate the spot with the same engine path the map uses, then ask. Never starts a session itself.
  Future<void> _postParkPrompt(PossibleParking p) async {
    var lat = p.lat, lng = p.lng, acc = p.accuracyM;
    if (lat == null || lng == null || p.isCoarseOrStale) {
      // No captured location, or one older than 60 s / coarser than 50 m (it can be far from the car).
      final f = await c.fusion.gps.currentFix();
      if (f != null) {
        lat = f.lat;
        lng = f.lng;
        acc = f.accuracyM;
      } else if (lat == null || lng == null) {
        // No position and no foreground fix (the app is not on screen and holds no background location): remember only
        // WHEN driving ended. The position is read when the user next opens the app, then this same prompt is shown.
        await c.deferCarStop(p.at);
        return;
      }
    }
    final fix = await c.fusion.resolve(lat: lat, lng: lng, accuracyM: acc);
    final seg = fix?.segment;
    if (fix == null || seg == null) return; // outside the loaded pack: no verdict, no prompt
    if (c.session?.segmentId == seg.segmentId) return; // already parked on this curb
    final v = await c.evaluateSegment(seg, pinLat: fix.lat, pinLng: fix.lng);
    final mb = v.moveBy;
    final extra = await _likelihoodLine(seg, v, fix.lat, fix.lng);
    final t = PromptText.parkHere(
      street: seg.displayName,
      side: seg.sideName,
      verdict: v.verdict.name,
      headline: v.headline,
      moveByLabel: mb == null ? null : _hm(mb),
      ambiguousSide: fix.ambiguous,
      extraLine: extra,
    );
    await notifier.showParkPrompt(
      title: t.title,
      body: t.body,
      payload: PromptPayload(kind: PromptKind.parkHere, segmentId: seg.segmentId, lat: fix.lat, lng: fix.lng),
    );
  }

  /// Spot-odds wording for the prompt. Always "right now" (`NycClock.nowWall()`), never the user's arrival chooser.
  /// Allowed curb: odds on this block. Restricted or forbidden: the best legal block within 300 m.
  /// Best effort; any failure just omits the line.
  Future<String?> _likelihoodLine(CurbSegment seg, CurbVerdict v, double lat, double lng) async {
    try {
      final now = NycClock.nowWall();
      final svc = DiscoveryService(c);
      if (v.verdict == Verdict.allowed) {
        final e = await svc.estimate(seg, now, knownNow: v);
        return PromptText.oddsLine(e.likelihood.label.text);
      }
      final near = await c.db.segmentsNear(lat, lng, radiusM: 300, limit: 15);
      final est = await svc.estimatorFor(now);
      final cands = <DestinationCandidate>[];
      for (final n in near) {
        if (n.segment.segmentId == seg.segmentId) continue;
        final e = await est(n.segment, now);
        if (e.verdict.verdict != Verdict.allowed) continue;
        cands.add(DestinationCandidate(
          segment: n.segment,
          verdict: e.verdict,
          likelihood: e.likelihood,
          walk: WalkEstimate.fromStraightLineM(n.distanceM, metersPerMinute: c.settings.value.walkMetersPerMinute),
          straightLineM: n.distanceM,
        ));
      }
      if (cands.isEmpty) return null;
      final best = DestinationRanker.rank(cands).first;
      // Ranking above still uses the walk estimate; only the wording follows the experience mode (no walking text on wheels).
      if (!c.experience.walkingAllowed) {
        return PromptText.nearestLegalLineDriving(
            street: best.segment.displayName, distanceText: DriveText.distance(best.straightLineM), likelihoodLabel: best.likelihood.label.text);
      }
      return PromptText.nearestLegalLine(street: best.segment.displayName, walkLabel: best.walk.label, likelihoodLabel: best.likelihood.label.text);
    } catch (e, st) {
      unawaited(CrashLog.record('park prompt', 'likelihood line failed: $e', st));
      return null;
    }
  }

  Future<void> _postEndPrompt(OfferEndSession o) async {
    final s = c.session;
    if (s == null || s.id != o.sessionId) return;
    final t = PromptText.endSession(street: c.sessionSegment?.displayName ?? 'your spot', carReconnected: o.reason == EndOfferReason.carReconnected);
    await notifier.showEndSessionPrompt(title: t.title, body: t.body, payload: PromptPayload(kind: PromptKind.endSession, sessionId: s.id));
  }

  static String _hm(DateTime t) => DisplayFormat.clock(t);

  // ----------------------------------------------------------------------------------------------
  // Notification responses
  // ----------------------------------------------------------------------------------------------

  /// Only the explicit action buttons change state. A plain tap on the notification body just opens the app.
  Future<void> handleResponse(NotificationResponse r) {
    final p = PromptPayload.tryDecode(r.payload);
    if (p == null) return Future.value();
    if (!_taps.firstTime(id: r.id, actionId: r.actionId, payload: r.payload)) return Future.value(); // duplicate cold-start delivery
    // Serialise: two taps can never run parkHere / endSession concurrently.
    final run = _tapChain.then((_) => _handle(r, p)).catchError((Object e, StackTrace st) {
      unawaited(CrashLog.record('prompt tap', '$e', st));
    });
    _tapChain = run;
    return run;
  }

  final TapDeduper _taps = TapDeduper();
  Future<void> _tapChain = Future.value();

  Future<void> _handle(NotificationResponse r, PromptPayload p) async {
    switch (p.kind) {
      case PromptKind.parkHere:
        if (r.actionId != PromptActions.park) return;
        await _parkFromPrompt(p);
      case PromptKind.endSession:
        if (r.actionId != PromptActions.end) return;
        final s = c.session;
        if (s != null && s.id == p.sessionId) await c.endSession();
      case PromptKind.plateWatch:
        return;
    }
  }

  Future<void> _parkFromPrompt(PromptPayload p) async {
    try {
      final sid = p.segmentId, la = p.lat, ln = p.lng;
      if (sid != null && la != null && ln != null) {
        if (c.session?.segmentId == sid) return; // already parked here
        await c.parkHere(sid, lat: la, lng: ln, source: SessionSource.motion);
      } else {
        await c.parkAtCurrentLocation(source: SessionSource.motion);
      }
    } catch (e) {
      c.statusMessage = 'Could not start parking from the notification: $e';
      _safeNotify();
    }
  }
}
