// ignore_for_file: deprecated_member_use
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/privacy/data_export.dart';
import 'package:bronx_curbwatch/core/privacy/data_wipe.dart';
import 'package:bronx_curbwatch/core/privacy/photo_vault.dart';
import 'package:bronx_curbwatch/core/privacy/privacy_source.dart';
import 'package:bronx_curbwatch/core/privacy/secure_image.dart';
import 'package:bronx_curbwatch/core/privacy/temp_exports.dart';
import 'package:bronx_curbwatch/core/storage/device_profile_repository.dart' show SecretStore;
import 'package:bronx_curbwatch/features/settings/privacy_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_session.dart';

class MemKeys implements PhotoKeyProvider {
  MemKeys({this.broken = false});
  bool broken;
  List<int>? _k;
  bool destroyed = false;
  @override
  Future<List<int>?> key({required bool create}) async {
    if (broken) return null;
    if (_k == null && create) _k = List<int>.generate(32, (i) => (i * 7 + 3) & 0xFF);
    return _k;
  }

  @override
  Future<void> destroy() async {
    _k = null;
    destroyed = true;
  }
}

class FakeSource implements PrivacySource {
  FakeSource({this.entries = const [], this.sess = const [], Map<String, String>? settingsMap}) : set = settingsMap ?? {};
  List<VaultEntry> entries;
  List<ParkingSession> sess;
  final Map<String, String> set;
  bool wiped = false;
  @override
  Future<List<VaultEntry>> vault() async => entries;
  @override
  Future<List<ParkingSession>> sessions() async => sess;
  @override
  Future<Map<String, String>> settings() async => set;
  @override
  Future<Map<String, Object?>?> vehicleProfile() async => {'licensePlate': 'ABC1234', 'vehicleClass': 'civilianPov'};
  @override
  Future<Map<String, int>> stepsByDay() async => const {};
  @override
  Future<void> wipeUserData() async {
    wiped = true;
    entries = [];
    sess = [];
    set.clear();
  }

  @override
  Future<int> remainingUserRows() async => entries.length + sess.length + set.length;
}

final _jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, ...utf8.encode('PLATE-ABC1234-SECRET-PIXELS'), ...List<int>.generate(300, (i) => i & 0xFF)]);

