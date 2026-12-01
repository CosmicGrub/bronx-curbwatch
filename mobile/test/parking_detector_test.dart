import 'package:bronx_curbwatch/core/location/parking_detector.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late DateTime now;
  late ParkingDetector d;
  final t0 = DateTime.utc(2026, 12, 1, 15, 0);

  ParkingDetector make({ParkingDetectorConfig config = const ParkingDetectorConfig()}) => ParkingDetector(config: config, clock: () => now);

  ActivityTransition act(MotionActivity a, TransitionKind k, DateTime at, {double? lat = 40.85, double? lng = -73.88}) =>
      ActivityTransition(activity: a, kind: k, at: at, lat: lat, lng: lng, accuracyM: 12);

  /// A drive from t0 to t0+10 min, then exit at t0+10.
  void drive({Duration length = const Duration(minutes: 10)}) {
    d.onActivity(act(MotionActivity.inVehicle, TransitionKind.enter, t0));
    d.onActivity(act(MotionActivity.inVehicle, TransitionKind.exit, t0.add(length)));
  }

  setUp(() {
    now = t0;
    d = make();
  });

  group('driving ended', () {
    test('no prompt before the stillness window elapses', () {
      drive();
      now = t0.add(const Duration(minutes: 10, seconds: 119));
      expect(d.tick(), isEmpty);
      expect(d.hasCandidate, isTrue);
    });

    test('prompt after the window with the exit location', () {
      drive();
      now = t0.add(const Duration(minutes: 12));
      final out = d.tick();
      expect(out, hasLength(1));
      final p = out.single as PossibleParking;
      expect(p.signal, ParkingSignal.motion);
      expect(p.lat, 40.85);
      expect(p.lng, -73.88);
      expect(p.at, t0.add(const Duration(minutes: 10)));
      expect(d.hasCandidate, isFalse);
      expect(d.tick(), isEmpty, reason: 'fires once');
    });

    test('traffic light: vehicle resumes inside the window cancels the candidate', () {
      drive();
      now = t0.add(const Duration(minutes: 10, seconds: 40));
      d.onActivity(act(MotionActivity.inVehicle, TransitionKind.enter, now));
      now = t0.add(const Duration(minutes: 20));
      expect(d.tick(), isEmpty);
      expect(d.hasCandidate, isFalse);
    });

    test('a stop that interrupts a long drive and then ends again still prompts the second time', () {
      drive();
      now = t0.add(const Duration(minutes: 10, seconds: 30));
      d.onActivity(act(MotionActivity.inVehicle, TransitionKind.enter, now));
      now = t0.add(const Duration(minutes: 15));
      d.onActivity(act(MotionActivity.inVehicle, TransitionKind.exit, now, lat: 40.86, lng: -73.87));
      now = t0.add(const Duration(minutes: 17, seconds: 1));
      final p = d.tick().single as PossibleParking;
      expect(p.lat, 40.86);
    });

    test('speed above the threshold cancels the candidate', () {
      drive();
      now = t0.add(const Duration(minutes: 10, seconds: 30));
      d.onSpeed(8.0, now);
      now = t0.add(const Duration(minutes: 30));
      expect(d.tick(), isEmpty);
    });

    test('slow speed (walking) does not cancel', () {
      drive();
      now = t0.add(const Duration(minutes: 10, seconds: 30));
      d.onSpeed(1.4, now);
      now = t0.add(const Duration(minutes: 13));
      expect(d.tick(), hasLength(1));
    });

    test('walking after the exit does not cancel (user got out)', () {
      drive();
      d.onActivity(act(MotionActivity.walking, TransitionKind.enter, t0.add(const Duration(minutes: 10, seconds: 20))));
      now = t0.add(const Duration(minutes: 13));
      expect(d.tick(), hasLength(1));
    });

    test('a very short drive (under minDrive) is ignored', () {
      drive(length: const Duration(seconds: 30));
      now = t0.add(const Duration(hours: 1));
      expect(d.tick(), isEmpty);
      expect(d.hasCandidate, isFalse);
    });

    test('exit without a prior enter (sitting in a parked car) is ignored', () {
      d.onActivity(act(MotionActivity.inVehicle, TransitionKind.exit, t0));
      now = t0.add(const Duration(hours: 1));
      expect(d.tick(), isEmpty);
    });

    test('entering a non-vehicle activity ends the vehicle phase', () {
      d.onActivity(act(MotionActivity.inVehicle, TransitionKind.enter, t0));
      d.onActivity(act(MotionActivity.walking, TransitionKind.enter, t0.add(const Duration(minutes: 8))));
      now = t0.add(const Duration(minutes: 11));
      expect(d.tick().single, isA<PossibleParking>());
    });

    test('configurable stillness window', () {
      d = make(config: const ParkingDetectorConfig(minStop: Duration(minutes: 5)));
      drive();
      now = t0.add(const Duration(minutes: 14));
      expect(d.tick(), isEmpty);
      now = t0.add(const Duration(minutes: 15));
      expect(d.tick(), hasLength(1));
    });

    test('stale queued event is discarded', () {
      drive();
      now = t0.add(const Duration(hours: 5)); // app was dead for hours
      expect(d.tick(), isEmpty);
      expect(d.hasCandidate, isFalse);
    });

    test('candidate without a location still prompts, flagged as missing', () {
      d.onActivity(ActivityTransition(activity: MotionActivity.inVehicle, kind: TransitionKind.enter, at: t0));
      d.onActivity(ActivityTransition(activity: MotionActivity.inVehicle, kind: TransitionKind.exit, at: t0.add(const Duration(minutes: 5))));
      now = t0.add(const Duration(minutes: 8));
      final p = d.tick().single as PossibleParking;
      expect(p.hasLocation, isFalse);
    });

    test('nextDeadline tracks the pending candidate', () {
      expect(d.nextDeadline, isNull);
      drive();
      expect(d.nextDeadline, t0.add(const Duration(minutes: 12)));
    });
  });

  group('Android Auto', () {
    test('disconnect confirms after the short window even without prior driving', () {
      d.onCarConnection(connected: false, at: t0, lat: 40.9, lng: -73.9, accuracyM: 8);
      now = t0.add(const Duration(seconds: 29));
      expect(d.tick(), isEmpty);
      now = t0.add(const Duration(seconds: 31));
      final p = d.tick().single as PossibleParking;
      expect(p.signal, ParkingSignal.androidAuto);
      expect(p.lat, 40.9);
    });

    test('reconnect inside the window is a cable glitch', () {
      d.onCarConnection(connected: false, at: t0, lat: 40.9, lng: -73.9);
      d.onCarConnection(connected: true, at: t0.add(const Duration(seconds: 10)));
      now = t0.add(const Duration(minutes: 5));
      expect(d.tick(), isEmpty);
    });

    test('disconnect during a motion candidate shortens the wait and keeps one prompt', () {
      drive();
      d.onCarConnection(connected: false, at: t0.add(const Duration(minutes: 10, seconds: 5)), lat: 40.9, lng: -73.9);
      now = t0.add(const Duration(minutes: 10, seconds: 40));
      final out = d.tick();
      expect(out, hasLength(1));
      final p = out.single as PossibleParking;
      expect(p.signal, ParkingSignal.androidAuto);
      expect(p.lat, 40.85, reason: 'keeps the earlier motion location');
      now = t0.add(const Duration(minutes: 30));
      expect(d.tick(), isEmpty);
    });
  });

  group('duplicate and session suppression', () {
    test('no second prompt for the same spot within the window', () {
      drive();
      now = t0.add(const Duration(minutes: 13));
      expect(d.tick(), hasLength(1));
      // drives again and stops at (almost) the same place a few minutes later
      d.onActivity(act(MotionActivity.inVehicle, TransitionKind.enter, now));
      d.onActivity(act(MotionActivity.inVehicle, TransitionKind.exit, now.add(const Duration(minutes: 5)), lat: 40.85001, lng: -73.88001));
      now = now.add(const Duration(minutes: 8));
      expect(d.tick(), isEmpty);
    });

    test('a different spot prompts again', () {
      drive();
      now = t0.add(const Duration(minutes: 13));
      expect(d.tick(), hasLength(1));
      d.onActivity(act(MotionActivity.inVehicle, TransitionKind.enter, now));
      d.onActivity(act(MotionActivity.inVehicle, TransitionKind.exit, now.add(const Duration(minutes: 5)), lat: 40.87, lng: -73.86));
      now = now.add(const Duration(minutes: 8));
      expect(d.tick(), hasLength(1));
    });

    test('candidate at the active session pin is the same spot: no prompt', () {
      d.setActiveSession(const ActiveSessionRef(id: 's1', lat: 40.85, lng: -73.88));
      drive();
      now = t0.add(const Duration(minutes: 13));
      expect(d.tick().whereType<PossibleParking>(), isEmpty);
    });

    test('session started while a candidate is pending (Bluetooth auto-pin) drops it', () {
      drive();
      d.setActiveSession(const ActiveSessionRef(id: 's1', lat: 40.85, lng: -73.88));
      expect(d.hasCandidate, isFalse);
    });
  });

  group('auto-clear offer', () {
    const session = ActiveSessionRef(id: 's1', lat: 40.85, lng: -73.88);

    test('driving resumes: offer after the confirm window', () {
      d.setActiveSession(session);
      d.onActivity(act(MotionActivity.inVehicle, TransitionKind.enter, t0));
      now = t0.add(const Duration(seconds: 44));
      expect(d.tick(), isEmpty);
      now = t0.add(const Duration(seconds: 46));
      final o = d.tick().single as OfferEndSession;
      expect(o.reason, EndOfferReason.driveResumed);
      expect(o.sessionId, 's1');
    });

    test('offer is made once per session', () {
      d.setActiveSession(session);
      d.onActivity(act(MotionActivity.inVehicle, TransitionKind.enter, t0));
      now = t0.add(const Duration(minutes: 1));
      expect(d.tick(), hasLength(1));
      d.onActivity(act(MotionActivity.inVehicle, TransitionKind.exit, now));
      d.onActivity(act(MotionActivity.inVehicle, TransitionKind.enter, now.add(const Duration(minutes: 1))));
      now = now.add(const Duration(minutes: 5));
      expect(d.tick().whereType<OfferEndSession>(), isEmpty);
    });

    test('vehicle exit before the confirm window cancels the offer (sat in the car)', () {
      d.setActiveSession(session);
      d.onActivity(act(MotionActivity.inVehicle, TransitionKind.enter, t0));
      d.onActivity(act(MotionActivity.inVehicle, TransitionKind.exit, t0.add(const Duration(seconds: 20))));
      now = t0.add(const Duration(minutes: 5));
      expect(d.tick().whereType<OfferEndSession>(), isEmpty);
    });

    test('with a location check, the car must have moved away from the pin', () {
      d.setActiveSession(session);
      d.onActivity(act(MotionActivity.inVehicle, TransitionKind.enter, t0));
      now = t0.add(const Duration(seconds: 50));
      expect(d.needsLocationCheck, isTrue);
      expect(d.tick(current: (lat: 40.85, lng: -73.88)), isEmpty, reason: 'still at the spot');
      expect(d.hasPendingEndOffer, isTrue);
      now = t0.add(const Duration(minutes: 2));
      expect(d.tick(current: (lat: 40.8520, lng: -73.88)), hasLength(1), reason: '220 m away');
    });

    test('never moved: pending offer is dropped after the give-up time', () {
      d.setActiveSession(session);
      d.onActivity(act(MotionActivity.inVehicle, TransitionKind.enter, t0));
      now = t0.add(const Duration(minutes: 11));
      expect(d.tick(current: (lat: 40.85, lng: -73.88)), isEmpty);
      expect(d.hasPendingEndOffer, isFalse);
    });

    test('car reconnect arms the offer after its own delay', () {
      d.setActiveSession(session);
      d.onCarConnection(connected: true, at: t0);
      now = t0.add(const Duration(seconds: 89));
      expect(d.tick(), isEmpty);
      now = t0.add(const Duration(seconds: 91));
      expect((d.tick().single as OfferEndSession).reason, EndOfferReason.carReconnected);
    });

    test('no session means no offer', () {
      d.onActivity(act(MotionActivity.inVehicle, TransitionKind.enter, t0));
      d.onCarConnection(connected: true, at: t0);
      now = t0.add(const Duration(minutes: 5));
      expect(d.tick().whereType<OfferEndSession>(), isEmpty);
    });

    test('ending the session clears a pending offer', () {
      d.setActiveSession(session);
      d.onActivity(act(MotionActivity.inVehicle, TransitionKind.enter, t0));
      d.setActiveSession(null);
      now = t0.add(const Duration(minutes: 5));
      expect(d.tick(), isEmpty);
    });

    test('speed above threshold arms the offer', () {
      d.setActiveSession(session);
      d.onSpeed(9, t0);
      now = t0.add(const Duration(seconds: 50));
      expect(d.tick().single, isA<OfferEndSession>());
    });
  });

  group('ActivityTransition.fromMap', () {
    test('parses a native event', () {
      final e = ActivityTransition.fromMap({
        'activity': 'in_vehicle', 'transition': 'exit', 'timestampMs': 1764600000000, 'lat': 40.85, 'lng': -73.88, 'accuracyM': 9.5,
      })!;
      expect(e.activity, MotionActivity.inVehicle);
      expect(e.kind, TransitionKind.exit);
      expect(e.at.isUtc, isTrue);
      expect(e.lat, 40.85);
    });

    test('null location is allowed', () {
      final e = ActivityTransition.fromMap({'activity': 'still', 'transition': 'enter', 'timestampMs': 1, 'lat': null})!;
      expect(e.lat, isNull);
    });

    test('rejects malformed events', () {
      expect(ActivityTransition.fromMap({'activity': 'in_vehicle', 'transition': 'exit'}), isNull);
      expect(ActivityTransition.fromMap({'activity': 'teleporting', 'transition': 'exit', 'timestampMs': 1}), isNull);
      expect(ActivityTransition.fromMap({'activity': 'still', 'transition': 'maybe', 'timestampMs': 1}), isNull);
    });
  });

  group('fresh-fix rule', () {
    test('stale or coarse captured locations need a fresh fix', () {
      expect(PossibleParking.needsFreshFix(fixAgeMs: 30000, accuracyM: 10), isFalse);
      expect(PossibleParking.needsFreshFix(fixAgeMs: 61000, accuracyM: 10), isTrue);
      expect(PossibleParking.needsFreshFix(fixAgeMs: 5000, accuracyM: 80), isTrue);
      expect(PossibleParking.needsFreshFix(), isFalse);
    });

    test('fix age flows from the native event to the prompt decision', () {
      final e = ActivityTransition.fromMap({'activity': 'in_vehicle', 'transition': 'exit', 'timestampMs': 1, 'lat': 1.0, 'lng': 2.0, 'accuracyM': 9.0, 'fixAgeMs': 85000})!;
      expect(e.fixAgeMs, 85000);
      final d = ParkingDetector(clock: () => DateTime.utc(2026, 12, 1, 15, 30));
      final t0 = DateTime.utc(2026, 12, 1, 15, 0);
      d.onActivity(ActivityTransition(activity: MotionActivity.inVehicle, kind: TransitionKind.enter, at: t0));
      d.onActivity(ActivityTransition(activity: MotionActivity.inVehicle, kind: TransitionKind.exit, at: t0.add(const Duration(minutes: 20)), lat: 40.85, lng: -73.88, accuracyM: 9, fixAgeMs: 85000));
      final p = d.tick().whereType<PossibleParking>().single;
      expect(p.isCoarseOrStale, isTrue);
    });
  });
}
