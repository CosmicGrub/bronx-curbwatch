import 'dart:io';

import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/vault/park_record.dart';
import 'package:flutter_test/flutter_test.dart';

VaultEntry _e(String id, VaultKind k, Map<String, Object?> d) => VaultEntry(id: id, kind: k, capturedAt: DateTime.utc(2026, 12, 6), rawText: '', data: d);

void main() {
  final data = <String, Object?>{
    'sessionId': 's1',
    'lat': 40.857412345,
    'lng': -73.884567891,
    'accuracyM': 6.2,
    'street': 'Grand Concourse',
    'side': 'East',
    'verdict': 'allowed',
    'uncertainty': 'noSignData',
    'packAgeDays': 12,
    'headline': 'No restriction found',
    'evaluatedAt': '2026-12-06T15:00:00.000Z',
    'mission': 'parkUnattended',
    'graceMinutes': 5,
    'dataRevision': '8-flood-flags-2026-12-03',
  };

  group('shareable copy', () {
    test('rounds the position to about 100 m and drops the exact fix and the session id', () {
      final s = ParkRecord.shareable(data);
      expect(s['approxLat'], 40.857);
      expect(s['approxLng'], -73.885);
      expect(s.containsKey('lat'), isFalse);
      expect(s.containsKey('lng'), isFalse);
      expect(s.containsKey('sessionId'), isFalse);
      expect(s.containsKey('accuracyM'), isFalse);
    });
    test('keeps what the app read and how sure it was, and always carries the disclaimer', () {
      final s = ParkRecord.shareable(data);
      expect(s['street'], 'Grand Concourse');
      expect(s['uncertainty'], 'noSignData');
      expect(s['disclaimer'], ParkRecord.disclaimer);
      expect(ParkRecord.disclaimer.toLowerCase(), contains('not proof'));
      expect(ParkRecord.disclaimer.toLowerCase(), contains('not legal advice'));
    });
    test('text copy has the rounded position and no exact digits', () {
      final t = ParkRecord.shareText(data);
      expect(t, contains('40.857, -73.885'));
      expect(t.contains('40.8574'), isFalse);
      expect(t, contains('how sure: noSignData'));
      expect(t, contains(ParkRecord.disclaimer));
    });
    test('a record with no position still shares without crashing', () {
      final s = ParkRecord.shareable({'street': 'X'});
      expect(s.containsKey('approxLat'), isFalse);
      expect(ParkRecord.shareText({'street': 'X'}), contains('street: X'));
    });
  });

  group('replay inputs and shredding', () {
    test('dataFor saves the replay inputs: when, which mission, and the grace setting', () {
      final s = ParkingSession(id: 's9', segmentId: 'seg', lat: 40.85, lng: -73.88, startedAt: DateTime.utc(2026, 12, 6, 15), source: SessionSource.manual);
      final d = ParkRecord.dataFor(session: s, segment: null, verdict: null, accuracyM: 7, method: 'gpsOnly', ambiguous: false, dataRevision: 'r1', evaluatedAt: DateTime.utc(2026, 12, 6, 15, 0, 2), mission: 'parkUnattended');
      expect(d['evaluatedAt'], '2026-12-06T15:00:02.000Z');
      expect(d['mission'], 'parkUnattended');
      expect(d['graceMinutes'], RuleEvaluator.graceMinutes);
    });
    test('shared copies never carry the session id, accuracy, parked-at time or move-by time', () {
      final withTimes = {...data, 'moveBy': '2026-12-07T08:00:00'};
      final s = ParkRecord.shareable(withTimes);
      for (final k in const ['sessionId', 'accuracyM', 'evaluatedAt', 'moveBy', 'lat', 'lng']) {
        expect(s.containsKey(k), isFalse, reason: k);
      }
      final t = ParkRecord.shareText(withTimes);
      for (final bad in const ['s1', '2026-12-06T15', '2026-12-07T08', '6.2']) {
        expect(t.contains(bad), isFalse, reason: bad);
      }
    });
    test('forSession picks the record and the spot photos of one session only', () {
      final all = [
        _e('a', VaultKind.parkRecord, {'sessionId': 's1'}),
        _e('b', VaultKind.spotPhoto, {'sessionId': 's1'}),
        _e('c', VaultKind.parkRecord, {'sessionId': 's2'}),
        _e('d', VaultKind.summons, {}),
      ];
      expect(ParkRecord.forSession(all, 's1').map((e) => e.id), ['a', 'b']);
      expect(ParkRecord.forSession(all, 'zzz'), isEmpty);
    });
  });

  group('shred wiring (source-level, until a widget harness for the vault exists)', () {
    final src = File('lib/features/vault/receipt_vault_screen.dart').readAsStringSync();
    final body = src.substring(src.indexOf('Future<void> _shredSession'), src.indexOf('Future<void> _delete(VaultEntry e)'));
    test('asks first, refuses an active session, removes photo files before rows, and deletes the session row', () {
      expect(body.contains('Shred this session?'), isTrue);
      expect(body.contains('c.session?.id == sid'), isTrue);
      expect(body.indexOf('PhotoVault.instance.delete') < body.indexOf('c.db.deleteVault'), isTrue);
      expect(body.contains('c.db.deleteSession(sid)'), isTrue);
      expect(body.contains('finally'), isTrue);
    });
  });
}
