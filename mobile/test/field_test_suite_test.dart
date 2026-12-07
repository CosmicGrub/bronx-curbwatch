// ignore_for_file: deprecated_member_use
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/core/fieldtest/field_test_model.dart';
import 'package:bronx_curbwatch/core/fieldtest/field_test_probes.dart';
import 'package:bronx_curbwatch/core/fieldtest/field_test_registry.dart';
import 'package:bronx_curbwatch/core/fieldtest/field_test_store.dart';
import 'package:bronx_curbwatch/features/settings/field_test_screen.dart';

class _Kv implements FieldKv {
  final m = <String, String>{};
  @override
  Future<String?> get(String key) async => m[key];
  @override
  Future<void> set(String key, String value) async => m[key] = value;
}

ProbeEnv _env({
  String mode = 'encrypted',
  String? rev = 'r1',
  bool secrets = true,
  bool? notif = true,
  String? weather = 'clear',
  ({int checked, int mismatched})? parity = (checked: 12, mismatched: 0),
  int? age = 3,
  bool throwSecrets = false,
}) =>
    ProbeEnv(
      dbMode: () => mode,
      seedRevision: () async => rev,
      expectedSeedRevision: 'r1',
      secretRoundTrip: () async => throwSecrets ? throw StateError('keystore down') : secrets,
      window: () => {'widthDp': 884.0, 'heightDp': 700.0, 'textScale': 1.0, 'lat': 40.8},
      notificationsEnabled: () async => notif,
      weatherName: () async => weather,
      parity: () async => parity,
      installIdAgeDays: () async => age,
    );

