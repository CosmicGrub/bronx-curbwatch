import 'dart:async';

import 'package:bronx_curbwatch/core/location/activity_recognition_service.dart';
import 'package:bronx_curbwatch/core/location/parking_detector.dart';
import 'package:bronx_curbwatch/core/location/speed_feed.dart';
import 'package:bronx_curbwatch/core/notifications/prompt_notifier.dart';
import 'package:bronx_curbwatch/core/session/automation_service.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_session.dart';
/// Fixed instant for scripted activity transitions (never the wall clock).
// The service reads the real clock for event freshness, so the test must too (a fixed instant went stale within the hour).
final DateTime _t0 = DateTime.now().toUtc();

/// A controllable speed stream that records whether anyone is listening.
class FakeSpeed {
  late final StreamController<double> ctl = StreamController<double>(
    onListen: () => listening = true,
    onCancel: () => listening = false,
  );
  bool listening = false;
  int created = 0;
  Stream<double> make() {
    created++;
    return ctl.stream;
  }
}

class FakeActivity implements ActivityRecognitionService {
  final StreamController<ActivityTransition> ctl = StreamController.broadcast();
  @override
  Stream<ActivityTransition> get events => ctl.stream;
  @override
  Future<bool> isSupported() async => true;
  @override
  Future<bool> ensurePermission() async => true;
  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<bool> start() async => true;
  @override
  Future<void> stop() async {}
  @override
  Future<int> attachAndDrain() async => 0;
  @override
  Future<void> dispose() async {}
}

class FakeNotifier implements PromptNotifier {
  @override
  Future<void> cancelPrompts() async {}
  @override
  Future<void> cancelEndPrompt() async {}
  @override
  Future<void> cancelParkPrompt() async {}
  @override
  Future<void> showParkPrompt({required String title, required String body, required PromptPayload payload}) async {}
  @override
  Future<void> showEndSessionPrompt({required String title, required String body, required PromptPayload payload}) async {}
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}

void main() {
  group('SpeedFeed', () {
    test('forwards finite non-negative samples and ignores junk', () async {
      final f = FakeSpeed();
      final got = <double>[];
      final feed = SpeedFeed(streamFactory: f.make, onSpeed: got.add);
      feed.start();
      f.ctl.add(3.2);
      f.ctl.add(-1);
      f.ctl.add(double.nan);
      f.ctl.add(0);
      await pumpEventQueue();
      expect(got, [3.2, 0]);
      await feed.dispose();
    });

    test('start is idempotent and stop cancels the subscription', () async {
      final f = FakeSpeed();
      final feed = SpeedFeed(streamFactory: f.make);
      feed.start();
      feed.start();
      expect(f.created, 1);
      expect(feed.running, isTrue);
      await pumpEventQueue();
      expect(f.listening, isTrue);
      await feed.stop();
      await pumpEventQueue();
      expect(feed.running, isFalse);
      expect(f.listening, isFalse);
      feed.start();
      expect(f.created, 2, reason: 'can be restarted');
      await feed.dispose();
    });

    test('auto-stops after maxRun even if nobody stops it (fake clock, no real waiting)', () {
      fakeAsync((async) {
        final f = FakeSpeed();
        final feed = SpeedFeed(streamFactory: f.make, maxRun: const Duration(minutes: 10));
        feed.start();
        async.flushMicrotasks();
        expect(feed.running, isTrue);
        async.elapse(const Duration(minutes: 9, seconds: 59));
        expect(feed.running, isTrue, reason: 'still inside the cap');
        expect(f.listening, isTrue);
        async.elapse(const Duration(seconds: 2));
        async.flushMicrotasks();
        expect(feed.running, isFalse);
        expect(f.listening, isFalse);
        feed.dispose();
        async.flushMicrotasks();
      });
    });

    test('a stream error stops the feed instead of crashing', () async {
      final f = FakeSpeed();
      final feed = SpeedFeed(streamFactory: f.make);
      feed.start();
      f.ctl.addError(StateError('gps off'));
      await pumpEventQueue();
      expect(feed.running, isFalse);
      await feed.dispose();
    });

    test('a stream that ends (permission denied) leaves the feed stopped', () async {
      final feed = SpeedFeed(streamFactory: () => const Stream<double>.empty());
      feed.start();
      await pumpEventQueue();
      expect(feed.running, isFalse);
      await feed.dispose();
    });

    test('a factory that throws does not escape', () async {
      final feed = SpeedFeed(streamFactory: () => throw StateError('no plugin'));
      feed.start();
      expect(feed.running, isFalse);
      await feed.dispose();
    });
  });

  group('AutomationService speed feed (L23)', () {
    late FakeSpeed speed;
    late FakeActivity act;
    late AutomationService svc;
    var disposed = false;

    setUp(() {
      disposed = false;
      speed = FakeSpeed();
      act = FakeActivity();
      svc = AutomationService(fakeSession(), activity: act, notifier: FakeNotifier(), speedFeed: SpeedFeed(streamFactory: speed.make));
    });
    tearDown(() async {
      if (!disposed) svc.dispose();
      await act.ctl.close();
    });

    Future<void> drive({required int mins}) async {
      final now = _t0;
      act.ctl.add(ActivityTransition(activity: MotionActivity.inVehicle, kind: TransitionKind.enter, at: now.subtract(Duration(minutes: mins))));
      act.ctl.add(ActivityTransition(activity: MotionActivity.inVehicle, kind: TransitionKind.exit, at: now));
      await pumpEventQueue();
    }

    test('off by default: no GPS stream is ever created when motion detection is off', () async {
      await pumpEventQueue();
      expect(speed.created, 0);
      expect(svc.speedFeedRunning, isFalse);
    });

    test('opted in but idle: no stream until a parking candidate is pending', () async {
      await svc.setMotionEnabled(true);
      await pumpEventQueue();
      expect(svc.motionEnabled, isTrue);
      expect(speed.created, 0);
      expect(svc.speedFeedRunning, isFalse);
    });

    test('a pending candidate starts the feed; fast speed cancels the candidate and stops the feed', () async {
      await svc.setMotionEnabled(true);
      await drive(mins: 5);
      expect(svc.speedFeedRunning, isTrue, reason: 'candidate waiting out its stop window');
      expect(speed.listening, isTrue);
      speed.ctl.add(9.0); // above resumeSpeedMps (4 m/s): the car is moving again
      await pumpEventQueue();
      expect(svc.speedFeedRunning, isFalse);
      expect(speed.listening, isFalse);
    });

    test('slow samples keep the candidate and the feed alive', () async {
      await svc.setMotionEnabled(true);
      await drive(mins: 5);
      speed.ctl.add(0.2);
      speed.ctl.add(0.0);
      await pumpEventQueue();
      expect(svc.speedFeedRunning, isTrue);
    });

    test('turning motion detection off stops the feed', () async {
      await svc.setMotionEnabled(true);
      await drive(mins: 5);
      expect(svc.speedFeedRunning, isTrue);
      await svc.setMotionEnabled(false);
      await pumpEventQueue();
      expect(svc.speedFeedRunning, isFalse);
      expect(speed.listening, isFalse);
    });

    test('dispose stops the feed', () async {
      await svc.setMotionEnabled(true);
      await drive(mins: 5);
      expect(speed.listening, isTrue);
      svc.dispose();
      disposed = true;
      await pumpEventQueue();
      expect(speed.listening, isFalse);
    });
  });
}
