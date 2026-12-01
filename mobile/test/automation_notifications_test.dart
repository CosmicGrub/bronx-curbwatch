import 'package:bronx_curbwatch/core/notifications/prompt_notifier.dart';
import 'package:bronx_curbwatch/core/sync/nyc_open_data.dart';
import 'package:bronx_curbwatch/core/sync/plate_watch.dart';
import 'package:flutter_test/flutter_test.dart';

OpenSummons summons(String n, {double due = 65, String violation = 'NO PARKING-STREET CLEANING'}) => OpenSummons(
      summonsNumber: n, violation: violation, issued: DateTime.utc(2026, 11, 20), fine: due, penalty: 0, interest: 0, reduction: 0,
      paid: 0, amountDue: due, status: 'HEARING HELD-NOT GUILTY', county: 'BX', agency: 'TRAFFIC',
    );

class FakeEnv implements PlateWatchEnv {
  final Map<String, String> settings = {};
  ({String plate, String state})? plate = (plate: 'abc 1234', state: 'ny');
  List<OpenSummons> result = [];
  Object? lookupError;
  final List<(String, String)> notes = [];
  int lookups = 0;

  @override
  Future<String?> getSetting(String key) async => settings[key];
  @override
  Future<void> setSetting(String key, String value) async => settings[key] = value;
  @override
  Future<({String plate, String state})?> savedPlate() async => plate;
  @override
  Future<List<OpenSummons>> lookup(String plate, String state) async {
    lookups++;
    if (lookupError != null) throw lookupError!;
    return result;
  }

  @override
  Future<void> notify(String title, String body) async => notes.add((title, body));
  @override
  DateTime now() => DateTime.utc(2026, 12, 1, 12);
}