void main() {
  late Directory tmp;
  late PhotoVault vault;
  late MemKeys keys;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('privacy');
    keys = MemKeys();
    vault = PhotoVault(keys: keys, directory: () async => Directory('${tmp.path}/vault'), rng: Random(1));
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  File src(String name, [Uint8List? b]) => File('${tmp.path}/$name')..writeAsBytesSync(b ?? _jpeg);

  group('PhotoVault', () {
    test('stores ciphertext, never the plaintext, and reads it back', () async {
      final path = await vault.store(src('a.jpg').path, 'id1');
      expect(path.endsWith('.cwenc'), isTrue);
      final raw = File(path).readAsBytesSync();
      expect(PhotoVault.isEncrypted(raw), isTrue);
      expect(latin1.decode(raw, allowInvalid: true).contains('PLATE-ABC1234'), isFalse);
      expect(await vault.read(path), _jpeg);
      expect(vault.lastEncrypted, isTrue);
      expect(vault.protection, contains('encrypted'));
    });

    test('two encryptions of the same photo differ (random nonce)', () async {
      final a = File(await vault.store(src('a.jpg').path, 'x1')).readAsBytesSync();
      final b = File(await vault.store(src('a.jpg').path, 'x2')).readAsBytesSync();
      expect(a, isNot(b));
    });

    test('deleteSource removes the plain picker copy', () async {
      final s = src('cache.jpg');
      await vault.store(s.path, 'id2', deleteSource: true);
      expect(s.existsSync(), isFalse);
    });

    test('a tampered file or a wrong key reads as null and never throws', () async {
      final path = await vault.store(src('a.jpg').path, 'id3');
      final raw = File(path).readAsBytesSync();
      raw[raw.length - 1] ^= 0x01;
      File(path).writeAsBytesSync(raw);
      expect(await vault.read(path), isNull);

      final path2 = await vault.store(src('a.jpg').path, 'id4');
      final other = PhotoVault(keys: MemKeys().._k = List<int>.filled(32, 9), directory: () async => Directory('${tmp.path}/vault'));
      expect(await other.read(path2), isNull);
    });

    test('a legacy plain file is migrated in place on first read, then still readable', () async {
      final dir = Directory('${tmp.path}/vault')..createSync(recursive: true);
      final legacy = File('${dir.path}/old.jpg')..writeAsBytesSync(_jpeg);
      expect(await vault.read(legacy.path), _jpeg, reason: 'first read returns the photo');
      expect(PhotoVault.isEncrypted(legacy.readAsBytesSync()), isTrue, reason: 'file on disk is now ciphertext');
      expect(await vault.read(legacy.path), _jpeg, reason: 'second read decrypts');
      expect(await vault.migrateAll([legacy.path]), 0, reason: 'already encrypted');
    });

    test('migrateAll converts plain files eagerly', () async {
      final dir = Directory('${tmp.path}/vault')..createSync(recursive: true);
      final f1 = File('${dir.path}/1.jpg')..writeAsBytesSync(_jpeg);
      final f2 = File('${dir.path}/2.png')..writeAsBytesSync(_jpeg);
      expect(await vault.migrateAll([f1.path, f2.path, '${dir.path}/missing.jpg']), 2);
      expect(PhotoVault.isEncrypted(f2.readAsBytesSync()), isTrue);
    });

    test('secure storage unavailable: FAILS CLOSED (no plaintext copy anywhere), drops the picker copy, says so, never crashes', () async {
      keys.broken = true;
      final source = src('a.jpg');
      await expectLater(vault.store(source.path, 'id5', deleteSource: true), throwsA(isA<PhotoStoreException>().having((e) => e.keystoreUnavailable, 'keystoreUnavailable', isTrue)));
      expect(source.existsSync(), isFalse, reason: 'the plain cache copy must not outlive a failed save');
      final vaultDir = Directory('${tmp.path}/vault');
      final left = vaultDir.existsSync() ? vaultDir.listSync(recursive: true).whereType<File>().toList() : <File>[];
      expect(left, isEmpty, reason: 'no plain (or temp) file in the vault: $left');
      expect(vault.lastEncrypted, isFalse);
      expect(vault.protection, contains('NOT saved'));
      expect(await vault.probe(), isFalse);
    });

    test('keeping the source when the caller did not ask to delete it, still stores nothing', () async {
      keys.broken = true;
      final source = src('b.jpg');
      await expectLater(vault.store(source.path, 'id5b'), throwsA(isA<PhotoStoreException>()));
      expect(source.existsSync(), isTrue);
      expect(File('${tmp.path}/vault/id5b.jpg').existsSync(), isFalse);
    });

    test('once the keystore works again the next photo is encrypted', () async {
      keys.broken = true;
      await expectLater(vault.store(src('c.jpg').path, 'id5c'), throwsA(isA<PhotoStoreException>()));
      keys.broken = false;
      final path = await vault.store(src('c.jpg').path, 'id5d');
      expect(PhotoVault.isEncrypted(File(path).readAsBytesSync()), isTrue);
    });

    test('an encrypted photo with no key available reads as null', () async {
      final path = await vault.store(src('a.jpg').path, 'id6');
      keys.broken = true;
      expect(await vault.read(path), isNull);
    });

    test('store of a missing source throws PhotoStoreException (never hands back a path to a plain file) and leaves no file', () async {
      await expectLater(vault.store('${tmp.path}/nope.jpg', 'id7'), throwsA(isA<PhotoStoreException>().having((e) => e.keystoreUnavailable, 'keystoreUnavailable', isFalse)));
      expect(File('${tmp.path}/vault/id7.cwenc').existsSync(), isFalse);
    });

    test('delete and deleteAll remove files and forget the key', () async {
      final p1 = await vault.store(src('a.jpg').path, 'd1');
      final p2 = await vault.store(src('b.jpg').path, 'd2');
      await vault.delete(p1);
      expect(File(p1).existsSync(), isFalse);
      expect(await vault.deleteAll(), 1);
      expect(File(p2).existsSync(), isFalse);
      expect(keys.destroyed, isTrue);
    });

    test('SecretStoreKeyProvider survives a throwing store', () async {
      final kp = SecretStoreKeyProvider(_ThrowingStore());
      expect(await kp.key(create: true), isNull);
      await kp.destroy(); // must not throw
    });
  });

  tempExportTests();

  group('PhotoVault hardening (Team H block)', () {
    test('concurrent first reads of legacy files create ONE key and every photo stays decryptable', () async {
      final store = _SlowStore();
      final v = PhotoVault(keys: SecretStoreKeyProvider(store, Random(5)), directory: () async => Directory('${tmp.path}/vault'));
      final dir = Directory('${tmp.path}/vault')..createSync(recursive: true);
      final paths = <String>[];
      for (var i = 0; i < 16; i++) {
        final f = File('${dir.path}/legacy$i.jpg')..writeAsBytesSync(Uint8List.fromList([..._jpeg, i]));
        paths.add(f.path);
      }
      final first = await Future.wait(paths.map(v.read));
      for (var i = 0; i < 16; i++) {
        expect(first[i], Uint8List.fromList([..._jpeg, i]), reason: 'first read $i');
      }
      expect(store.writes, 1, reason: 'exactly one key was ever created');
      // a fresh provider (as after an app restart) must read them all with the stored key
      final v2 = PhotoVault(keys: SecretStoreKeyProvider(store, Random(99)), directory: () async => dir);
      final second = await Future.wait(paths.map(v2.read));
      for (var i = 0; i < 16; i++) {
        expect(second[i], Uint8List.fromList([..._jpeg, i]), reason: 'after restart $i');
        expect(PhotoVault.isEncrypted(File(paths[i]).readAsBytesSync()), isTrue);
      }
    });

    test('a failed key creation is not cached: the next call retries', () async {
      final store = _SlowStore()..failWrites = 1;
      final kp = SecretStoreKeyProvider(store, Random(1));
      expect(await kp.key(create: true), isNull);
      expect(await kp.key(create: true), isNotNull);
    });

    test('migration never loses the plain original when encryption fails', () async {
      final dir = Directory('${tmp.path}/vault')..createSync(recursive: true);
      final f = File('${dir.path}/orig.jpg')..writeAsBytesSync(_jpeg);
      final bad = PhotoVault(keys: MemKeys().._k = List<int>.filled(7, 1), directory: () async => dir); // invalid key length
      expect(await bad.read(f.path), _jpeg);
      expect(f.readAsBytesSync(), _jpeg, reason: 'plain original untouched');
      expect(File('${f.path}.tmp').existsSync(), isFalse, reason: 'no temp leftovers');
    });

    test('deleteAll removes nested folders too', () async {
      final nested = Directory('${tmp.path}/vault/sub/deeper')..createSync(recursive: true);
      File('${nested.path}/x.cwenc').writeAsBytesSync([1, 2, 3]);
      File('${tmp.path}/vault/top.jpg').writeAsBytesSync([1]);
      expect(await vault.deleteAll(), 2);
      expect(Directory('${tmp.path}/vault').existsSync(), isFalse);
    });

    test('wipe failure report carries the error type only, never raw text', () async {
      final r = await DataWiper(
        source: FakeSource(),
        photos: vault,
        hooks: WipeHooks(
          stopBackgroundWork: () async => throw StateError("failed https://data.cityofnewyork.us/x?plate='ABC1234'"),
          cancelAlarms: () async {},
          endSession: () async {},
          clearSecrets: () async {},
          clearCrashLog: () async {},
          resetInMemory: () async {},
          wipeNativeData: () async => true,
        ),
      ).wipeAll();
      expect(r.failed.values.single, 'StateError');
      expect(r.failed.toString().contains('ABC1234'), isFalse);
    });
  });

  group('DataExporter', () {
    VaultEntry entry(String id, {String? image, Map<String, Object?> data = const {}}) =>
        VaultEntry(id: id, kind: VaultKind.summons, capturedAt: DateTime.utc(2026, 12, 1, 15), rawText: 'raw $id', data: data, imagePath: image);

    test('JSON has vault, disputes, 311, history and settings, and excludes secrets and caches', () async {
      final photoPath = await vault.store(src('t.jpg').path, 'e1');
      final source = FakeSource(
        entries: [
          entry('e1', image: photoPath, data: {
            'ticket': {'summonsNumber': '1234567890'},
            'dispute': {'status': 'filed'}
          }),
          entry('e2'),
        ],
        sess: [ParkingSession(id: 's1', segmentId: 'S1', lat: 40.85, lng: -73.88, startedAt: DateTime.utc(2026, 12, 1), source: SessionSource.manual, plate: 'ABC1234')],
        settingsMap: {
          'voice': '1',
          'install_id': 'f47ac10b-58cc-4372-a567-0e02b2c3d479',
          'seed_rev': 'x',
          'overrides_json': '{}',
          'closures_json': '[]',
          'closures_at': 'x',
          'device_lock_secret': 'shh',
          'api_token': 'tok-9f3a',
          'sr311_saved': '[{"number":"311-1"}]',
          'plate_lookup_ok': '1',
        },
      );
      final ex = DataExporter(source: source, photos: vault, now: () => DateTime.utc(2026, 12, 1, 18, 30, 5));
      final b = await ex.build();
      final j = b.json;
      expect(j['format'], 'curbwatch-export');
      expect((j['vault'] as List), hasLength(2));
      expect((j['vault'] as List).first['photo'], 'photos/e1.jpg');
      expect(b.photos['photos/e1.jpg'], _jpeg, reason: 'photo is exported decrypted');
      expect((j['disputes'] as List).single['summonsNumber'], '1234567890');
      expect((j['serviceRequests311'] as List).single['number'], '311-1');
      expect((j['parkingHistory'] as List).single['plate'], 'ABC1234');
      final settings = j['settings'] as Map;
      expect(settings.keys, unorderedEquals(['voice', 'plate_lookup_ok']));
      final text = jsonEncode(j);
      for (final secret in ['f47ac10b', 'shh', 'tok-9f3a', 'overrides_json']) {
        expect(text.contains(secret), isFalse, reason: secret);
      }
      expect(text.contains(photoPath), isFalse, reason: 'internal file paths are not exported');
    });

    test('zip holds the JSON and the photos and can be read back', () async {
      final photoPath = await vault.store(src('t.jpg').path, 'e1');
      final ex = DataExporter(source: FakeSource(entries: [entry('e1', image: photoPath)]), photos: vault, now: () => DateTime.utc(2026, 12, 1, 18, 30, 5));
      final f = await ex.writeZip(tmp);
      expect(f.path, endsWith('curbwatch_export_20261201183005.zip'));
      final z = ZipDecoder().decodeBytes(f.readAsBytesSync());
      expect(z.files.map((e) => e.name), containsAll([DataExporter.jsonName, 'photos/e1.jpg']));
      final photo = z.files.firstWhere((e) => e.name == 'photos/e1.jpg');
      expect(Uint8List.fromList(photo.content as List<int>), _jpeg);
      final j = jsonDecode(utf8.decode(z.files.firstWhere((e) => e.name == DataExporter.jsonName).content as List<int>)) as Map;
      expect(j['version'], 1);
    });

    test('an unreadable photo is skipped, not fatal', () async {
      final ex = DataExporter(source: FakeSource(entries: [entry('e1', image: '${tmp.path}/gone.jpg')]), photos: vault);
      final b = await ex.build();
      expect(b.photos, isEmpty);
      expect((b.json['vault'] as List).single['photo'], isNull);
    });

    test('isExportableSetting', () {
      expect(DataExporter.isExportableSetting('voice'), isTrue);
      expect(DataExporter.isExportableSetting('install_id'), isFalse);
      expect(DataExporter.isExportableSetting('my_secret_thing'), isFalse);
    });
  });

  group('DataWiper', () {
    WipeHooks hooks(List<String> log, {String? failOn}) {
      Future<void> h(String n) async {
        log.add(n);
        if (n == failOn) throw StateError('boom $n');
      }

      return WipeHooks(
        stopBackgroundWork: () => h('bg'),
        cancelAlarms: () => h('alarms'),
        endSession: () => h('session'),
        clearSecrets: () => h('secrets'),
        clearCrashLog: () => h('log'),
        resetInMemory: () => h('memory'),
        wipeNativeData: () async {
          await h('native');
          return true;
        },
      );
    }

    test('wipes tables, photos, key, temp exports and runs every hook', () async {
      final p = await vault.store(src('a.jpg').path, 'w1');
      final cache = Directory('${tmp.path}/cache')..createSync();
      File('${cache.path}/dispute_123.pdf').writeAsStringSync('x');
      File('${cache.path}/curbwatch_vault.csv').writeAsStringSync('x');
      File('${cache.path}/curbwatch_export_2026.zip').writeAsStringSync('x');
      File('${cache.path}/unrelated.txt').writeAsStringSync('x');
      final source = FakeSource(settingsMap: {'voice': '1'});
      final log = <String>[];
      final r = await DataWiper(source: source, photos: vault, hooks: hooks(log), tempDir: () async => cache).wipeAll();
      expect(r.ok, isTrue);
      expect(source.wiped, isTrue);
      expect(File(p).existsSync(), isFalse);
      expect(keys.destroyed, isTrue);
      expect(r.photosDeleted, 1);
      expect(log, ['bg', 'alarms', 'session', 'secrets', 'memory', 'native', 'log']);
      expect(cache.listSync().map((e) => e.uri.pathSegments.last), ['unrelated.txt']);
    });

    test('a failing hook is reported and does not stop the remaining steps', () async {
      final source = FakeSource();
      final log = <String>[];
      final r = await DataWiper(source: source, photos: vault, hooks: hooks(log, failOn: 'alarms')).wipeAll();
      expect(r.ok, isFalse);
      expect(r.failed.keys, ['alarms and notifications']);
      expect(source.wiped, isTrue);
      expect(log, containsAll(['session', 'secrets', 'memory', 'log']));
    });
  });

  group('PrivacySection widget', () {
    Future<(FakeSource, List<String>, List<File>)> pump(WidgetTester t, {required Directory cache, MemKeys? k}) async {
      final source = FakeSource(entries: [VaultEntry(id: 'e1', kind: VaultKind.muniReceipt, capturedAt: DateTime.utc(2026), rawText: 'r', data: const {})], settingsMap: {'voice': '1'});
      final log = <String>[];
      final shared = <File>[];
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PrivacySection(
              controller: fakeSession(),
              vault: vault,
              source: source,
              tempDir: () async => cache,
              shareZip: (f) async => shared.add(f),
              hooks: WipeHooks(
                stopBackgroundWork: () async => log.add('bg'),
                cancelAlarms: () async => log.add('alarms'),
                endSession: () async => log.add('session'),
                clearSecrets: () async => log.add('secrets'),
                clearCrashLog: () async => log.add('log'),
                resetInMemory: () async => log.add('memory'),
                wipeNativeData: () async {
                  log.add('native');
                  return true;
                },
              ),
            ),
          ),
        ),
      ));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump();
      return (source, log, shared);
    }

    testWidgets('shows the protection status and the honest scope note', (t) async {
      final cache = Directory('${tmp.path}/c1')..createSync();
      await pump(t, cache: cache);
      expect(find.byKey(const ValueKey('photo-protection')), findsOneWidget);
      expect(find.textContaining('encrypted'), findsWidgets);
      expect(find.textContaining('does not replace your phone'), findsOneWidget);
    });

    testWidgets('shows a visible warning when secure storage is unavailable (photos are refused, not stored plain)', (t) async {
      keys.broken = true;
      final cache = Directory('${tmp.path}/c2')..createSync();
      await pump(t, cache: cache);
      expect(find.textContaining('new photos are NOT saved'), findsWidgets);
    });

    testWidgets('Export my data builds a zip and hands it to the share sheet', (t) async {
      final cache = Directory('${tmp.path}/c3')..createSync();
      final (_, _, shared) = await pump(t, cache: cache);
      await t.runAsync(() async {
        await t.tap(find.text('Export my data'));
        await Future<void>.delayed(const Duration(milliseconds: 400));
      });
      await t.pump();
      expect(shared, hasLength(1));
      expect(shared.single.path, contains('curbwatch_export_'));
      expect(shared.single.existsSync(), isTrue);
      expect(find.textContaining('Export ready'), findsOneWidget);
    });

    testWidgets('Delete all my data needs the typed word; Cancel and a wrong word delete nothing', (t) async {
      final cache = Directory('${tmp.path}/c4')..createSync();
      final (source, log, _) = await pump(t, cache: cache);
      await t.tap(find.text('Delete all my data'));
      await t.pumpAndSettle();
      FilledButton confirm() => t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Delete everything'));
      expect(confirm().onPressed, isNull);
      await t.enterText(find.byType(TextField), 'delet');
      await t.pump();
      expect(confirm().onPressed, isNull);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(source.wiped, isFalse);
      expect(log, isEmpty);
    });

    testWidgets('typing DELETE wipes everything and reports it', (t) async {
      final cache = Directory('${tmp.path}/c5')..createSync();
      final (source, log, _) = await pump(t, cache: cache);
      await t.tap(find.text('Delete all my data'));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'delete');
      await t.pump();
      await t.tap(find.widgetWithText(FilledButton, 'Delete everything'));
      await t.pumpAndSettle();
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
      await t.pump();
      expect(source.wiped, isTrue);
      expect(log, containsAll(['bg', 'alarms', 'session', 'secrets', 'memory', 'native', 'log']));
      expect(find.textContaining('All your data was deleted'), findsOneWidget);
    });
  });

  testWidgets('SecureImage decrypts and shows a vault photo, and a missing file shows the placeholder', (t) async {
    // 1x1 transparent PNG
    final png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==');
    late String path;
    await t.runAsync(() async {
      final f = File('${tmp.path}/p.png')..writeAsBytesSync(png);
      path = await vault.store(f.path, 'img1');
    });
    await t.runAsync(() async {
      await t.pumpWidget(MaterialApp(home: Column(children: [
        SecureImage(path: path, width: 10, height: 10, vault: vault, semanticLabel: 'photo'),
        SecureImage(path: '${tmp.path}/none.png', width: 10, height: 10, vault: vault, placeholder: const Text('missing')),
      ])));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await t.pump();
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('missing'), findsOneWidget);
  });
}

