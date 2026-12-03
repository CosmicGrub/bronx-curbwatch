// ignore_for_file: deprecated_member_use
// Security hardening (research/SECURITY_PLAN.md findings 4, 5, 7, 8): install-token reports, fail-closed wipe.
// Manifest/override fail-closed tests live in manifest_signature_test.dart and freshness_guard_test.dart.
import 'dart:convert';

import 'dart:io';

import 'package:bronx_curbwatch/core/automotive/automotive_bridge.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/privacy/data_wipe.dart';
import 'package:bronx_curbwatch/core/privacy/photo_vault.dart';
import 'package:bronx_curbwatch/core/privacy/privacy_source.dart';
import 'package:bronx_curbwatch/core/privacy/secure_screen.dart';
import 'package:flutter/material.dart';
import 'package:bronx_curbwatch/core/session/community_reports_service.dart';
import 'package:bronx_curbwatch/core/storage/device_profile_repository.dart' show DeviceProfileRepository, SecretStore;
import 'package:bronx_curbwatch/core/storage/local_curb_db.dart';
import 'package:bronx_curbwatch/core/sync/curbwatch_api.dart';
import 'package:bronx_curbwatch/core/sync/manifest_signature.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite/sqflite.dart';

import 'fake_session.dart';

class _MemSecrets implements SecretStore {
  final m = <String, String>{};
  bool failDelete = false;
  @override
  Future<String?> read(String key) async => m[key];
  @override
  Future<void> write(String key, String value) async => m[key] = value;
  @override
  Future<void> delete(String key) async {
    if (failDelete) throw StateError('keystore down');
    m.remove(key);
  }
}

/// Scriptable API: [registerResults] and [outcomes] are consumed in order; the last entry repeats.
class _ScriptApi implements CurbWatchApi {
  _ScriptApi({List<String?>? register, List<ReportOutcome>? outcomes})
      : registerResults = register ?? ['tok-1', 'tok-2', 'tok-3'],
        outcomes = outcomes ?? [ReportOutcome.accepted];
  final List<String?> registerResults;
  final List<ReportOutcome> outcomes;
  int registerCalls = 0;
  final posts = <({String seg, String kind, String id, String? token})>[];

  @override
  Future<String?> registerInstall(String installId) async {
    final r = registerResults[registerCalls < registerResults.length ? registerCalls : registerResults.length - 1];
    registerCalls++;
    return r;
  }