void main() {
  regressionTests();
  group('PlateWatchDiff', () {
    const key = 'NY:ABC1234';

    test('first run is a silent baseline of open summonses only', () {
      final r = PlateWatchDiff.diff(plateKey: key, storedJson: null, current: [summons('1'), summons('2', due: 0), summons('3')]);
      expect(r.baselined, isTrue);
      expect(r.newOpen, isEmpty);
      expect(r.nextSeenJson, contains('"1"'));
      expect(r.nextSeenJson, contains('"3"'));
      expect(r.nextSeenJson, isNot(contains('"2"')));
    });

    test('only unseen open summonses are new', () {
      final base = PlateWatchDiff.diff(plateKey: key, storedJson: null, current: [summons('1')]);
      final r = PlateWatchDiff.diff(plateKey: key, storedJson: base.nextSeenJson, current: [summons('1'), summons('9')]);
      expect(r.baselined, isFalse);
      expect(r.newOpen.map((s) => s.summonsNumber), ['9']);
      final r2 = PlateWatchDiff.diff(plateKey: key, storedJson: r.nextSeenJson, current: [summons('1'), summons('9')]);
      expect(r2.newOpen, isEmpty, reason: 'not reported twice');
    });

    test('paid (not open) new summons does not notify', () {
      final base = PlateWatchDiff.diff(plateKey: key, storedJson: null, current: []);
      final r = PlateWatchDiff.diff(plateKey: key, storedJson: base.nextSeenJson, current: [summons('5', due: 0)]);
      expect(r.newOpen, isEmpty);
    });

    test('duplicate rows in the response yield one notification entry', () {
      final base = PlateWatchDiff.diff(plateKey: key, storedJson: null, current: []);
      final r = PlateWatchDiff.diff(plateKey: key, storedJson: base.nextSeenJson, current: [summons('7'), summons('7')]);
      expect(r.newOpen, hasLength(1));
    });

    test('a different plate resets to a silent baseline', () {
      final base = PlateWatchDiff.diff(plateKey: 'NY:OLD1', storedJson: null, current: [summons('1')]);
      final r = PlateWatchDiff.diff(plateKey: key, storedJson: base.nextSeenJson, current: [summons('1'), summons('2')]);
      expect(r.baselined, isTrue);
      expect(r.newOpen, isEmpty);
    });

    test('corrupt stored state is treated as a first run', () {
      for (final bad in ['', 'not json', '[]', '{"plate":1,"seen":[]}', '{"plate":"NY:ABC1234"}']) {
        final r = PlateWatchDiff.diff(plateKey: key, storedJson: bad, current: [summons('1')]);
        expect(r.baselined, isTrue, reason: bad);
        expect(r.newOpen, isEmpty);
      }
    });

    test('seen list is capped, keeping the most recent', () {
      final many = [for (var i = 0; i < 600; i++) summons('S$i')];
      final base = PlateWatchDiff.diff(plateKey: key, storedJson: null, current: many.sublist(0, 10));
      final r = PlateWatchDiff.diff(plateKey: key, storedJson: base.nextSeenJson, current: many);
      expect(r.newOpen, hasLength(590));
      expect(RegExp('"S').allMatches(r.nextSeenJson).length, PlateWatchDiff.maxSeen);
      expect(r.nextSeenJson, contains('"S599"'));
    });

    test('plateKey sanitises and upper-cases', () {
      expect(PlateWatchDiff.plateKey('abc-1234', 'ny'), 'NY:ABC1234');
    });
  });

  group('PlateWatchRunner', () {
    late FakeEnv env;
    setUp(() {
      env = FakeEnv()
        ..settings[plateWatchSettingKey] = '1'
        ..settings[plateLookupConsentKey] = '1';
    });

    test('does nothing when the switch is off (no network call)', () async {
      env.settings[plateWatchSettingKey] = '0';
      expect(await PlateWatchRunner(env).run(), PlateWatchOutcome.skippedDisabled);
      expect(env.lookups, 0);
    });

    test('requires the existing plate-lookup consent', () async {
      env.settings.remove(plateLookupConsentKey);
      expect(await PlateWatchRunner(env).run(), PlateWatchOutcome.skippedNoConsent);
      expect(env.lookups, 0);
    });

    test('requires a saved plate', () async {
      env.plate = null;
      expect(await PlateWatchRunner(env).run(), PlateWatchOutcome.skippedNoPlate);
      env.plate = (plate: '   ', state: 'NY');
      expect(await PlateWatchRunner(env).run(), PlateWatchOutcome.skippedNoPlate);
      expect(env.lookups, 0);
    });

    test('baseline, then notifies only about new summonses, persisting state', () async {
      env.result = [summons('1')];
      final r = PlateWatchRunner(env);
      expect(await r.run(), PlateWatchOutcome.baselined);
      expect(env.notes, isEmpty);
      expect(await r.run(), PlateWatchOutcome.noNew);
      env.result = [summons('1'), summons('2', due: 115)];
      expect(await r.run(), PlateWatchOutcome.notified);
      expect(env.notes, hasLength(1));
      expect(env.notes.single.$2, contains('2'));
      expect(await r.run(), PlateWatchOutcome.noNew);
      expect(env.settings[plateWatchLastRunKey], isNotNull);
    });

    test('lookup failure keeps state and reports failed (retry)', () async {
      env.result = [summons('1')];
      await PlateWatchRunner(env).run();
      final before = env.settings[plateWatchSeenKey];
      env.lookupError = Exception('offline');
      expect(await PlateWatchRunner(env).run(), PlateWatchOutcome.failed);
      expect(env.settings[plateWatchSeenKey], before);
      expect(env.notes, isEmpty);
    });
  });

  group('PromptPayload', () {
    test('round-trips', () {
      const p = PromptPayload(kind: PromptKind.parkHere, segmentId: 'B123', lat: 40.85, lng: -73.88);
      final d = PromptPayload.tryDecode(p.encode())!;
      expect(d.kind, PromptKind.parkHere);
      expect(d.segmentId, 'B123');
      expect(d.lat, 40.85);
      expect(d.lng, -73.88);
      expect(d.sessionId, isNull);
      final e = PromptPayload.tryDecode(const PromptPayload(kind: PromptKind.endSession, sessionId: 'abc').encode())!;
      expect(e.kind, PromptKind.endSession);
      expect(e.sessionId, 'abc');
    });

    test('ignores foreign and corrupt payloads', () {
      expect(PromptPayload.tryDecode(null), isNull);
      expect(PromptPayload.tryDecode('session:abc:meterWarn15'), isNull);
      expect(PromptPayload.tryDecode('curbprompt:{bad'), isNull);
      expect(PromptPayload.tryDecode('curbprompt:[]'), isNull);
      expect(PromptPayload.tryDecode('curbprompt:{"k":"nope"}'), isNull);
    });
  });

  group('PromptText', () {
    test('park prompt carries the verdict, street, move-by and side warning', () {
      final t = PromptText.parkHere(
        street: 'E 153 St', side: 'North', verdict: 'restricted', headline: 'Street cleaning Tue 9-10:30 AM', moveByLabel: '9:00 AM', ambiguousSide: true,
      );
      expect(t.title, 'Park here? Parking here has limits');
      expect(t.body, contains('E 153 St, North curb.'));
      expect(t.body, contains('Move by 9:00 AM.'));
      expect(t.body, contains('Side is uncertain'));
    });

    test('titles per verdict', () {
      String title(String v) => PromptText.parkHere(street: 's', side: 'n', verdict: v, headline: 'x.').title;
      expect(title('allowed'), contains('looks OK'));
      expect(title('forbidden'), contains('No parking'));
    });

    test('end-session wording differs by reason', () {
      expect(PromptText.endSession(street: 'Main St', carReconnected: true).body, contains('reconnected'));
      expect(PromptText.endSession(street: 'Main St', carReconnected: false).body, contains('driving again'));
    });

    test('summons notification: single and multiple', () {
      final one = PromptText.newSummonses([summons('123', due: 65)]);
      expect(one.body, contains('123'));
      expect(one.body, contains('65.00'));
      final many = PromptText.newSummonses([summons('1', due: 65), summons('2', due: 115)]);
      expect(many.title, startsWith('2 new'));
      expect(many.body, contains('180.00'));
    });
  });
}

