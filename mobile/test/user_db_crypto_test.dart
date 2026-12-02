// On-device database encryption (finding 2): the migration state machine against a fake database engine.
// The fake models a database file as JSON: {"kind":"plain"|"enc","key":<hex or null>,"tables":{name: rowCount},"uv":N}.
// Real SQLCipher needs a device (the native library is not available to `flutter test`); see backend/SECURITY_FOLLOWUPS.md.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:bronx_curbwatch/core/storage/device_profile_repository.dart' show SecretStore;
import 'package:bronx_curbwatch/core/storage/user_db_crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class _Store implements SecretStore {
  final Map<String, String> m = {};
  bool throwOnRead = false, throwOnWrite = false, dropWrites = false;
  @override
  Future<String?> read(String key) async {
    if (throwOnRead) throw StateError('keystore down');
    return m[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (throwOnWrite) throw StateError('keystore refused');
    if (!dropWrites) m[key] = value;
  }

  @override
  Future<void> delete(String key) async => m.remove(key);
}

class _Gateway implements UserDbGateway {
  bool failExport = false, skewCounts = false, failIntegrity = false, failOpenAfterSwap = false;
  int exports = 0;

  static Map<String, Object?>? _read(String path) {
    final f = File(path);
    if (!f.existsSync()) return null;
    try {
      return jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
    } catch (_) {
      return null; // not our fake format = "not a database"
    }
  }

  @override
  Future<bool> isPlaintext(String path) async => _read(path)?['kind'] == 'plain';

  @override
  Future<bool> opensWithKey(String path, String key) async {
    final j = _read(path);
    if (j == null || j['kind'] != 'enc' || j['key'] != key) return false;
    if (failOpenAfterSwap && File('$path${UserDbCrypto.bakSuffix}').existsSync()) return false; // only true after the swap made the .bak
    return true;
  }

  @override
  Future<void> exportEncrypted(String plainPath, String encPath, String key) async {
    exports++;
    if (failExport) throw StateError('sqlcipher_export failed');
    final j = _read(plainPath)!;
    final tables = Map<String, Object?>.from(j['tables']! as Map);
    if (skewCounts) {
      final k = tables.keys.first;
      tables[k] = (tables[k]! as int) - 1; // a lost row
    }
    File(encPath).writeAsStringSync(jsonEncode({'kind': 'enc', 'key': key, 'tables': tables, 'uv': j['uv']}));
  }

  @override
  Future<Map<String, int>> rowCounts(String path, {String? key}) async {
    final j = _read(path);
    if (j == null) throw StateError('cannot open');
    if (j['kind'] == 'enc' && j['key'] != key) throw StateError('wrong key');
    return {for (final e in (j['tables']! as Map).entries) e.key as String: e.value as int};
  }

  @override
  Future<bool> integrityOk(String path, {String? key}) async => !failIntegrity;
}

String _plain({Map<String, int>? tables}) => jsonEncode({
      'kind': 'plain',
      'key': null,
      'tables': tables ?? {'sessions': 3, 'vault': 5, 'settings': 7, 'user_profile': 1},
      'uv': 1,
    });