  @override
  Future<ReportOutcome> postReportOutcome(String segmentId, String kind, String installId, {String? token}) async {
    posts.add((seg: segmentId, kind: kind, id: installId, token: token));
    final i = posts.length - 1;
    return outcomes[i < outcomes.length ? i : outcomes.length - 1];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('api.${invocation.memberName}');
}

class _Clock {
  DateTime t = DateTime.utc(2026, 12, 2, 12);
  DateTime call() => t;
  void advance(Duration d) => t = t.add(d);
}

http.Response _r(int s, {String body = '{}'}) => http.Response(body, s);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('CurbWatchApi install token', () {
    CurbWatchApi api(Future<http.Response> Function(http.Request) h) =>
        CurbWatchApi(baseUrl: 'https://api.example', client: MockClient(h), verifier: ManifestVerifier(const [], allowUnsigned: true), retryJitter: 0);

    test('registerInstall posts only the install id and returns the token', () async {
      late http.Request seen;
      final a = api((req) async {
        seen = req;
        return _r(201, body: jsonEncode({'install_id': 'abcdefgh', 'token': 'v1.abcdefgh'}));
      });
      expect(await a.registerInstall('abcdefgh'), 'v1.abcdefgh');
      expect(seen.method, 'POST');
      expect(seen.url.path, '/v1/installs');
      expect(jsonDecode(seen.body), {'install_id': 'abcdefgh'});
    });

    test('registerInstall gives null (never throws) for 503, 429, garbage and network errors', () async {
      for (final h in <Future<http.Response> Function(http.Request)>[
        (_) async => _r(503),
        (_) async => _r(429, body: '{"detail":"daily registration limit reached for this network"}'),
        (_) async => _r(201, body: 'not json'),
        (_) async => _r(201, body: '{"token":""}'),
        (_) async => throw http.ClientException('offline'),
      ]) {
        expect(await api(h).registerInstall('abcdefgh'), isNull);
      }
    });

    test('a throttled registration is not retried until the wait has passed', () async {
      var calls = 0;
      final a = api((_) async {
        calls++;
        return http.Response('{"detail":"rate limit exceeded"}', 429, headers: {'retry-after': '30'});
      });
      expect(await a.registerInstall('abcdefgh'), isNull);
      expect(await a.registerInstall('abcdefgh'), isNull);
      expect(calls, 1);
    });

    test('postReportOutcome sends X-Install-Token and maps 202, 401, 422, 5xx, offline', () async {
      final headers = <Map<String, String>>[];
      var status = 202;
      var offline = false;
      final a = api((req) async {
        headers.add(req.headers);
        if (offline) throw http.ClientException('offline');
        return _r(status);
      });
      expect(await a.postReportOutcome('S1', 'rule_wrong', 'abcdefgh', token: 'v1.tok'), ReportOutcome.accepted);
      expect(headers.single['X-Install-Token'], 'v1.tok');
      status = 401;
      expect(await a.postReportOutcome('S1', 'rule_wrong', 'abcdefgh', token: 'v1.old'), ReportOutcome.unauthorized);
      status = 422;
      expect(await a.postReportOutcome('S1', 'rule_wrong', 'abcdefgh', token: 'v1.tok'), ReportOutcome.rejected);
      for (final s in [500, 503]) {
        status = s;
        expect(await a.postReportOutcome('S1', 'rule_wrong', 'abcdefgh', token: 'v1.tok'), ReportOutcome.transient, reason: '$s');
      }
      offline = true;
      expect(await a.postReportOutcome('S1', 'rule_wrong', 'abcdefgh', token: 'v1.tok'), ReportOutcome.transient);
    });

    test('without a token no header is sent; the legacy postReport still maps to null for failures', () async {
      final headers = <Map<String, String>>[];
      var status = 202;
      final a = api((req) async {
        headers.add(req.headers);
        return _r(status);
      });
      expect(await a.postReport('S1', 'rule_wrong', 'abcdefgh'), 'accepted');
      expect(headers.single.containsKey('X-Install-Token'), isFalse);
      status = 503;
      expect(await a.postReport('S1', 'rule_wrong', 'abcdefgh'), isNull);
    });
  });