class _Http429 implements Exception {
  @override
  String toString() => 'ClientException: plate lookup 429, uri=x';
}

void regressionTests() {
  group('plate watch error handling', () {
    test('classifyLookupError', () {
      expect(classifyLookupError(ArgumentError('Enter a valid plate and 2-letter state')), PlateWatchOutcome.skippedNoPlate);
      expect(classifyLookupError(_Http429()), PlateWatchOutcome.rateLimited);
      expect(classifyLookupError(Exception('plate lookup 403')), PlateWatchOutcome.rejected);
      expect(classifyLookupError(Exception('plate lookup 408')), PlateWatchOutcome.failed);
      expect(classifyLookupError(Exception('plate lookup 503')), PlateWatchOutcome.failed);
      expect(classifyLookupError(Exception('SocketException')), PlateWatchOutcome.failed);
    });

    test('validatedPlate rejects a bad state or empty plate up front', () {
      expect(validatedPlate((plate: 'abc-123', state: 'ny')), (plate: 'ABC123', state: 'NY'));
      expect(validatedPlate((plate: 'ABC123', state: 'N')), isNull);
      expect(validatedPlate((plate: 'ABC123', state: 'NYC')), isNull);
      expect(validatedPlate((plate: 'ABC123', state: '')), isNull);
      expect(validatedPlate(null), isNull);
    });

    test('runner: bad state makes no network call and does not retry', () async {
      final env = FakeEnv()
        ..settings[plateWatchSettingKey] = '1'
        ..settings[plateLookupConsentKey] = '1'
        ..plate = (plate: 'ABC123', state: 'X');
      expect(await PlateWatchRunner(env).run(), PlateWatchOutcome.skippedNoPlate);
      expect(env.lookups, 0);
    });

    test('runner: 429 skips the cycle without touching state', () async {
      final env = FakeEnv()
        ..settings[plateWatchSettingKey] = '1'
        ..settings[plateLookupConsentKey] = '1'
        ..lookupError = _Http429();
      expect(await PlateWatchRunner(env).run(), PlateWatchOutcome.rateLimited);
      expect(env.settings[plateWatchSeenKey], isNull);
      expect(env.notes, isEmpty);
    });
  });

  group('TapDeduper', () {
    test('drops the duplicate within the window, allows it after', () {
      var now = DateTime.utc(2026, 12, 1, 12);
      final d = TapDeduper(clock: () => now);
      expect(d.firstTime(id: 1, actionId: 'park', payload: 'p'), isTrue);
      expect(d.firstTime(id: 1, actionId: 'park', payload: 'p'), isFalse);
      expect(d.firstTime(id: 1, actionId: 'dismiss', payload: 'p'), isTrue, reason: 'different action');
      expect(d.firstTime(id: 1, actionId: 'park', payload: 'q'), isTrue, reason: 'different payload');
      now = now.add(const Duration(seconds: 6));
      expect(d.firstTime(id: 1, actionId: 'park', payload: 'p'), isTrue, reason: 'a genuine later tap');
    });
  });

  group('prompt wording', () {
    test('odds line and nearest legal line keep the estimate caveat', () {
      expect(PromptText.oddsLine('Easy'), contains('Easy'));
      expect(PromptText.oddsLine('Easy'), contains('estimate, not live availability'));
      final n = PromptText.nearestLegalLine(street: 'Main St', walkLabel: '~3 min walk', likelihoodLabel: 'Moderate');
      expect(n, 'Nearest legal curb: Main St, ~3 min walk, Moderate (estimate, not live availability).');
    });

    test('extraLine is appended to the body', () {
      final t = PromptText.parkHere(street: 's', side: 'N', verdict: 'forbidden', headline: 'No standing', extraLine: PromptText.oddsLine('Hard'));
      expect(t.body, contains('Odds of finding a spot here: Hard'));
    });
  });
}