void main() {
  late Directory tmp;
  late String live;
  late _Store store;
  late _Gateway gw;
  UserDbMigrator mig() => UserDbMigrator(store: store, gateway: gw, rng: Random(7));
  List<String> names() => tmp.listSync().map((e) => p.basename(e.path)).toList()..sort();

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('userdb');
    live = p.join(tmp.path, UserDbCrypto.fileName);
    store = _Store();
    gw = _Gateway();
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  group('fresh install', () {
    test('no database yet: a key is created, stored and read back; nothing else is written', () async {
      final plan = await mig().prepare(tmp.path);
      expect(plan.mode, UserDbMode.encrypted);
      expect(plan.key, store.m[UserDbCrypto.keyName]);
      expect(UserDbCrypto.validKey(plan.key), isTrue);
      expect(plan.resetNotice, isNull);
      expect(names(), isEmpty);
    });

    test('a keystore that accepts a write but does not keep it is not trusted (memory only, never a plaintext file)', () async {
      store.dropWrites = true;
      final plan = await mig().prepare(tmp.path);
      expect(plan.mode, UserDbMode.memoryOnly);
      expect(plan.key, isNull);
      expect(plan.resetNotice, isNotNull);
    });

    test('keystore refuses the write: memory only', () async {
      store.throwOnWrite = true;
      expect((await mig().prepare(tmp.path)).mode, UserDbMode.memoryOnly);
    });
  });

  group('migration from the plaintext database', () {
    test('row counts of every table match, the plaintext becomes the backup, the next launch drops it', () async {
      File(live).writeAsStringSync(_plain());
      final plan = await mig().prepare(tmp.path);
      expect(plan.mode, UserDbMode.encrypted);
      expect(plan.migratedNow, isTrue);
      final now = jsonDecode(File(live).readAsStringSync()) as Map;
      expect(now['kind'], 'enc');
      expect(now['key'], plan.key);
      expect(now['tables'], {'sessions': 3, 'vault': 5, 'settings': 7, 'user_profile': 1});
      expect(now['uv'], 1, reason: 'user_version carried over');
      expect(names(), ['curbwatch_user.db', 'curbwatch_user.db.bak'], reason: 'plaintext kept as backup until the next good launch');
      expect(jsonDecode(File('$live.bak').readAsStringSync())['kind'], 'plain');

      final again = await mig().prepare(tmp.path);
      expect(again.mode, UserDbMode.encrypted);
      expect(again.migratedNow, isFalse);
      expect(names(), ['curbwatch_user.db'], reason: 'backup erased once the encrypted file opened again');
      expect(gw.exports, 1, reason: 'migrated exactly once');
    });

    test('an empty (zero rows) database migrates too, and an empty table still has to match', () async {
      File(live).writeAsStringSync(_plain(tables: {'sessions': 0, 'vault': 0}));
      final plan = await mig().prepare(tmp.path);
      expect(plan.migratedNow, isTrue);
    });

    test('lost row in the export: nothing is swapped, the plaintext file is byte-identical, the temp file is gone, next launch retries', () async {
      final original = _plain();
      File(live).writeAsStringSync(original);
      gw.skewCounts = true;
      final plan = await mig().prepare(tmp.path);
      expect(plan.mode, UserDbMode.plaintextFallback);
      expect(File(live).readAsStringSync(), original);
      expect(names(), ['curbwatch_user.db']);

      gw.skewCounts = false;
      final retry = await mig().prepare(tmp.path);
      expect(retry.mode, UserDbMode.encrypted);
      expect(retry.migratedNow, isTrue);
    });

    test('integrity_check failure on the encrypted copy: rolled back', () async {
      final original = _plain();
      File(live).writeAsStringSync(original);
      gw.failIntegrity = true;
      final plan = await mig().prepare(tmp.path);
      expect(plan.mode, UserDbMode.plaintextFallback);
      expect(File(live).readAsStringSync(), original);
      expect(names(), ['curbwatch_user.db']);
    });

    test('sqlcipher_export throwing: rolled back, no temp file', () async {
      final original = _plain();
      File(live).writeAsStringSync(original);
      gw.failExport = true;
      final plan = await mig().prepare(tmp.path);
      expect(plan.mode, UserDbMode.plaintextFallback);
      expect(File(live).readAsStringSync(), original);
      expect(names(), ['curbwatch_user.db']);
    });

    test('the swapped-in file fails the second check: the plaintext original is put back (rollback after the swap)', () async {
      final original = _plain();
      File(live).writeAsStringSync(original);
      gw.failOpenAfterSwap = true;
      final plan = await mig().prepare(tmp.path);
      expect(plan.mode, UserDbMode.plaintextFallback);
      expect(File(live).readAsStringSync(), original, reason: 'user data is back exactly as it was');
      expect(names(), ['curbwatch_user.db'], reason: 'no stray encrypted copy or backup');
    });

    test('keystore cannot store a key: the plaintext file is left alone', () async {
      final original = _plain();
      File(live).writeAsStringSync(original);
      store.throwOnWrite = true;
      final plan = await mig().prepare(tmp.path);
      expect(plan.mode, UserDbMode.plaintextFallback);
      expect(File(live).readAsStringSync(), original);
      expect(gw.exports, 0);
    });

    test('a non-empty write-ahead log next to the plaintext file stops the migration (a swap would strand its rows)', () async {
      final original = _plain();
      File(live).writeAsStringSync(original);
      File('$live-wal').writeAsBytesSync([1, 2, 3]);
      final plan = await mig().prepare(tmp.path);
      expect(plan.mode, UserDbMode.plaintextFallback);
      expect(File(live).readAsStringSync(), original);
      expect(gw.exports, 0);
      expect(File('$live-wal').existsSync(), isTrue, reason: 'never deleted');
    });

    test('a key left over from an aborted attempt is reused for the retry', () async {
      File(live).writeAsStringSync(_plain());
      gw.failExport = true;
      await mig().prepare(tmp.path);
      final first = store.m[UserDbCrypto.keyName];
      gw.failExport = false;
      final plan = await mig().prepare(tmp.path);
      expect(plan.key, first);
      expect(plan.migratedNow, isTrue);
    });
  });

  group('keystore trouble must never destroy data', () {
    test('keystore throws while an ENCRYPTED database exists: memory only, file untouched, notice shown', () async {
      File(live).writeAsStringSync(jsonEncode({'kind': 'enc', 'key': 'k' * 64, 'tables': {'vault': 9}, 'uv': 1}));
      final before = File(live).readAsStringSync();
      store.throwOnRead = true;
      final plan = await mig().prepare(tmp.path);
      expect(plan.mode, UserDbMode.memoryOnly);
      expect(plan.resetNotice, UserDbMigrator.lockedNotice);
      expect(File(live).readAsStringSync(), before);
      expect(names(), ['curbwatch_user.db']);
    });

    test('keystore throws while the database is still plaintext: keeps working on it (no regression), retries later', () async {
      final original = _plain();
      File(live).writeAsStringSync(original);
      store.throwOnRead = true;
      final plan = await mig().prepare(tmp.path);
      expect(plan.mode, UserDbMode.plaintextFallback);
      expect(File(live).readAsStringSync(), original);
    });

    test('key lost (store answers "no key") for an encrypted file: file moved aside, new key, empty database, user told', () async {
      final enc = jsonEncode({'kind': 'enc', 'key': 'a' * 64, 'tables': {'vault': 9}, 'uv': 1});
      File(live).writeAsStringSync(enc);
      final plan = await mig().prepare(tmp.path);
      expect(plan.mode, UserDbMode.encrypted);
      expect(plan.resetNotice, UserDbMigrator.resetNotice);
      expect(File(live).existsSync(), isFalse, reason: 'a fresh database is created on open, not by the migrator');
      expect(File('$live.unreadable').readAsStringSync(), enc, reason: 'moved aside, not erased');
      expect(UserDbCrypto.validKey(store.m[UserDbCrypto.keyName]), isTrue);
    });

    test('a stored key that does not open the file (wrong key) is treated the same way and replaced', () async {
      File(live).writeAsStringSync(jsonEncode({'kind': 'enc', 'key': 'b' * 64, 'tables': {'vault': 9}, 'uv': 1}));
      store.m[UserDbCrypto.keyName] = 'c' * 64;
      final plan = await mig().prepare(tmp.path);
      expect(plan.resetNotice, isNotNull);
      expect(plan.key, isNot('c' * 64));
      expect(store.m[UserDbCrypto.keyName], plan.key);
    });

    test('a malformed stored key is treated as lost, never used as a passphrase', () async {
      store.m[UserDbCrypto.keyName] = 'not-hex';
      final plan = await mig().prepare(tmp.path);
      expect(plan.mode, UserDbMode.encrypted);
      expect(UserDbCrypto.validKey(plan.key), isTrue);
      expect(plan.key, isNot('not-hex'));
    });

    test('a second reset replaces the single .unreadable slot (no pile-up)', () async {
      File(live).writeAsStringSync(jsonEncode({'kind': 'enc', 'key': 'a' * 64, 'tables': {'vault': 1}, 'uv': 1}));
      await mig().prepare(tmp.path);
      File(live).writeAsStringSync(jsonEncode({'kind': 'enc', 'key': 'd' * 64, 'tables': {'vault': 2}, 'uv': 1}));
      store.m.remove(UserDbCrypto.keyName);
      await mig().prepare(tmp.path);
      expect(names(), ['curbwatch_user.db.unreadable']);
      expect(jsonDecode(File('$live.unreadable').readAsStringSync())['tables'], {'vault': 2});
    });
  });

  group('wiring guards', () {
    test('only the encryption code names the user database file: nothing else can open it as plain sqflite', () {
      final offenders = <String>[];
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        if (f.path.endsWith('user_db_crypto.dart')) continue;
        final src = f.readAsStringSync();
        if (src.contains('curbwatch_user')) offenders.add(f.path);
      }
      expect(offenders, isEmpty, reason: 'open the user database only through UserDbMigrator / openExistingUserDb');
    });

    test('the user database is opened through sqflite_sqlcipher only', () {
      final src = File('lib/core/storage/local_curb_db.dart').readAsStringSync();
      expect(src, contains('sc.openDatabase(plan.path'));
      expect(src, isNot(contains("openDatabase(\n      p.join(dir, 'curbwatch_user.db')")));
    });
  });

  group('residue and key helpers', () {
    test('secureDelete removes a file, ignores a missing one', () async {
      final f = File(p.join(tmp.path, 'x'))..writeAsBytesSync(List.filled(200000, 7));
      await UserDbCrypto.secureDelete(f.path);
      expect(f.existsSync(), isFalse);
      await UserDbCrypto.secureDelete(p.join(tmp.path, 'missing')); // must not throw
    });

    test('deleteResidue removes the backup, temp, unreadable file and every -wal/-shm/-journal sidecar, but not the live database', () async {
      for (final r in UserDbCrypto.residuePaths(tmp.path)) {
        File(r).writeAsStringSync('x');
      }
      File(live).writeAsStringSync('live');
      await UserDbCrypto.deleteResidue(tmp.path);
      expect(names(), ['curbwatch_user.db']);
    });

    test('keys are 64 lowercase hex characters and differ between calls', () {
      final r = Random.secure();
      final a = UserDbCrypto.newKey(r), b = UserDbCrypto.newKey(r);
      expect(UserDbCrypto.validKey(a), isTrue);
      expect(a, isNot(b));
      expect(UserDbCrypto.validKey('A' * 64), isFalse);
      expect(UserDbCrypto.validKey('a' * 63), isFalse);
      expect(UserDbCrypto.validKey(null), isFalse);
    });
  });
}