  group('CommunityReportsService: token, re-register once, offline queue', () {
    late CountingDb db;
    late _MemSecrets secrets;
    late _Clock clock;
    setUp(() {
      db = CountingDb();
      secrets = _MemSecrets();
      clock = _Clock();
    });
    CommunityReportsService svc(_ScriptApi api) => CommunityReportsService(db: db, api: api, secrets: secrets, now: clock.call);

    test('registers once, keeps the token in the secure store (never in the database) and sends it on every report', () async {
      final api = _ScriptApi();
      final s = svc(api);
      expect(await s.report('S1', 'sign_missing'), 'accepted');
      expect(await s.report('S2', 'rule_wrong'), 'accepted');
      expect(api.registerCalls, 1);
      expect(api.posts.map((p) => p.token), ['tok-1', 'tok-1']);
      final id = await s.installId();
      expect(secrets.m[CommunityReportsService.storageEntry], '$id|tok-1');
      expect(db.settings.values.any((v) => v.contains('tok-1')), isFalse, reason: 'the token must not be in SQLite');
    });

    test('the install id rotates after 30 days, registers fresh, and the old token is never sent with the new id', () async {
      final api = _ScriptApi();
      final s = svc(api);
      expect(await s.report('S1', 'sign_missing'), 'accepted');
      final first = await s.installId();
      expect(await s.installId(), first, reason: 'stable inside the window');
      clock.advance(const Duration(days: 29, hours: 23));
      expect(await s.installId(), first);
      clock.advance(const Duration(hours: 2));
      final second = await s.installId();
      expect(second, isNot(first));
      expect(await s.report('S2', 'rule_wrong'), 'accepted');
      expect(api.registerCalls, 2, reason: 'a new id needs its own token');
      expect(api.posts.last.token, 'tok-2');
      expect(secrets.m[CommunityReportsService.storageEntry], '$second|tok-2');
    });

    test('an id from before rotation existed gets a start time now, and a clock that moved backwards does not freeze rotation', () async {
      final api = _ScriptApi();
      final s = svc(api);
      await db.setSetting(CommunityReportsService.installIdKey, 'legacy-id-12345');
      expect(await s.installId(), 'legacy-id-12345');
      expect(db.settings[CommunityReportsService.installIdBornKey], isNotNull);
      clock.advance(const Duration(days: -3));
      expect(await s.installId(), 'legacy-id-12345');
      clock.advance(const Duration(days: 31));
      expect(await s.installId(), isNot('legacy-id-12345'));
    });

    test('a 401 re-registers exactly once and retries exactly once', () async {
      final api = _ScriptApi(outcomes: [ReportOutcome.unauthorized, ReportOutcome.accepted]);
      final s = svc(api);
      expect(await s.report('S1', 'sign_missing'), 'accepted');
      expect(api.registerCalls, 2, reason: 'first registration plus one re-registration');
      expect(api.posts.map((p) => p.token), ['tok-1', 'tok-2']);
      expect(secrets.m[CommunityReportsService.storageEntry], endsWith('|tok-2'));
    });

    test('a second 401 gives up: no loop, no queueing of a request the server will keep refusing', () async {
      final api = _ScriptApi(outcomes: [ReportOutcome.unauthorized]);
      final s = svc(api);
      expect(await s.report('S1', 'sign_missing'), isNull);
      expect(api.registerCalls, 2);
      expect(api.posts, hasLength(2));
      expect(await s.queuedCount(), 0);
    });

    test('a permanently rejected report (422 unknown segment) is dropped, not queued', () async {
      final api = _ScriptApi(outcomes: [ReportOutcome.rejected]);
      final s = svc(api);
      expect(await s.report('NOPE', 'sign_missing'), isNull);
      expect(await s.queuedCount(), 0);
    });

    test('offline: the report is queued, and sent on the next flush', () async {
      final api = _ScriptApi(outcomes: [ReportOutcome.transient, ReportOutcome.accepted]);
      final s = svc(api);
      expect(await s.report('S1', 'sign_missing'), 'queued');
      expect(await s.queuedCount(), 1);
      final stored = jsonDecode(db.settings[CommunityReportsService.queueKey]!) as List;
      expect(stored.single.keys, unorderedEquals(['s', 'k', 't']), reason: 'segment id, kind and a minute stamp only');
      expect(await s.flushQueued(), 1);
      expect(await s.queuedCount(), 0);
      expect(api.posts.map((p) => p.seg), ['S1', 'S1']);
    });

    test('cannot register (offline/throttled): the report is queued and no unauthenticated post is made', () async {
      final api = _ScriptApi(register: [null]);
      final s = svc(api);
      expect(await s.report('S1', 'sign_missing'), 'queued');
      expect(api.posts, isEmpty);
      expect(await s.queuedCount(), 1);
    });

    test('a successful report also flushes older queued ones; flush stops at the first failure', () async {
      final api = _ScriptApi(outcomes: [
        ReportOutcome.transient, // S1 queued
        ReportOutcome.transient, // S2 queued
        ReportOutcome.accepted, // S3 ok
        ReportOutcome.accepted, // flush S1
        ReportOutcome.transient, // flush S2 fails: stop
      ]);
      final s = svc(api);
      expect(await s.report('S1', 'a'), 'queued');
      expect(await s.report('S2', 'b'), 'queued');
      expect(await s.report('S3', 'c'), 'accepted');
      expect(api.posts.map((p) => p.seg), ['S1', 'S2', 'S3', 'S1', 'S2']);
      expect(await s.queuedCount(), 1);
      expect(jsonDecode(db.settings[CommunityReportsService.queueKey]!).single['s'], 'S2');
    });

    test('daily/rate limits are reported as before and nothing is queued', () async {
      for (final o in [ReportOutcome.limited, ReportOutcome.slowDown]) {
        final api = _ScriptApi(outcomes: [o]);
        final r = await svc(api).report('S1', 'a');
        expect(r, o == ReportOutcome.limited ? 'limited' : 'slow_down');
      }
      expect(db.settings.containsKey(CommunityReportsService.queueKey), isFalse);
    });

    test('queue: deduplicated, capped at 25, entries older than 7 days dropped', () async {
      final api = _ScriptApi(outcomes: [ReportOutcome.transient]);
      final s = svc(api);
      await s.report('S1', 'a');
      await s.report('S1', 'a');
      expect(await s.queuedCount(), 1);
      for (var i = 0; i < 40; i++) {
        await s.report('SEG$i', 'a');
      }
      expect(await s.queuedCount(), CommunityReportsService.maxQueued);
      clock.t = clock.t.add(const Duration(days: 8));
      expect(await s.queuedCount(), 0);
    });

    test('flushQueued with an empty queue makes no request and creates no id', () async {
      final api = _ScriptApi();
      expect(await svc(api).flushQueued(), 0);
      expect(api.registerCalls, 0);
      expect(db.settings.containsKey(CommunityReportsService.installIdKey), isFalse);
    });

    test('a token issued for another install id is never used (after a wipe the id changes)', () async {
      final api = _ScriptApi();
      secrets.m[CommunityReportsService.storageEntry] = 'some-old-id|stale-token';
      final s = svc(api);
      expect(await s.report('S1', 'a'), 'accepted');
      expect(api.registerCalls, 1);
      expect(api.posts.single.token, 'tok-1');
    });

    test('clearInstallToken removes it, and a failing keystore is surfaced so the wipe can report it', () async {
      final s = svc(_ScriptApi());
      await s.report('S1', 'a');
      await s.clearInstallToken();
      expect(secrets.m, isEmpty);
      secrets.failDelete = true;
      await expectLater(s.clearInstallToken(), throwsStateError);
    });

    test('a damaged queue value is ignored, not fatal', () async {
      db.settings[CommunityReportsService.queueKey] = '{not json';
      final s = svc(_ScriptApi());
      expect(await s.queuedCount(), 0);
      expect(await s.report('S1', 'a'), 'accepted');
    });
  });

