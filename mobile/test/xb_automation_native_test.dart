// Team X-B regression tests: detector polling, native map parsing, exact alarms, router lifetime, plate-watch
// notification gating, and session mutation ordering (the parts of the audit that can be proven without a device).

import 'package:bronx_curbwatch/core/location/activity_recognition_service.dart';
import 'package:bronx_curbwatch/core/location/bluetooth_auto_pin_service.dart';
import 'package:bronx_curbwatch/core/location/foreground_gate.dart';
import 'package:bronx_curbwatch/core/location/parking_detector.dart';
import 'package:bronx_curbwatch/core/location/positioning_fusion_engine.dart';
import 'package:bronx_curbwatch/core/automotive/automotive_bridge.dart';
import 'package:bronx_curbwatch/core/location/meter_drift_guard.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/settings/app_settings.dart';
import 'package:bronx_curbwatch/core/models/override_state.dart';
import 'package:bronx_curbwatch/core/storage/device_profile_repository.dart';
import 'package:bronx_curbwatch/core/sync/curbwatch_api.dart';
import 'package:bronx_curbwatch/core/notifications/alarm_scheduler.dart';
import 'package:bronx_curbwatch/core/session/automation_service.dart';
import 'package:bronx_curbwatch/core/session/session_controller.dart';
import 'package:bronx_curbwatch/core/sync/plate_watch.dart';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

import 'automation_notifications_test.dart' show FakeEnv, summons;
import 'fake_session.dart';
import 'helpers.dart';

class _RecordingPlugin implements FlutterLocalNotificationsPlugin {
  final List<AndroidScheduleMode> modes = [];
  Object? failFirstWith;
  int calls = 0;

  @override
  Future<void> zonedSchedule(int id, String? title, String? body, dynamic scheduledDate, NotificationDetails details,
      {required AndroidScheduleMode androidScheduleMode, required UILocalNotificationDateInterpretation uiLocalNotificationDateInterpretation,
      String? payload, DateTimeComponents? matchDateTimeComponents}) async {
    calls++;
    modes.add(androidScheduleMode);
    final f = failFirstWith;
    if (f != null && calls == 1) {
      failFirstWith = null;
      throw f;
    }
  }

  @override
  Future<void> cancel(int id, {String? tag}) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

PlannedAlarm _alarm(AlarmKind k) =>
    PlannedAlarm(kind: k, whenWall: DateTime.utc(2030, 1, 2, 9), title: 't', body: 'b');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('X-B: detector does not poll once an end-offer is due but the car has not moved', () {
    final t0 = DateTime.utc(2026, 12, 1, 15);
    late DateTime now;
    late ParkingDetector d;
    setUp(() {
      now = t0;
      d = ParkingDetector(clock: () => now);
      d.setActiveSession(const ActiveSessionRef(id: 's1', lat: 40.85, lng: -73.88));
      d.onActivity(ActivityTransition(activity: MotionActivity.inVehicle, kind: TransitionKind.enter, at: t0));
    });

    test('after a due check at the pin the next deadline is pushed out (was: still in the past, so a 1 s GPS poll for 10 min)', () {
      now = t0.add(const Duration(seconds: 50));
      expect(d.needsLocationCheck, isTrue);
      expect(d.tick(current: (lat: 40.85, lng: -73.88)), isEmpty);
      expect(d.nextDeadline!.isAfter(now.add(const Duration(seconds: 10))), isTrue, reason: 'must not be due again within seconds');
      expect(d.needsLocationCheck, isFalse, reason: 'no GPS fix is requested again immediately');
      now = now.add(const Duration(seconds: 16));
      expect(d.needsLocationCheck, isTrue);
    });

    test('the offer still fires once the car has moved, and the give-up still drops a car that never moves', () {
      now = t0.add(const Duration(seconds: 50));
      d.tick(current: (lat: 40.85, lng: -73.88));
      now = now.add(const Duration(seconds: 20));
      expect(d.tick(current: (lat: 40.8520, lng: -73.88)), hasLength(1));

      final d2 = ParkingDetector(clock: () => now);
      d2.setActiveSession(const ActiveSessionRef(id: 's2', lat: 40.85, lng: -73.88));
      d2.onActivity(ActivityTransition(activity: MotionActivity.inVehicle, kind: TransitionKind.enter, at: now));
      final start = now;
      var polls = 0;
      while (d2.hasPendingEndOffer && now.difference(start) < const Duration(minutes: 11)) {
        now = d2.nextDeadline!;
        polls++;
        d2.tick(current: (lat: 40.85, lng: -73.88));
      }
      expect(d2.hasPendingEndOffer, isFalse);
      expect(polls, lessThan(60), reason: 'about one check per 15 s, not one per second (600)');
    });
  });

