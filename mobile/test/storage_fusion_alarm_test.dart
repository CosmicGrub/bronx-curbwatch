import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/location/positioning_fusion_engine.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/dispute.dart';
import 'package:bronx_curbwatch/core/models/override_state.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:bronx_curbwatch/core/notifications/alarm_scheduler.dart';
import 'package:bronx_curbwatch/core/storage/device_profile_repository.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

class FakeSecrets implements SecretStore {
  final m = <String, String>{};
  @override
  Future<String?> read(String key) async => m[key];
  @override
  Future<void> write(String key, String value) async => m[key] = value;
  @override
  Future<void> delete(String key) async => m.remove(key);
}

class FakeRows implements ProfileRowStore {
  ProfileRow? row;
  @override
  Future<ProfileRow?> get() async => row;
  @override
  Future<void> put(ProfileRow r) async => row = r;
  @override
  Future<void> setMission(String mission) async {
    final r = row;
    if (r != null) row = ProfileRow(profileJson: r.profileJson, mac: r.mac, lockedAtMs: r.lockedAtMs, mission: mission);
  }

  @override
  Future<void> clear() async => row = null;
}

void main() {
  hearingTests();
  ticketReminderTests();
  group('DeviceProfileRepository (hardware lock)', () {
    late FakeSecrets secrets;
    late FakeRows rows;
    late DeviceProfileRepository repo;
    final car = VehicleProfile.civilianDefault.copyWith(licensePlate: 'abc1234');

    setUp(() {
      secrets = FakeSecrets();
      rows = FakeRows();
      repo = DeviceProfileRepository(secrets: secrets, rows: rows);
    });

    test('defaults when nothing is locked', () async {
      expect(await repo.isLocked(), isFalse);
      expect((await repo.load()).licensePlate, '');
    });

    test('lock round-trips and normalises the plate', () async {
      final receipt = await repo.lock(car);
      expect(receipt.lines, isNotEmpty);
      expect(await repo.isLocked(), isTrue);
      expect((await repo.load()).licensePlate, 'ABC1234');
    });

    test('locking again requires replace', () async {
      await repo.lock(car);
      expect(() => repo.lock(car), throwsA(isA<ProfileLockException>()));
      await repo.lock(car.copyWith(licensePlate: 'ZZZ999'), replace: true);
      expect((await repo.load()).licensePlate, 'ZZZ999');
    });

    test('editing the stored row (e.g. a longer vehicle length) is detected and rejected', () async {
      await repo.lock(car);
      final r = rows.row!;
      rows.row = ProfileRow(profileJson: r.profileJson.replaceFirst('15', '12'), mac: r.mac, lockedAtMs: r.lockedAtMs, mission: r.mission);
      expect(await repo.isLocked(), isFalse);
      expect(repo.tamperDetected, isTrue);
      expect((await repo.load()).lengthFeet, VehicleProfile.civilianDefault.lengthFeet);
    });

    test('a wiped Keystore secret invalidates the row (profile cannot move devices)', () async {
      await repo.lock(car);
      secrets.m.clear();
      expect(await repo.isLocked(), isFalse);
    });

    test('invalid dimensions are refused', () async {
      expect(() => repo.lock(car.copyWith(lengthFeet: 500)), throwsA(isA<ProfileLockException>()));
    });

    test('mission persists', () async {
      await repo.lock(car);
      await repo.saveMission(Mission.spotSniper);
      expect(await repo.loadMission(), Mission.spotSniper);
    });

    test('unlock clears the lock', () async {
      await repo.lock(car);
      await repo.unlock();
      expect(await repo.isLocked(), isFalse);
    });
  });

  group('FusionMath', () {
    ({CurbSegment segment, double distanceM}) cand(String id, double d) => (segment: seg(id: id, opp: id == 'A' ? 'B' : 'A'), distanceM: d);

    test('GPS-only picks the nearer curb when clearly closer', () {
      final f = FusionMath.fuse(lat: 40.85, lng: -73.88, accuracyM: 5, candidates: [cand('A', 3), cand('B', 25)], anchors: const []);
      expect(f.segment!.segmentId, 'A');
      expect(f.method, FixMethod.gpsOnly);
      expect(f.ambiguous, isFalse);
    });

    test('two equidistant curbs are flagged ambiguous so the UI offers a flip', () {
      final f = FusionMath.fuse(lat: 40.85, lng: -73.88, accuracyM: 12, candidates: [cand('A', 10), cand('B', 10.5)], anchors: const []);
      expect(f.ambiguous, isTrue);
    });

    test('parking-side trust: poor GPS with the other curb inside its error circle leaves the side unconfirmed', () {
      final f = FusionMath.fuse(lat: 40.85, lng: -73.88, accuracyM: 30, candidates: [cand('A', 1), cand('B', 40)], anchors: const []);
      expect(f.ambiguous, isTrue);
    });
    test('parking-side trust: good GPS is not second-guessed', () {
      final f = FusionMath.fuse(lat: 40.85, lng: -73.88, accuracyM: 8, candidates: [cand('A', 1), cand('B', 40)], anchors: const []);
      expect(f.ambiguous, isFalse);
    });
    test('parking-side trust: a mock-location fix is never trusted for the side', () {
      final f = FusionMath.fuse(lat: 40.85, lng: -73.88, accuracyM: 5, candidates: [cand('A', 1), cand('B', 40)], anchors: const [], mocked: true);
      expect(f.ambiguous, isTrue);
    });
    test('parking-side trust: accuracy exactly at the limit is trusted, just over is not', () {
      expect(FusionMath.fuse(lat: 40.85, lng: -73.88, accuracyM: 25, candidates: [cand('A', 1), cand('B', 40)], anchors: const []).ambiguous, isFalse);
      expect(FusionMath.fuse(lat: 40.85, lng: -73.88, accuracyM: 25.5, candidates: [cand('A', 1), cand('B', 40)], anchors: const []).ambiguous, isTrue);
    });
    test('parking-side trust: an untrusted fix never reports a confident result', () {
      final f = FusionMath.fuse(lat: 40.85, lng: -73.88, accuracyM: 5, candidates: [cand('A', 1), cand('B', 40)], anchors: const [], mocked: true);
      expect(f.confidence, lessThanOrEqualTo(0.3));
    });
    test('no candidates yields no segment', () {
      final f = FusionMath.fuse(lat: 40.85, lng: -73.88, accuracyM: 5, candidates: const [], anchors: const []);
      expect(f.segment, isNull);
      expect(f.confidence, 0);
    });
  });

  group('AlarmPlanner', () {
    CurbVerdict verdict(DateTime? moveBy) => CurbVerdict(
          verdict: moveBy == null ? Verdict.allowed : Verdict.restricted,
          headline: 'x',
          findings: const [],
          governing: null,
          moveBy: moveBy,
          graceUntil: null,
          meterPlan: null,
          fits: true,
          usableFeet: 100,
          requiredFeet: 18,
          sweeperMythLocked: false,
        );

    ParkingSession session({DateTime? paidUntil, required DateTime started}) =>
        ParkingSession(id: 's', segmentId: 'S1', lat: 40.85, lng: -73.88, startedAt: started, source: SessionSource.manual, paidUntil: paidUntil);

    test('meter receipt produces 15 min, 5 min and expiry alarms in order', () {
      final now = wed(12);
      final exp = wed(13);
      final plan = AlarmPlanner.plan(
        session: session(paidUntil: NycClock.toInstant(exp), started: NycClock.toInstant(now)),
        verdict: verdict(null),
        permits: const [],
        wallNow: now,
      );
      final kinds = plan.map((a) => a.kind).toList();
      expect(kinds, containsAllInOrder([AlarmKind.meterWarn15, AlarmKind.meterWarn5, AlarmKind.meterExpired]));
      expect(plan.firstWhere((a) => a.kind == AlarmKind.meterWarn15).whenWall, wed(12, 45));
    });

    test('restriction start produces 60 / 15 / now alarms', () {
      final now = wed(12);
      final plan = AlarmPlanner.plan(
        session: session(started: NycClock.toInstant(now)),
        verdict: verdict(wed(18)),
        permits: const [],
        wallNow: now,
      );
      final kinds = plan.map((a) => a.kind).toSet();
      expect(kinds, containsAll([AlarmKind.moveWarn60, AlarmKind.moveWarn15, AlarmKind.moveNow]));
    });

    test('custom lead times move the 60/15 alerts', () {
      final now = wed(12);
      final plan = AlarmPlanner.plan(
        session: session(started: NycClock.toInstant(now)),
        verdict: verdict(wed(18)),
        permits: const [],
        wallNow: now,
        leadMin: 120,
        finalMin: 5,
      );
      expect(plan.firstWhere((a) => a.kind == AlarmKind.moveWarn60).whenWall, wed(16));
      expect(plan.firstWhere((a) => a.kind == AlarmKind.moveWarn15).whenWall, wed(17, 55));
    });

    test('alarms in the past are never scheduled', () {
      final now = wed(18, 1);
      final plan = AlarmPlanner.plan(
        session: session(started: NycClock.toInstant(now)),
        verdict: verdict(wed(18)),
        permits: const [],
        wallNow: now,
      );
      expect(plan.every((a) => a.whenWall.isAfter(now)), isTrue);
    });

    test('7-day guard alarms are always present for a fresh session', () {
      final now = wed(12);
      final plan = AlarmPlanner.plan(session: session(started: NycClock.toInstant(now)), verdict: verdict(null), permits: const [], wallNow: now);
      expect(plan.map((a) => a.kind), containsAll([AlarmKind.abandonedDay6, AlarmKind.abandonedFinal]));
    });
  });
}