  group('AutomotiveBridge.wipeNativeData', () {
    const ch = MethodChannel('com.bronxcurbwatch/test_wipe');
    tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, null));
    void native(Future<Object?> Function(MethodCall) h) =>
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, h);

    test('true only when the native side confirms every store is empty', () async {
      native((_) async => true);
      expect(await AutomotiveBridge(channel: ch, hasNativeSide: () => true).wipeNativeData(), isTrue);
      native((_) async => false);
      expect(await AutomotiveBridge(channel: ch, hasNativeSide: () => true).wipeNativeData(), isFalse);
      native((_) async => null); // an old handler that returns nothing proves nothing
      expect(await AutomotiveBridge(channel: ch, hasNativeSide: () => true).wipeNativeData(), isFalse);
    });

    test('a native error is a failure', () async {
      native((_) async => throw PlatformException(code: 'boom'));
      expect(await AutomotiveBridge(channel: ch, hasNativeSide: () => true).wipeNativeData(), isFalse);
    });

    test('iOS regression: a missing native handler is NOT success on a platform that has native data', () async {
      native((_) async => throw MissingPluginException());
      expect(await AutomotiveBridge(channel: ch, hasNativeSide: () => true).wipeNativeData(), isFalse);
    });

    test('a missing handler on web/desktop/test platforms means nothing is stored natively', () async {
      native((_) async => throw MissingPluginException());
      expect(await AutomotiveBridge(channel: ch, hasNativeSide: () => false).wipeNativeData(), isTrue);
    });
  });

  group('DataWiper must not claim success while data remains', () {
    WipeHooks hooks({Future<bool> Function()? native, List<String>? log}) => WipeHooks(
          stopBackgroundWork: () async {},
          cancelAlarms: () async {},
          endSession: () async {},
          clearSecrets: () async {},
          clearCrashLog: () async {},
          resetInMemory: () async => log?.add('memory'),
          wipeNativeData: native ?? () async => true,
        );
    test('native says false: the wipe is not ok and names the step', () async {
      final r = await DataWiper(source: _Src(), photos: _NoPhotos(), hooks: hooks(native: () async => false)).wipeAll();
      expect(r.ok, isFalse);
      expect(r.failed.keys, ['native location queues']);
      expect(r.failed.values.single, 'WipeResidueException');
    });

    test('native throws: the wipe is not ok, the other steps still ran', () async {
      final r = await DataWiper(source: _Src(), photos: _NoPhotos(), hooks: hooks(native: () async => throw PlatformException(code: 'x'))).wipeAll();
      expect(r.ok, isFalse);
      expect(r.done, contains('app state'));
      expect(r.done, contains('diagnostic log'));
    });

    test('native confirms: ok, and the native wipe runs after the in-memory reset (which redraws and re-pushes curbs)', () async {
      final log = <String>[];
      final r = await DataWiper(source: _Src(), photos: _NoPhotos(), hooks: hooks(log: log, native: () async {
        log.add('native');
        return true;
      })).wipeAll();
      expect(r.ok, isTrue);
      expect(log, ['memory', 'native']);
    });

    test('rows still in the database after the wipe: not ok', () async {
      final r = await DataWiper(source: _Src(leftover: 3), photos: _NoPhotos(), hooks: hooks()).wipeAll();
      expect(r.ok, isFalse);
      expect(r.failed.keys, ['vault, history, profile and settings']);
    });
  });

  group('ScreenSecurity (FLAG_SECURE)', () {
    const ch = MethodChannel('com.bronxcurbwatch/test_screen');
    final calls = <bool>[];
    setUp(() {
      calls.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, (call) async {
        expect(call.method, 'setSecure');
        calls.add((call.arguments as Map)['secure'] as bool);
        return null;
      });
    });
    tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, null));

    test('reference counted: the flag goes on with the first screen and off with the last', () async {
      final s = ScreenSecurity(channel: ch, supported: () => true);
      await s.acquire();
      await s.acquire();
      await s.release();
      expect(calls, [true], reason: 'a nested screen closing must not drop the protection');
      await s.release();
      expect(calls, [true, false]);
      await s.release(); // extra release is harmless
      expect(s.holders, 0);
    });

    test('unsupported platforms never call native', () async {
      final s = ScreenSecurity(channel: ch, supported: () => false);
      await s.acquire();
      await s.release();
      expect(calls, isEmpty);
    });

    test('a missing native handler never throws', () async {
      final s = ScreenSecurity(channel: const MethodChannel('com.bronxcurbwatch/none'), supported: () => true);
      await s.acquire();
      await s.release();
    });

    testWidgets('SecureScreen protects while mounted and releases on dispose', (t) async {
      final s = ScreenSecurity(channel: ch, supported: () => true);
      await t.pumpWidget(MaterialApp(home: SecureScreen(security: s, child: const Text('plate'))));
      expect(s.holders, 1);
      await t.pumpWidget(const MaterialApp(home: Text('other')));
      expect(s.holders, 0);
      expect(calls, [true, false]);
    });
  });

  group('DbPrivacySource residue handling (statement order against a recording database)', () {
    test('secure_delete is switched on BEFORE the deletes, VACUUM and a WAL truncate come AFTER, settings keep only seed_rev', () async {
      final sql = _SqlLog(rows: {'vault': 2, 'sessions': 5, 'user_profile': 1, 'settings': 4});
      final src = DbPrivacySource(_LocalDb(sql), _NoProfiles());
      await src.wipeUserData();
      final i = sql.log.indexOf('PRAGMA secure_delete = ON');
      final firstDelete = sql.log.indexWhere((e) => e.startsWith('DELETE'));
      final vac = sql.log.indexOf('VACUUM');
      final wal = sql.log.indexOf('PRAGMA wal_checkpoint(TRUNCATE)');
      expect(i, greaterThanOrEqualTo(0));
      expect(firstDelete, greaterThan(i));
      expect(vac, greaterThan(sql.log.lastIndexWhere((e) => e.startsWith('DELETE'))));
      expect(wal, greaterThan(vac));
      expect(sql.deleteArgs['settings'], ['seed_rev']);
      expect(await src.remainingUserRows(), 0);
    });

    test('remainingUserRows counts every user table and ignores the pack-revision marker', () async {
      final sql = _SqlLog(rows: {'vault': 2, 'sessions': 1, 'user_profile': 0, 'settings': 3});
      expect(await DbPrivacySource(_LocalDb(sql), _NoProfiles()).remainingUserRows(), 2 + 1 + 0 + 3);
    });

    test('the wipe also erases the plaintext migration backup / temp / unreadable files, and a leftover counts as data remaining', () async {
      final dir = Directory.systemTemp.createTempSync('wipe');
      addTearDown(() => dir.deleteSync(recursive: true));
      for (final n in ['curbwatch_user.db.bak', 'curbwatch_user.db.enc.tmp', 'curbwatch_user.db.unreadable', 'curbwatch_user.db.bak-wal']) {
        File('${dir.path}/$n').writeAsStringSync('plaintext vault rows');
      }
      final sql = _SqlLog(rows: {'vault': 0, 'sessions': 0, 'user_profile': 0, 'settings': 0});
      final src = DbPrivacySource(_LocalDb(sql), _NoProfiles(), userDbDir: dir.path);
      expect(await src.remainingUserRows(), 4, reason: 'four leftover files');
      await src.wipeUserData();
      expect(await src.remainingUserRows(), 0);
      expect(dir.listSync(), isEmpty);
    });

    test('a failing VACUUM surfaces as an error, so the wipe step fails instead of claiming success', () async {
      final sql = _SqlLog(rows: {'vault': 1}, failOn: 'VACUUM');
      await expectLater(DbPrivacySource(_LocalDb(sql), _NoProfiles()).wipeUserData(), throwsStateError);
    });
  });
}