  group('X-B: native event parsing never throws', () {
    Map<Object?, Object?> base() => {'activity': 'in_vehicle', 'transition': 'exit', 'timestampMs': 1700000000000, 'lat': 40.85, 'lng': -73.88, 'accuracyM': 12.0, 'fixAgeMs': 500};

    test('wrongly typed, NaN or out-of-range fields are dropped, not thrown', () {
      expect(ActivityTransition.fromMap({...base(), 'lat': 'north'})!.lat, isNull);
      expect(ActivityTransition.fromMap({...base(), 'lat': double.nan})!.lat, isNull);
      expect(ActivityTransition.fromMap({...base(), 'lat': 123.0})!.lat, isNull);
      expect(ActivityTransition.fromMap({...base(), 'lng': null})!.lat, isNull, reason: 'a point needs both coordinates');
      expect(ActivityTransition.fromMap({...base(), 'accuracyM': 'x', 'fixAgeMs': 'y'})!.accuracyM, isNull);
      expect(ActivityTransition.fromMap({...base(), 'activity': 42}), isNull);
      expect(ActivityTransition.fromMap({...base(), 'timestampMs': double.nan}), isNull);
      expect(ActivityTransition.fromMap(base())!.lat, 40.85);
    });

    test('draining after the service was disposed does not throw "add after close"', () async {
      const ch = MethodChannel('xb.test/activity');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, (call) async => [base()]);
      final s = ActivityRecognitionService(channel: ch);
      final got = <ActivityTransition>[];
      s.events.listen(got.add);
      expect(await s.attachAndDrain(), 1);
      await s.dispose();
      await s.attachAndDrain(); // used to throw StateError: Cannot add new events after calling close
      expect(got, hasLength(1));
    });
  });

  group('X-B: exact alarms are re-checked at schedule time', () {
    setUp(NycClock.ensureInitialized);

    test('permission granted after start-up switches to exact alarms; revoked switches back', () async {
      final p = _RecordingPlugin();
      var allowed = false;
      final a = AlarmScheduler(p, () async => allowed);
      await a.schedule('s', [_alarm(AlarmKind.moveNow)]);
      allowed = true;
      await a.schedule('s', [_alarm(AlarmKind.moveNow)]);
      allowed = false;
      await a.schedule('s', [_alarm(AlarmKind.moveNow)]);
      expect(p.modes, [AndroidScheduleMode.inexactAllowWhileIdle, AndroidScheduleMode.exactAllowWhileIdle, AndroidScheduleMode.inexactAllowWhileIdle]);
    });

    test('exact_alarms_not_permitted at call time falls back to an inexact alarm instead of losing the alert', () async {
      final p = _RecordingPlugin()..failFirstWith = PlatformException(code: 'exact_alarms_not_permitted');
      final a = AlarmScheduler(p, () async => true);
      final n = await a.schedule('s', [_alarm(AlarmKind.moveNow)]);
      expect(n, 1);
      expect(p.modes, [AndroidScheduleMode.exactAllowWhileIdle, AndroidScheduleMode.inexactAllowWhileIdle]);
      expect(a.exactAlarmsAllowed, isFalse);
    });

    test('other platform errors are still reported as not scheduled', () async {
      final p = _RecordingPlugin()..failFirstWith = PlatformException(code: 'boom');
      final a = AlarmScheduler(p, () async => true);
      expect(await a.schedule('s', [_alarm(AlarmKind.moveNow)]), 0);
    });
  });

  test('X-B: a disposed AutomationService is unbound from the notification router', () {
    final svc = AutomationService(fakeSession());
    PromptRouter.bind(svc);
    expect(PromptRouter.isBound, isTrue);
    svc.dispose();
    expect(PromptRouter.isBound, isFalse);
  });

  group('X-B: plate watch keeps new summonses unseen while notifications are blocked', () {
    test('blocked -> nothing marked seen and nothing sent; allowed later -> reported exactly once', () async {
      final env = FakeEnv()..settings['plate_watch'] = '1'..settings['plate_lookup_ok'] = '1';
      env.result = [summons('1')];
      expect(await PlateWatchRunner(env).run(), PlateWatchOutcome.baselined);
      env.result = [summons('1'), summons('2')];
      final seenBefore = env.settings[plateWatchSeenKey];
      expect(await PlateWatchRunner(env, canNotify: () async => false).run(), PlateWatchOutcome.notificationsBlocked);
      expect(env.notes, isEmpty);
      expect(env.settings[plateWatchSeenKey], seenBefore, reason: 'summons 2 must stay unseen');
      expect(await PlateWatchRunner(env, canNotify: () async => true).run(), PlateWatchOutcome.notified);
      expect(env.notes, hasLength(1));
      expect(await PlateWatchRunner(env, canNotify: () async => true).run(), PlateWatchOutcome.noNew);
    });

    test('a baseline run never needs the notification permission', () async {
      final env = FakeEnv()..settings['plate_watch'] = '1'..settings['plate_lookup_ok'] = '1';
      env.result = [summons('1')];
      expect(await PlateWatchRunner(env, canNotify: () async => false).run(), PlateWatchOutcome.baselined);
    });
  });

  group('0.8.1: sharing departures is opt-in', () {
    test('by default ending a session and inspecting a block send nothing to the CurbWatch server', () async {
      final api = _CountingApi();
      final c = _controller(_SlowAlarms(), api: api);
      expect(c.settings.value.shareDepartures, isFalse);
      await c.parkHere('S1', lat: 40.85, lng: -73.88);
      await c.endSession(); // pulse defaults to true
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(await c.communityReports('S1'), isEmpty);
      expect(api.departures, isEmpty);
      expect(api.reportLookups, 0);
    });

    test('when the person turns it on, the ping and the report lookup are sent', () async {
      final api = _CountingApi();
      final c = _controller(_SlowAlarms(), api: api);
      await c.settings.update((v) => v.copyWith(shareDepartures: true));
      await c.parkHere('S1', lat: 40.85, lng: -73.88);
      await c.endSession();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await c.communityReports('S1');
      expect(api.departures, ['S1']);
      expect(api.reportLookups, 1);
    });

    test('the setting survives JSON, defaults to off for old saves, and is reset with the Privacy section', () {
      expect(const AppSettings().shareDepartures, isFalse);
      expect(AppSettings.parse(const {}).settings.shareDepartures, isFalse);
      final on = const AppSettings(shareDepartures: true);
      expect(AppSettings.parse(on.toJson()).settings.shareDepartures, isTrue);
      expect(on.resetFields(AppSettings.fieldsBySection[SettingsSection.privacy]!).shareDepartures, isFalse);
    });
  });

  group('X-B: session mutations are serialised', () {
    test('ending a session while its alarms are still being scheduled leaves no orphan alarm', () async {
      final alarms = _SlowAlarms();
      final c = _controller(alarms);
      final park = c.parkHere('S1', lat: 40.85, lng: -73.88);
      await Future<void>.delayed(const Duration(milliseconds: 15)); // parkHere is now inside alarms.schedule
      final end = c.endSession(pulse: false);
      await Future.wait([park, end]);
      expect(c.session, isNull);
      expect(alarms.live, isEmpty, reason: 'every scheduled alarm of the ended session must be cancelled');
    });

    test('two simultaneous parkHere calls end in exactly one active session with one alarm set', () async {
      final alarms = _SlowAlarms();
      final c = _controller(alarms);
      await Future.wait([c.parkHere('S1', lat: 40.85, lng: -73.88), c.parkHere('S2', lat: 40.86, lng: -73.88)]);
      expect(c.session!.segmentId, 'S2');
      expect(alarms.live, {c.session!.id});
      expect((c.db as _SessionDb).saved.where((s) => s.endedAt == null).map((s) => s.id).toSet(), {c.session!.id}, reason: 'the first session was ended in the db');
    });

    test('Bluetooth disconnect at the pinned spot keeps the session (and its armed receipt); elsewhere it re-parks; stale events are ignored', () async {
      final alarms = _SlowAlarms();
      final c = _controller(alarms);
      final first = await c.parkHere('S1', lat: 40.85, lng: -73.88);
      first.paidUntil = DateTime.utc(2030);
      BtEvent disc(double lat, {DateTime? at}) =>
          BtEvent(type: BtEventType.disconnected, address: 'AA', at: at ?? DateTime.now().toUtc(), lat: lat, lng: -73.88, accuracyM: 10);
      (c.fusion as _Fusion2).next = _fix(40.85001);
      await c.onBluetoothForTest(disc(40.85001));
      expect(c.session!.id, first.id, reason: 'same spot: not re-parked');
      expect(c.session!.paidUntil, isNotNull);

      (c.fusion as _Fusion2).next = _fix(40.8600);
      await c.onBluetoothForTest(disc(40.8600, at: DateTime.now().toUtc().subtract(const Duration(hours: 3))));
      expect(c.session!.id, first.id, reason: 'a 3 h old queued event is ignored');

      await c.onBluetoothForTest(disc(40.8600));
      expect(c.session!.id, isNot(first.id), reason: 'a fresh disconnect 1 km away is a new parking');
    });
  });

  group('No background location (finding 14): cues carry a time, never a position', () {
    BtEvent bare({Duration ago = Duration.zero}) =>
        BtEvent(type: BtEventType.disconnected, address: 'AA', at: DateTime.now().toUtc().subtract(ago));
    late _SlowAlarms alarms;
    late SessionController c;
    late _FixedGps gps;
    late List<(double, double, double, DateTime)> prompts;
    late bool foreground;

    setUp(() {
      alarms = _SlowAlarms();
      c = _controller(alarms);
      gps = _FixedGps((lat: 40.85, lng: -73.88, accuracyM: 8));
      (c.fusion as _Fusion2)
        ..gpsSource = gps
        ..next = _fix(40.85);
      prompts = [];
      c.stalePromptForTest = (la, ln, a, at) async => prompts.add((la, ln, a, at));
      foreground = false;
      ForegroundGate.override = () => foreground;
    });
    tearDown(() => ForegroundGate.override = null);

    test('manifest no longer declares ACCESS_BACKGROUND_LOCATION and the receivers never touch LocationManager', () {
      final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
      expect(manifest, isNot(contains('ACCESS_BACKGROUND_LOCATION')));
      for (final f in ['BluetoothAclReceiver.kt', 'ActivityTransitionReceiver.kt']) {
        final src = File('android/app/src/main/kotlin/com/bronxcurbwatch/$f').readAsStringSync();
        final code = src.split('\n').where((l) => !l.trimLeft().startsWith('*') && !l.trimLeft().startsWith('/*') && !l.trimLeft().startsWith('//')).join('\n');
        expect(code, isNot(contains('LocationManager')), reason: f);
        expect(code, isNot(contains('getLastKnownLocation')), reason: f);
        expect(code, isNot(contains('"lat"')), reason: f);
      }
    });

    test('a disconnect while the app is in the background stores only the time and reads no GPS', () async {
      await c.onBluetoothForTest(bare());
      expect(gps.reads, 0, reason: 'no position read in the background');
      expect(c.session, isNull, reason: 'nothing is pinned without a position');
      final raw = (c.db as _SessionDb).settings[SessionController.pendingCarStopKey]!;
      expect(int.tryParse(raw), isNotNull, reason: 'the cue is an epoch-ms instant and nothing else: $raw');
    });

    test('opening the app within 3 minutes pins the spot from ONE foreground fix', () async {
      await c.onBluetoothForTest(bare(ago: const Duration(minutes: 1)));
      expect(c.session, isNull);
      foreground = true;
      await c.onAppResumed();
      expect(gps.reads, 1);
      expect(c.session, isNotNull);
      expect(c.session!.source, SessionSource.bluetooth);
      expect(prompts, isEmpty);
      expect((c.db as _SessionDb).settings[SessionController.pendingCarStopKey], '', reason: 'the cue is consumed');
      await c.onAppResumed();
      expect(gps.reads, 1, reason: 'a consumed cue is never resolved twice');
    });

    test('a 10 minute old cue only asks (prompt), it never pins by itself', () async {
      await c.onBluetoothForTest(bare(ago: const Duration(minutes: 10)));
      foreground = true;
      await c.onAppResumed();
      expect(c.session, isNull);
      expect(prompts, hasLength(1));
      expect(prompts.single.$1, 40.85);
    });

    test('a cue older than 30 minutes is discarded without reading GPS', () async {
      await (c.db as _SessionDb).setSetting(SessionController.pendingCarStopKey, '${DateTime.now().toUtc().subtract(const Duration(minutes: 45)).millisecondsSinceEpoch}');
      foreground = true;
      await c.onAppResumed();
      expect(gps.reads, 0);
      expect(c.session, isNull);
      expect(prompts, isEmpty);
    });

    test('no fix while in the foreground keeps the cue for the next resume', () async {
      gps.fix = null;
      await c.onBluetoothForTest(bare());
      foreground = true;
      await c.onAppResumed();
      expect(c.session, isNull);
      expect((c.db as _SessionDb).settings[SessionController.pendingCarStopKey], isNot(''));
      gps.fix = (lat: 40.85, lng: -73.88, accuracyM: 8);
      await c.onAppResumed();
      expect(c.session, isNotNull);
    });

    test('GeolocatorGps refuses to read while the app is not in the foreground', () async {
      expect(await GeolocatorGps().currentFix(), isNull);
    });

    test('native event maps without coordinates parse (the shape the receivers now send)', () {
      final bt = BtEvent.fromMap({'type': 'disconnected', 'address': 'AA', 'timestampMs': 1700000000000})!;
      expect(bt.lat, isNull);
      expect(bt.lng, isNull);
      final act = ActivityTransition.fromMap({'activity': 'in_vehicle', 'transition': 'exit', 'timestampMs': 1700000000000})!;
      expect(act.lat, isNull);
    });
  });
}

