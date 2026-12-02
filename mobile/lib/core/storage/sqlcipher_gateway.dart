import 'package:path/path.dart' as pth;
import 'package:sqflite_sqlcipher/sqflite.dart' as sc;

import '../diagnostics/crash_log.dart';
import 'device_profile_repository.dart' show SecretStore;
import 'user_db_crypto.dart';

/// The real [UserDbGateway]: SQLCipher through `sqflite_sqlcipher`. Exercised on a device only (the native library is not
/// available to `flutter test`); the logic around it is covered by `user_db_crypto_test.dart` with a fake gateway.
///
/// The key is used as a SQLCipher passphrase (`PRAGMA key`), the same way `openDatabase(password:)` applies it.
class SqlCipherGateway implements UserDbGateway {
  const SqlCipherGateway();

  static String _q(String s) => s.replaceAll("'", "''");

  Future<T> _with<T>(String path, String? key, bool readOnly, Future<T> Function(sc.Database db) body) async {
    final db = await sc.openDatabase(path, password: key, readOnly: readOnly, singleInstance: false);
    try {
      return await body(db);
    } finally {
      await db.close();
    }
  }

  @override
  Future<bool> isPlaintext(String path) async {
    try {
      return await _with(path, null, true, (db) async {
        await db.rawQuery('SELECT count(*) FROM sqlite_master');
        return true;
      });
    } catch (_) {
      // silent-ok: "cannot read without a key" is exactly the answer being asked for (an encrypted or damaged file).
      return false;
    }
  }

  @override
  Future<bool> opensWithKey(String path, String key) async {
    try {
      return await _with(path, key, true, (db) async {
        await db.rawQuery('SELECT count(*) FROM sqlite_master');
        return true;
      });
    } catch (_) {
      // silent-ok: a wrong key / plaintext file / damaged file is the answer being asked for; the caller decides what to do.
      return false;
    }
  }

  @override
  Future<void> exportEncrypted(String plainPath, String encPath, String key) => _with(plainPath, null, false, (db) async {
        final uv = sc.Sqflite.firstIntValue(await db.rawQuery('PRAGMA user_version')) ?? 0;
        await db.execute("ATTACH DATABASE '${_q(encPath)}' AS enc KEY '${_q(key)}'");
        try {
          await db.rawQuery("SELECT sqlcipher_export('enc')");
          await db.execute('PRAGMA enc.user_version = $uv');
        } finally {
          await db.execute('DETACH DATABASE enc');
        }
      });

  @override
  Future<Map<String, int>> rowCounts(String path, {String? key}) => _with(path, key, true, (db) async {
        final names = [for (final r in await db.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'")) r['name'] as String];
        return {
          for (final n in names) n: sc.Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM "${n.replaceAll('"', '""')}"')) ?? 0,
        };
      });

  @override
  Future<bool> integrityOk(String path, {String? key}) => _with(path, key, true, (db) async {
        final r = await db.rawQuery('PRAGMA integrity_check');
        return r.length == 1 && r.first.values.first == 'ok';
      });
}

/// Opens the EXISTING user database without migrating it, for code that runs outside the app's start-up (the WorkManager
/// isolate of the plate watch). Tries the keystore key first, then plaintext (an install whose migration has not run yet).
/// Only the app's own start-up ([UserDbMigrator]) ever converts or resets the file, so the two can never race over it.
Future<sc.Database> openExistingUserDb(String dir, SecretStore store, {bool singleInstance = false}) async {
  final path = pth.join(dir, UserDbCrypto.fileName);
  String? key;
  try {
    key = await store.read(UserDbCrypto.keyName);
  } catch (e, st) {
    CrashLog.recordError('background db key', e, st);
  }
  Future<sc.Database> probe(String? k) async {
    final db = await sc.openDatabase(path, password: k, singleInstance: singleInstance);
    try {
      await db.rawQuery('SELECT count(*) FROM sqlite_master');
      return db;
    } catch (_) {
      await db.close();
      rethrow;
    }
  }

  if (UserDbCrypto.validKey(key)) {
    try {
      return await probe(key);
    } catch (e, st) {
      CrashLog.recordError('background db open (key)', e, st); // fall through: the file may still be plaintext
    }
  }
  return probe(null);
}