class _NoPhotos implements PhotoVault {
  @override
  Future<int> deleteAll() async => 0;
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('photos.${invocation.memberName}');
}

class _Src implements PrivacySource {
  _Src({this.leftover = 0});
  final int leftover;
  @override
  Future<List<VaultEntry>> vault() async => const [];
  @override
  Future<List<ParkingSession>> sessions() async => const [];
  @override
  Future<Map<String, String>> settings() async => const {};
  @override
  Future<Map<String, Object?>?> vehicleProfile() async => null;
  @override
  Future<Map<String, int>> stepsByDay() async => const {};
  @override
  Future<void> wipeUserData() async {}
  @override
  Future<int> remainingUserRows() async => leftover;
}

// DbPrivacySource only stores the repository; wipe and count never touch it.
class _NoProfiles implements DeviceProfileRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('profiles.${invocation.memberName}');
}

class _LocalDb implements LocalCurbDb {
  _LocalDb(this._user);
  final Database _user;
  @override
  Database get user => _user;
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('db.${invocation.memberName}');
}

/// Records every statement; `rows` is the row count per table and DELETEs zero it (settings keep the kept keys, counted as 0 here).
class _SqlLog implements Database {
  _SqlLog({required this.rows, this.failOn});
  final Map<String, int> rows;
  final String? failOn;
  final log = <String>[];
  final deleteArgs = <String, List<Object?>>{};