class _SlowAlarms implements AlarmScheduler {
  final Set<String> live = {};

  @override
  Future<int> schedule(String sessionId, List<PlannedAlarm> plan) async {
    await Future<void>.delayed(const Duration(milliseconds: 40)); // the platform call
    live.add(sessionId);
    return plan.length;
  }

  @override
  Future<void> cancelForSession(String sessionId) async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    live.remove(sessionId);
  }

  @override
  Future<void> showOngoing(String title, String body) async {}
  @override
  Future<void> clearOngoing() async {}
  @override
  Future<void> showNow(String title, String body, {bool urgent = true}) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('alarms.${invocation.memberName}');
}

class _SessionDb extends CountingDb {
  final List<ParkingSession> saved = [];

  @override
  Future<CurbSegment?> segment(String id) async => seg(id: id);

  @override
  Future<void> saveSession(ParkingSession s) async {
    saved.removeWhere((x) => x.id == s.id);
    saved.add(s);
  }

  @override
  Future<double?> nearestHydrantFt(double lat, double lng, {double radiusM = 40}) async => null;
}

class _FixedGps implements GpsSource {
  _FixedGps(this.fix);
  ({double lat, double lng, double accuracyM})? fix;
  int reads = 0;
  @override
  Future<({double lat, double lng, double accuracyM})?> currentFix() async {
    reads++;
    return fix;
  }
}

