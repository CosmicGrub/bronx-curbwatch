// Tests for the services extracted from SessionController (audit item A2).
import 'dart:convert';
import 'dart:io';

import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart' show Citations;
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/session/closures_service.dart';
import 'package:bronx_curbwatch/core/session/community_reports_service.dart';
import 'package:bronx_curbwatch/core/session/pack_sync_service.dart';
import 'package:bronx_curbwatch/core/session/paper_sign_rules.dart';
import 'package:bronx_curbwatch/core/storage/device_profile_repository.dart' show SecretStore;
import 'package:bronx_curbwatch/core/sync/curbwatch_api.dart';
import 'package:bronx_curbwatch/core/sync/manifest_signature.dart';
import 'package:bronx_curbwatch/core/sync/nyc_open_data.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fake_session.dart';
import 'helpers.dart';

class _SyncDb extends CountingDb {
  Map<String, String> meta = {};
  File? installed;
  @override
  Future<Map<String, String>> packMeta() async => meta;
  @override
  Future<void> installPack(File downloaded) async => installed = downloaded;
}

class _Api implements CurbWatchApi {
  _Api({this.manifest, this.manifestError});
  List<PackInfo>? manifest;
  Object? manifestError;
  final posted = <List<String>>[];
  final tokens = <String?>[];
  int registered = 0;
  @override
  Future<List<PackInfo>> fetchManifest() async {
    if (manifestError != null) throw manifestError!;
    return manifest!;
  }

  @override
  Future<File> downloadPack(PackInfo pack, File target) async => target;
  @override
  Future<String?> registerInstall(String installId) async {
    registered++;
    return 'issued-for-$installId';
  }

  @override
  Future<ReportOutcome> postReportOutcome(String segmentId, String kind, String installId, {String? token}) async {
    posted.add([segmentId, kind, installId]);
    tokens.add(token);
    return ReportOutcome.accepted;
  }

  @override
  Future<List<CommunityReport>> reportsFor(String segmentId) async => [CommunityReport('sign_missing', 3)];
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('api.${invocation.memberName}');
}

class _MemSecrets implements SecretStore {
  final m = <String, String>{};
  @override
  Future<String?> read(String key) async => m[key];
  @override
  Future<void> write(String key, String value) async => m[key] = value;
  @override
  Future<void> delete(String key) async => m.remove(key);
}

VaultEntry _sign(String id, {String seg = 'S1', DateTime? from, DateTime? to, int days = 0x7F}) => VaultEntry(
      id: id,
      kind: VaultKind.paperSign,
      capturedAt: DateTime.utc(2026, 12, 1),
      rawText: 'NO   PARKING\nTHU',
      data: {
        'segmentId': seg,
        'tempSign': {
          'validFrom': from?.toIso8601String(),
          'validTo': to?.toIso8601String(),
          'category': RuleCategory.noParking.dbName,
          'daysMask': days,
          'startMin': 480,
          'endMin': 1080,
        },
      },
    );

PackInfo _pack(String? builtAt) => PackInfo(boroCode: 'B', boroName: 'Bronx', bytes: 1, sha256: 'x', downloadPath: '/p', builtAt: builtAt);