  @override
  Future<T> transaction<T>(Future<T> Function(Transaction txn) action, {bool? exclusive}) => action(_Txn(this));

  @override
  Future<List<Map<String, Object?>>> rawQuery(String sql, [List<Object?>? arguments]) async {
    log.add(sql);
    if (sql.contains('sqlite_master')) {
      return [for (final t in {...rows.keys, 'vault', 'sessions', 'user_profile', 'settings'}) {'name': t}];
    }
    if (sql.contains('COUNT(*)')) {
      final t = RegExp(r'FROM (\w+)').firstMatch(sql)!.group(1)!;
      return [{'n': rows[t] ?? 0}];
    }
    return const [];
  }

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) async {
    if (sql == failOn) throw StateError('disk full');
    log.add(sql);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('sql.${invocation.memberName}');
}

class _Txn implements Transaction {
  _Txn(this._db);
  final _SqlLog _db;
  @override
  Future<List<Map<String, Object?>>> rawQuery(String sql, [List<Object?>? arguments]) => _db.rawQuery(sql, arguments);
  @override
  Future<int> delete(String table, {String? where, List<Object?>? whereArgs}) async {
    _db.log.add('DELETE $table');
    _db.deleteArgs[table] = whereArgs ?? const [];
    final n = _db.rows[table] ?? 0;
    _db.rows[table] = 0;
    return n;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('txn.${invocation.memberName}');
}