class _Fusion2 implements PositioningFusionEngine {
  FusedFix? next;
  GpsSource gpsSource = NoGps();
  @override
  Future<FusedFix?> resolve({double? lat, double? lng, double? accuracyM}) async => next;
  @override
  GpsSource get gps => gpsSource;
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('fusion.${invocation.memberName}');
}

FusedFix _fix(double lat) => FusedFix(
    lat: lat, lng: -73.88, accuracyM: 10, segment: seg(id: 'S2'), segmentDistanceM: 5, method: FixMethod.gpsOnly, confidence: 0.9,
    ambiguous: false, anchor: null, candidates: const []);

class _Bridge2 implements AutomotiveBridge {
  @override
  Future<void> pushCurbs(List<CarCurbPayload> curbs, {double? userLat, double? userLng}) async {}
  @override
  Future<void> pushSession(CarSessionPayload? s) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('bridge.${invocation.memberName}');
}

class _Drift2 implements GeoFencedMeterDriftGuard {
  @override
  Future<void> disarm() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('drift.${invocation.memberName}');
}

class _Anything {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

class _Profile2 extends _Anything implements DeviceProfileRepository {}

class _Api2 extends _Anything implements CurbWatchApi {}

class _Bt2 extends _Anything implements BluetoothAutoPinService {}

/// Counts the two requests the "share departures" switch controls.
class _CountingApi extends _Anything implements CurbWatchApi {
  final List<String> departures = [];
  int reportLookups = 0;
  @override
  Future<void> postDeparture(String segmentId) async => departures.add(segmentId);
  @override
  Future<List<CommunityReport>> reportsFor(String segmentId) async {
    reportLookups++;
    return const [];
  }
}

SessionController _controller(AlarmScheduler alarms, {CurbWatchApi? api}) => SessionController(
      db: _SessionDb(),
      profileRepo: _Profile2(),
      fusion: _Fusion2(),
      alarms: alarms,
      bridge: _Bridge2(),
      api: api ?? _Api2(),
      bluetooth: _Bt2(),
      drift: _Drift2(),
    );