void main() {
  group('PaperSignRules', () {
    test('a sign valid today becomes a dated rule with the citation and cleaned text', () {
      final m = PaperSignRules.build([_sign('a', from: wed(0), to: DateTime.utc(2026, 12, 4))], wed(12), const Duration(hours: 3));
      expect(m.keys, ['S1']);
      final r = m['S1']!.single;
      expect(r.ruleId, 'tmp-a');
      expect(r.category, RuleCategory.noParking);
      expect(r.rawText, startsWith(Citations.tempSign));
      expect(r.rawText, contains('NO PARKING THU'));
      expect(r.daysMask & (1 << (wed(12).weekday - 1)), isNonZero, reason: 'Wednesday is within the printed dates');
    });

    test('expired signs, signs starting beyond the horizon and malformed entries are ignored', () {
      final m = PaperSignRules.build([
        _sign('old', to: DateTime.utc(2026, 12, 1)),
        _sign('later', from: DateTime.utc(2026, 12, 20), to: DateTime.utc(2026, 12, 21)),
        VaultEntry(id: 'bad', kind: VaultKind.paperSign, capturedAt: DateTime.utc(2026), rawText: '', data: const {}),
      ], wed(12), const Duration(hours: 3));
      expect(m, isEmpty);
    });

    test('the weekday mask is limited to the printed dates', () {
      // valid only on Friday 4 Dec; evaluated Wednesday with a 3-day horizon reaching Friday
      final m = PaperSignRules.build([_sign('fri', from: DateTime.utc(2026, 12, 4), to: DateTime.utc(2026, 12, 4, 23, 59))], wed(12), const Duration(days: 3));
      expect(m['S1']!.single.daysMask, 1 << (DateTime.friday - 1));
    });
  });

  group('ClosuresService', () {
    test('a fresh cache is loaded without touching the network', () async {
      final db = CountingDb();
      db.settings[ClosuresService.closuresAtKey] = DateTime.now().toUtc().toIso8601String();
      db.settings[ClosuresService.closuresKey] = jsonEncode([
        {'street': 'GRAND CONCOURSE', 'from': 'A', 'to': 'B', 'start': '2026-12-01T00:00:00', 'end': '2026-12-31T00:00:00', 'purpose': 'ROADWAY', 'lat': 40.85, 'lng': -73.9},
      ]);
      var calls = 0;
      final svc = ClosuresService(db: db, openData: NycOpenData(client: MockClient((_) async {
        calls++;
        return http.Response('[]', 200);
      })));
      await svc.refresh();
      expect(calls, 0);
      expect(svc.closures, hasLength(1));
    });

    test('a stale cache is refreshed and the result is cached', () async {
      final db = CountingDb();
      final svc = ClosuresService(db: db, openData: NycOpenData(client: MockClient((_) async => http.Response('[]', 200))));
      await svc.refresh();
      expect(db.settings[ClosuresService.closuresKey], '[]');
      expect(db.settings[ClosuresService.closuresAtKey], isNotNull);
    });

    test('offline keeps what is cached and never throws', () async {
      final db = CountingDb();
      final svc = ClosuresService(db: db, openData: NycOpenData(client: MockClient((_) async => throw const SocketException('offline'))));
      await svc.refresh(force: true);
      expect(svc.closures, isEmpty);
    });
  });

  group('CommunityReportsService', () {
    test('creates one install token, reuses it and sends it with the report', () async {
      final db = CountingDb();
      final api = _Api();
      final svc = CommunityReportsService(db: db, api: api, secrets: _MemSecrets());
      expect(await svc.report('S1', 'sign_missing'), 'accepted');
      expect(await svc.report('S2', 'rule_wrong'), 'accepted');
      expect(api.posted, hasLength(2));
      expect(api.posted[0][2], api.posted[1][2]);
      expect(api.posted[0][2].length, greaterThanOrEqualTo(8));
      expect(db.settings[CommunityReportsService.installIdKey], api.posted[0][2]);
      expect(api.registered, 1, reason: 'registered once, then the stored token is reused');
      expect(api.tokens, everyElement('issued-for-${api.posted[0][2]}'));
      expect((await svc.forSegment('S1')).single.count, 3);
    });

    test('a too-short stored token is replaced', () async {
      final db = CountingDb()..settings['install_id'] = 'abc';
      final id = await CommunityReportsService(db: db, api: _Api(), secrets: _MemSecrets()).installId();
      expect(id.length, greaterThan(8));
    });
  });

  group('PackSyncService', () {
    Future<String> tmp() async => Directory.systemTemp.path;

    test('no Bronx pack on the server', () async {
      final r = await PackSyncService(db: _SyncDb(), api: _Api(manifest: const [])).sync(tempDir: tmp);
      expect(r.message, 'Server has no Bronx pack yet.');
      expect(r.installed, isFalse);
    });

    test('already up to date', () async {
      final db = _SyncDb()..meta = {'built_at': '2026-12-01T00:00:00Z', 'source': 'nyc'};
      final r = await PackSyncService(db: db, api: _Api(manifest: [_pack('2026-12-01T00:00:00Z')])).sync(tempDir: tmp);
      expect(r.message, contains('up to date'));
      expect(db.installed, isNull);
    });

    test('a newer pack is downloaded and installed', () async {
      final db = _SyncDb()..meta = {'built_at': '2026-11-01T00:00:00Z', 'source': 'nyc'};
      final r = await PackSyncService(db: db, api: _Api(manifest: [_pack('2026-12-01T00:00:00Z')])).sync(tempDir: tmp);
      expect(r.installed, isTrue);
      expect(r.message, contains('Installed Bronx pack built 2026-12-01'));
      expect(db.installed, isNotNull);
    });

    test('a bad manifest signature installs nothing and says so calmly', () async {
      final db = _SyncDb();
      final r = await PackSyncService(db: db, api: _Api(manifestError: ManifestSignatureException('bad sig'))).sync(tempDir: tmp);
      expect(r.message, 'Update check failed. Your current data is unchanged.');
      expect(db.installed, isNull);
    });

    test('rate limit and generic failures give calm messages without raw exceptions', () async {
      final busy = await PackSyncService(db: _SyncDb(), api: _Api(manifestError: RateLimitedException(const Duration(seconds: 90)))).sync(tempDir: tmp);
      expect(busy.message, 'The server is busy. Try again in 2 min.');
      final off = await PackSyncService(db: _SyncDb(), api: _Api(manifestError: const SocketException('x'))).sync(tempDir: tmp);
      expect(off.message, contains('Could not reach the update server'));
      final odd = await PackSyncService(db: _SyncDb(), api: _Api(manifestError: StateError('secret internals'))).sync(tempDir: tmp);
      expect(odd.message, isNot(contains('secret internals')));
      expect(odd.message, contains('Your current data is unchanged'));
    });
  });

  group('SessionController keeps its public API', () {
    test('closures getter/setter, reportCurb and communityReports delegate', () async {
      final api = _Api();
      final c = fakeSession(api: api);
      expect(await c.communityReports('S1'), isEmpty, reason: 'sharing is opt-in (0.8.1): off means no server lookup');
      await c.settings.update((v) => v.copyWith(shareDepartures: true));
      expect(c.closures, isEmpty);
      final cl = NycClosure(street: 'S', fromStreet: 'A', toStreet: 'B', start: DateTime.utc(2026), end: DateTime.utc(2027), purpose: 'ROADWAY', lat: 1, lng: 2);
      c.closures = [cl];
      expect(c.closures, [cl]);
      expect(c.openData, isA<NycOpenData>());
      expect(await c.reportCurb('S1', 'sign_missing'), 'accepted');
      expect((await c.communityReports('S1')).single.kind, 'sign_missing');
      expect(await c.buildTempRules(wed(12), const Duration(hours: 3)), isEmpty);
    });
  });
}