void ticketReminderTests() {
  group('AlarmPlanner.planTicket', () {
    final issued = DateTime.utc(2026, 11, 2);
    test('schedules 14/3/1-day reminders at 9 AM before the 30-day penalty', () {
      final plan = AlarmPlanner.planTicket(summons: '123', issuedWall: issued, wallNow: DateTime.utc(2026, 11, 3));
      expect(plan.map((a) => a.kind), [AlarmKind.ticketDue14, AlarmKind.ticketDue3, AlarmKind.ticketDue1]);
      expect(plan.first.whenWall, DateTime.utc(2026, 11, 18, 9));
      expect(plan.last.whenWall, DateTime.utc(2026, 12, 1, 9));
    });
    test('skips reminders already in the past', () {
      final plan = AlarmPlanner.planTicket(summons: '123', issuedWall: issued, wallNow: DateTime.utc(2026, 11, 30));
      expect(plan.map((a) => a.kind), [AlarmKind.ticketDue1]);
    });
  });
}


void hearingTests() {
  test('hearing reminders: evening before and morning of', () {
    final plan = AlarmPlanner.planHearing(summons: '9', hearingWall: DateTime.utc(2026, 12, 15), wallNow: DateTime.utc(2026, 12, 1));
    expect(plan.map((a) => a.kind), [AlarmKind.hearingEve, AlarmKind.hearingMorning]);
    expect(plan.first.whenWall, DateTime.utc(2026, 12, 14, 19));
    expect(plan.last.whenWall, DateTime.utc(2026, 12, 15, 7));
  });
  test('DisputeInfo round-trips and closes on decision', () {
    final j = const DisputeInfo(stage: DisputeStage.won, note: 'sign obscured').toJson();
    final d = DisputeInfo.fromJson(j);
    expect(d.stage, DisputeStage.won);
    expect(d.stage.closed, isTrue);
    expect(DisputeInfo.fromJson(null).stage, DisputeStage.notStarted);
  });
}