class _ThrowingStore implements SecretStore {
  @override
  Future<String?> read(String key) async => throw StateError('keystore down');
  @override
  Future<void> write(String key, String value) async => throw StateError('keystore down');
  @override
  Future<void> delete(String key) async => throw StateError('keystore down');
}

class _SlowStore implements SecretStore {
  final _m = <String, String>{};
  int writes = 0;
  int failWrites = 0;
  @override
  Future<String?> read(String key) async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    return _m[key];
  }

  @override
  Future<void> write(String key, String value) async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    if (failWrites > 0) {
      failWrites--;
      throw StateError('keystore busy');
    }
    writes++;
    _m[key] = value;
  }

  @override
  Future<void> delete(String key) async => _m.remove(key);
}

void tempExportTests() {
  test('TempExports.sweep removes only export leftovers; deleteAfterShare never throws', () async {
    final d = Directory.systemTemp.createTempSync('sweep');
    addTearDown(() => d.deleteSync(recursive: true));
    File('${d.path}/dispute_9.pdf').writeAsStringSync('x');
    File('${d.path}/curbwatch_vault.csv').writeAsStringSync('x');
    File('${d.path}/keep.txt').writeAsStringSync('x');
    expect(await TempExports.sweep(d), 2);
    expect(d.listSync().length, 1);
    await TempExports.deleteAfterShare(File('${d.path}/missing.pdf'));
  });
}