void main() {
  group('report privacy', () {
    test('probe data keeps numbers, booleans and short text, and drops anything that names a person, car or place', () {
      final d = FieldData.sanitize({
        'widthDp': 884.123,
        'ok': true,
        'mode': 'encrypted',
        'lat': 40.8,
        'lng': -73.9,
        'plate': 'ABC1234',
        'install_id': 'x',
        'token': 't',
        'streetName': 'Grand Concourse',
        'segment_id': 's1',
        'url': 'see https://example.com/a?plate=ZZZ999 now',
        'long': 'x' * 500,
        'nested': {'a': 1},
      });
      expect(d['widthDp'], 884.12);
      expect(d['ok'], true);
      expect(d['mode'], 'encrypted');
      for (final k in ['lat', 'lng', 'plate', 'install_id', 'token', 'streetName', 'segment_id', 'nested']) {
        expect(d.containsKey(k), isFalse, reason: k);
      }
      expect(d['url'] as String, isNot(contains('ZZZ999')));
      expect((d['long'] as String).length, FieldData.maxString);
    });

    test('tester notes are scrubbed of links and plate parameters and cut to 300 characters', () {
      expect(FieldResult.cleanNote('saw https://x.test/p?plate=ABC123 here'), isNot(contains('ABC123')));
      expect(FieldResult.cleanNote('y' * 900).length, FieldResult.maxNote);
    });

    test('a built report has the schema, counts every status, and carries no forbidden key anywhere', () {
      final now = DateTime.utc(2026, 12, 3, 14, 7, 45);
      final results = {
        'storage.db_encrypted': FieldResult(status: CheckStatus.pass, data: {'mode': 'encrypted', 'lat': 1.0}, at: now),
        'notif.lockscreen_private': FieldResult(status: CheckStatus.fail, note: 'showed street', at: now),
      };
      final r = FieldReport.build(appVersion: '0.11.0', appBuild: '15', device: 'Fold 5 inner', osVersion: 'Android 14', checks: FieldTestRegistry.checks, results: results, now: now);
      expect(r['schema'], FieldReport.schema);
      expect(r['generatedAt'], '2026-12-03T14:07:00.000Z', reason: 'time is cut to the minute');
      final s = r['summary'] as Map;
      expect(s['pass'], 1);
      expect(s['fail'], 1);
      expect(s['pending'], FieldTestRegistry.checks.length - 2);
      final text = jsonEncode(r);
      for (final bad in ['"lat"', '"lng"', '"plate"', '"install_id"', '"token"']) {
        expect(text, isNot(contains(bad)));
      }
    });
  });

  group('registry guard', () {
    final checks = FieldTestRegistry.checks;
    test('ids are unique and every check has a title and a group', () {
      expect(checks.map((c) => c.id).toSet().length, checks.length);
      expect(checks.every((c) => c.title.isNotEmpty && c.group.isNotEmpty), isTrue);
    });
    test('every manual check has steps and an expectation; every auto check has a probe; no probe is orphaned', () {
      for (final c in checks.where((c) => c.kind == CheckKind.manual)) {
        expect(c.steps, isNotEmpty, reason: c.id);
        expect(c.expect, isNotEmpty, reason: c.id);
      }
      for (final c in checks.where((c) => c.kind == CheckKind.auto)) {
        expect(FieldProbes.byId.containsKey(c.id), isTrue, reason: '${c.id} needs a probe');
      }
      final autoIds = checks.where((c) => c.kind == CheckKind.auto).map((c) => c.id).toSet();
      expect(FieldProbes.byId.keys.toSet().difference(autoIds), isEmpty);
    });
    test('the Android Auto check carries the parked-or-passenger safety rule', () {
      final c = FieldTestRegistry.byId('auto.android_auto')!;
      expect(c.safety, allOf(contains('parked'), contains('passenger')));
    });
    test('the suite never touches the network and never reads location, the plate or the install id', () {
      for (final path in ['lib/core/fieldtest/field_test_model.dart', 'lib/core/fieldtest/field_test_probes.dart', 'lib/core/fieldtest/field_test_store.dart', 'lib/core/fieldtest/field_test_registry.dart', 'lib/features/settings/field_test_screen.dart']) {
        final src = File(path).readAsStringSync();
        for (final bad in ['package:http', 'HttpClient', 'Socket', 'Geolocator', 'getPlate', "getSetting('install_id')"]) {
          expect(src, isNot(contains(bad)), reason: '$path mentions $bad');
        }
      }
      final live = File('lib/features/settings/field_test_live.dart').readAsStringSync();
      expect(live, isNot(contains("getSetting('install_id')")), reason: 'only the start time is read, never the id');
    });
  });

  group('probes', () {
    Future<ProbeOutcome> run(String id, ProbeEnv e) => FieldProbes.run(id, e);
    test('encrypted database passes, any other mode fails', () async {
      expect((await run('storage.db_encrypted', _env())).status, CheckStatus.pass);
      expect((await run('storage.db_encrypted', _env(mode: 'plaintextFallback'))).status, CheckStatus.fail);
    });
    test('secure storage round trip passes, fails, and a throw becomes a failure that names only the error type', () async {
      expect((await run('storage.secure_roundtrip', _env())).status, CheckStatus.pass);
      expect((await run('storage.secure_roundtrip', _env(secrets: false))).status, CheckStatus.fail);
      final o = await run('storage.secure_roundtrip', _env(throwSecrets: true));
      expect(o.status, CheckStatus.fail);
      expect(o.data['error'], 'StateError');
      expect(jsonEncode(o.data), isNot(contains('keystore down')));
    });
    test('data revision must equal the bundled one', () async {
      expect((await run('data.seed_revision', _env())).status, CheckStatus.pass);
      expect((await run('data.seed_revision', _env(rev: 'old'))).status, CheckStatus.fail);
      expect((await run('data.seed_revision', _env(rev: null))).status, CheckStatus.fail);
    });
    test('parity passes at zero mismatches, fails otherwise, and skips with advice when nothing is loaded', () async {
      expect((await run('eval.parity', _env())).status, CheckStatus.pass);
      final bad = await run('eval.parity', _env(parity: (checked: 10, mismatched: 2)));
      expect(bad.status, CheckStatus.fail);
      expect(bad.data['mismatched'], 2);
      final none = await run('eval.parity', _env(parity: null));
      expect(none.status, CheckStatus.skip);
      expect(none.note, contains('Open the map'));
    });
    test('geometry is recorded as information and drops coordinates', () async {
      final o = await run('screen.geometry', _env());
      expect(o.status, CheckStatus.info);
      expect(FieldData.sanitize(o.data).containsKey('lat'), isFalse);
    });
    test('notifications: blocked fails, unknown is information', () async {
      expect((await run('notif.enabled', _env())).status, CheckStatus.pass);
      expect((await run('notif.enabled', _env(notif: false))).status, CheckStatus.fail);
      expect((await run('notif.enabled', _env(notif: null))).status, CheckStatus.info);
    });
    test('weather records whether the forecast answered', () async {
      expect((await run('net.weather', _env())).data['answered'], true);
      expect((await run('net.weather', _env(weather: null))).data['answered'], false);
    });
    test('install id clock: young passes, over 31 days fails, none is information', () async {
      expect((await run('privacy.install_id_clock', _env())).status, CheckStatus.pass);
      expect((await run('privacy.install_id_clock', _env(age: 40))).status, CheckStatus.fail);
      expect((await run('privacy.install_id_clock', _env(age: null))).status, CheckStatus.info);
    });
    test('an id with no probe is skipped, not crashed', () async {
      expect((await run('nope', _env())).status, CheckStatus.skip);
    });
  });

  group('store', () {
    test('results round-trip, a note is scrubbed on the way in, and clear empties them', () async {
      final kv = _Kv();
      final s = FieldTestStore(kv, now: () => DateTime.utc(2026, 12, 3, 12));
      await s.put('a', CheckStatus.pass, note: 'ok https://x.test/?plate=QQQ111', data: {'n': 1});
      final r = (await s.load())['a']!;
      expect(r.status, CheckStatus.pass);
      expect(r.note, isNot(contains('QQQ111')));
      expect(r.data['n'], 1);
      await s.clear();
      expect(await s.load(), isEmpty);
    });
    test('damaged saved results are dropped without throwing', () async {
      final kv = _Kv()..m[FieldTestStore.resultsKey] = '{not json';
      expect(await FieldTestStore(kv).load(), isEmpty);
      kv.m[FieldTestStore.resultsKey] = jsonEncode({'x': {'status': 'bogus', 'at': 'nope'}, 'y': 5});
      expect(await FieldTestStore(kv).load(), isEmpty);
    });
  });

  group('screen', () {
    late _Kv kv;
    late FieldTestStore store;
    late Directory tmp;
    final shared = <File>[];
    final sharedText = <String>[];
    setUp(() {
      kv = _Kv();
      store = FieldTestStore(kv, now: () => DateTime.utc(2026, 12, 3, 12));
      tmp = Directory.systemTemp.createTempSync('ft');
      shared.clear();
      sharedText.clear();
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    Future<void> pump(WidgetTester t, {ProbeEnv? env}) async {
      t.view.physicalSize = const Size(900, 3000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(
        home: FieldTestScreen(
          store: store,
          envFor: (_) => env ?? _env(),
          tempDir: () async => tmp,
          osVersion: 'Android 14',
          clock: () => DateTime.utc(2026, 12, 3, 12, 30),
          shareFile: (f) async {
            shared.add(f);
            sharedText.add(f.readAsStringSync());
          },
        ),
      ));
      await t.pumpAndSettle();
    }

    testWidgets('Run measured checks fills every auto card and saves it', (t) async {
      await pump(t);
      await t.tap(find.byKey(const ValueKey('ft-run-auto')));
      await t.pumpAndSettle();
      final autos = FieldTestRegistry.checks.where((c) => c.kind == CheckKind.auto);
      for (final c in autos) {
        expect(find.byKey(ValueKey('ft-status-${c.id}')), findsOneWidget);
      }
      expect((await store.load()).length, autos.length);
      expect((t.widget(find.byKey(const ValueKey('ft-status-storage.db_encrypted'))) as Text).data, 'Passed');
    });

    testWidgets('a manual check is marked Fail with a note, and the note is saved', (t) async {
      await pump(t);
      await t.tap(find.text('Lock-screen alerts hide the street'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField).first, 'street name visible');
      await t.tap(find.byKey(const ValueKey('ft-fail-notif.lockscreen_private')));
      await t.pumpAndSettle();
      final r = (await store.load())['notif.lockscreen_private']!;
      expect(r.status, CheckStatus.fail);
      expect(r.note, 'street name visible');
      expect((t.widget(find.byKey(const ValueKey('ft-status-notif.lockscreen_private'))) as Text).data, 'Failed');
    });

    testWidgets('Share report refuses until a device is chosen, then writes one clean JSON file', (t) async {
      await pump(t);
      await t.tap(find.byKey(const ValueKey('ft-run-auto')));
      await t.pumpAndSettle();
      await t.scrollUntilVisible(find.byKey(const ValueKey('ft-share')), 300, scrollable: find.byType(Scrollable).first);
      await t.ensureVisible(find.byKey(const ValueKey('ft-share')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('ft-share')));
      await t.pumpAndSettle();
      expect(shared, isEmpty);
      expect((t.widget(find.byKey(const ValueKey('ft-note'))) as Text).data, contains('Choose which screen'));

      await t.scrollUntilVisible(find.text('Fold 5 inner'), -300, scrollable: find.byType(Scrollable).first);
      await t.tap(find.text('Fold 5 inner'));
      await t.pumpAndSettle();
      await t.scrollUntilVisible(find.byKey(const ValueKey('ft-share')), 300, scrollable: find.byType(Scrollable).first);
      await t.ensureVisible(find.byKey(const ValueKey('ft-share')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('ft-share')));
      // The report is written with real file I/O: alternate real time and fake-clock pumps until the share callback ran.
      for (var i = 0; i < 40 && shared.isEmpty; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await t.pump();
      }
      await t.pumpAndSettle();
      expect(shared, hasLength(1));
      expect(shared.single.uri.pathSegments.last, matches(r'^curbwatch_fieldtest_20261203_\d{4}\.json$'));
      final j = jsonDecode(sharedText.single) as Map;
      expect(j['schema'], FieldReport.schema);
      expect((j['device'] as Map)['label'], 'Fold 5 inner');
      expect((j['device'] as Map)['os'], 'Android 14');
      expect(((j['summary'] as Map)['pass'] as int) >= 1, isTrue);
      expect(sharedText.single, isNot(contains('"lat"')), reason: 'the geometry probe offered a lat key; it must not reach the file');
    });

    testWidgets('Clear results asks first, then empties saved results', (t) async {
      await pump(t);
      await t.tap(find.byKey(const ValueKey('ft-run-auto')));
      await t.pumpAndSettle();
      await t.scrollUntilVisible(find.byKey(const ValueKey('ft-clear')), 300, scrollable: find.byType(Scrollable).first);
      await t.ensureVisible(find.byKey(const ValueKey('ft-clear')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('ft-clear')));
      await t.pumpAndSettle();
      await t.tap(find.text('Keep'));
      await t.pumpAndSettle();
      expect(await store.load(), isNotEmpty);
      await t.tap(find.byKey(const ValueKey('ft-clear')));
      await t.pumpAndSettle();
      await t.tap(find.text('Clear'));
      await t.pumpAndSettle();
      expect(await store.load(), isEmpty);
    });

    testWidgets('saved results come back when the screen is reopened', (t) async {
      await store.put('storage.db_encrypted', CheckStatus.pass);
      await store.setDevice('Tab S9 FE');
      await pump(t);
      expect((t.widget(find.byKey(const ValueKey('ft-status-storage.db_encrypted'))) as Text).data, 'Passed');
      expect(t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Tab S9 FE')).selected, isTrue);
    });
  });
}
