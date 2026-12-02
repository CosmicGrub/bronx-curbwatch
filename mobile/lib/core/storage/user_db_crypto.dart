import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../diagnostics/crash_log.dart';
import 'device_profile_repository.dart' show SecretStore;

/// On-device encryption of `curbwatch_user.db` (finding 2): vault, sessions, profile row and settings.
/// The public seed and transit packs stay plain. This file holds the state machine; it imports no database plugin, so every
/// branch is unit-tested with a fake [UserDbGateway]. The real gateway is `sqlcipher_gateway.dart`.
///
/// Key: 32 random bytes (hex, 64 chars) in the Android Keystore / iOS Keychain through [SecretStore] under [keyName].
/// The WorkManager isolate reads the same store.
///
/// Never-lose-data rules, in order of importance:
///  * the plaintext file is never deleted before the encrypted copy is built, row-counted table by table, integrity-checked,
///    swapped in, reopened and row-counted again;
///  * every failure before the end rolls back to the untouched plaintext file, which the app keeps using (and the migration is
///    retried at the next launch);
///  * a keystore that THROWS never causes a delete (only a keystore that answers "no key" for an encrypted file does, and even
///    then the unreadable file is moved aside, not erased);
///  * the plaintext backup `.bak` is kept until the encrypted file has opened successfully once more, then overwritten and deleted.
class UserDbCrypto {
  UserDbCrypto._();

  static const keyName = 'curbwatch.db_key.v1';
  static const fileName = 'curbwatch_user.db';
  static const tmpSuffix = '.enc.tmp';
  static const bakSuffix = '.bak';
  static const unreadableSuffix = '.unreadable';

  static bool validKey(String? k) => k != null && RegExp(r'^[0-9a-f]{64}$').hasMatch(k);

  static String newKey(Random rng) => List.generate(32, (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

  /// Files that [UserDbMigrator] can leave next to the live database; "Delete all my data" removes them too.
  static List<String> residuePaths(String dir) {
    final live = p.join(dir, fileName);
    return [
      '$live$tmpSuffix',
      '$live$bakSuffix',
      '$live$unreadableSuffix',
      for (final base in [live, '$live$tmpSuffix', '$live$bakSuffix', '$live$unreadableSuffix']) ...['$base-wal', '$base-shm', '$base-journal'],
    ];
  }

  /// Overwrite with zeros, then delete (best effort for flash storage; the files are small). Never throws.
  static Future<void> secureDelete(String path) async {
    try {
      final f = File(path);
      if (!f.existsSync()) return;
      try {
        final len = f.lengthSync();
        if (len > 0) {
          final raf = await f.open(mode: FileMode.writeOnly);
          try {
            final zeros = List<int>.filled(64 * 1024, 0);
            var left = len;
            while (left > 0) {
              final n = left < zeros.length ? left : zeros.length;
              await raf.writeFrom(zeros, 0, n);
              left -= n;
            }
            await raf.flush();
          } finally {
            await raf.close();
          }
        }
      } catch (e, st) {
        CrashLog.recordError('user db overwrite', e, st); // still delete below
      }
      await f.delete();
    } catch (e, st) {
      CrashLog.recordError('user db delete', e, st);
    }
  }

  static Future<void> deleteResidue(String dir) async {
    for (final r in residuePaths(dir)) {
      await secureDelete(r);
    }
  }
}

/// What the real database engine must offer; faked in tests.
abstract class UserDbGateway {
  /// True when [path] opens WITHOUT a key and its schema reads (a plaintext SQLite file; a zero-byte file counts).
  Future<bool> isPlaintext(String path);

  /// True when [path] opens with [key] and its schema reads.
  Future<bool> opensWithKey(String path, String key);

  /// Writes every table, index and the `user_version` of the plaintext [plainPath] into a NEW encrypted file at [encPath].
  Future<void> exportEncrypted(String plainPath, String encPath, String key);

  /// Row count of every table (sqlite_master, without `sqlite_%`), read with [key] (null = plaintext).
  Future<Map<String, int>> rowCounts(String path, {String? key});

  /// `PRAGMA integrity_check` answers exactly `ok`.
  Future<bool> integrityOk(String path, {String? key});
}

enum UserDbMode {
  /// Opened with the key. The normal state.
  encrypted,

  /// The file is still plaintext this launch (migration failed or the keystore is down); the app keeps working and retries next launch.
  plaintextFallback,

  /// Nothing can be opened safely (keystore down and the file is encrypted or missing): an in-memory database for this session only.
  /// The file on disk is untouched.
  memoryOnly,
}

class UserDbPlan {
  const UserDbPlan({required this.mode, required this.path, this.key, this.migratedNow = false, this.resetNotice, this.detail = ''});

  final UserDbMode mode;
  final String path;

  /// Hex key for [UserDbMode.encrypted], null otherwise.
  final String? key;
  final bool migratedNow;

  /// Plain-language text for the user when saved data was lost or is locked; null in the normal case.
  final String? resetNotice;

  /// Technical reason (never contains data), for the diagnostic log and tests.
  final String detail;
}

class UserDbMigrator {
  UserDbMigrator({required this.store, required this.gateway, Random? rng}) : _rng = rng ?? Random.secure();

  final SecretStore store;
  final UserDbGateway gateway;
  final Random _rng;

  static const lockedNotice =
      'Secure storage is not available right now, so your saved data is locked and nothing you do in this session will be kept. Your data on the phone has not been changed; restart the phone or the app to try again.';
  static const resetNotice =
      'Your saved data could not be unlocked on this phone (its security key was lost, for example after a restore), so it was reset. Nothing was sent anywhere. The unreadable copy is erased by "Delete all my data".';

  Future<UserDbPlan> prepare(String dir) async {
    final live = p.join(dir, UserDbCrypto.fileName);
    final exists = File(live).existsSync();

    String? key;
    var storeDown = false;
    try {
      key = await store.read(UserDbCrypto.keyName);
      if (key != null && !UserDbCrypto.validKey(key)) {
        CrashLog.recordError('user db key', 'stored key is malformed; treated as lost', null);
        key = null;
      }
    } catch (e, st) {
      CrashLog.recordError('user db key read', e, st);
      storeDown = true;
    }

    if (storeDown) {
      // Do not touch anything on disk: the key may well still exist.
      if (exists && await _safe(() => gateway.isPlaintext(live))) {
        return UserDbPlan(mode: UserDbMode.plaintextFallback, path: live, detail: 'keystore down, file still plaintext');
      }
      return UserDbPlan(mode: UserDbMode.memoryOnly, path: live, resetNotice: lockedNotice, detail: 'keystore down');
    }

    if (!exists) {
      final k = key ?? await _createKey();
      if (k == null) return UserDbPlan(mode: UserDbMode.memoryOnly, path: live, resetNotice: lockedNotice, detail: 'cannot store a new key');
      await UserDbCrypto.deleteResidue(dir); // a stale backup or temp file must not outlive its database
      return UserDbPlan(mode: UserDbMode.encrypted, path: live, key: k, detail: 'new encrypted database');
    }

    if (key != null && await _safe(() => gateway.opensWithKey(live, key!))) {
      // Opened with the key a second time: the migration (if any) is proven good, so the plaintext backup can go now.
      await _dropBackups(live);
      return UserDbPlan(mode: UserDbMode.encrypted, path: live, key: key, detail: 'encrypted');
    }

    if (await _safe(() => gateway.isPlaintext(live))) return _migrate(dir, live, key);

    // Neither plaintext nor openable with the key: the key is lost or does not belong to this file, or the file is damaged.
    return _resetUnreadable(dir, live);
  }

  Future<bool> _safe(Future<bool> Function() f) async {
    try {
      return await f();
    } catch (e, st) {
      CrashLog.recordError('user db probe', e, st);
      return false;
    }
  }

  /// Writes a fresh key and reads it back. Null when the store refuses.
  Future<String?> _createKey() async {
    try {
      final k = UserDbCrypto.newKey(_rng);
      await store.write(UserDbCrypto.keyName, k);
      final back = await store.read(UserDbCrypto.keyName);
      return back == k ? k : null;
    } catch (e, st) {
      CrashLog.recordError('user db key create', e, st);
      return null;
    }
  }

  Future<void> _dropBackups(String live) async {
    for (final s in [UserDbCrypto.bakSuffix, UserDbCrypto.tmpSuffix, '${UserDbCrypto.bakSuffix}-wal', '${UserDbCrypto.bakSuffix}-shm', '${UserDbCrypto.bakSuffix}-journal']) {
      await UserDbCrypto.secureDelete('$live$s');
    }
  }

  static bool _sameCounts(Map<String, int> a, Map<String, int> b) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }

  Future<UserDbPlan> _migrate(String dir, String live, String? existingKey) async {
    final tmp = '$live${UserDbCrypto.tmpSuffix}';
    final bak = '$live${UserDbCrypto.bakSuffix}';
    UserDbPlan stayPlain(String why) {
      CrashLog.recordError('user db migrate', 'kept plaintext, will retry next launch: $why', null);
      return UserDbPlan(mode: UserDbMode.plaintextFallback, path: live, detail: why);
    }

    final key = existingKey ?? await _createKey();
    if (key == null) return stayPlain('no key could be stored');
    try {
      await UserDbCrypto.secureDelete(tmp);
      await UserDbCrypto.secureDelete('$tmp-wal');
      await UserDbCrypto.secureDelete('$tmp-shm');

      final plainCounts = await gateway.rowCounts(live);
      // Reading closed the connection; a leftover WAL with content would mean data that a file swap would strand.
      final wal = File('$live-wal');
      if (wal.existsSync() && wal.lengthSync() > 0) return stayPlain('plaintext database has an uncheckpointed WAL');

      await gateway.exportEncrypted(live, tmp, key);
      final encCounts = await gateway.rowCounts(tmp, key: key);
      if (!_sameCounts(plainCounts, encCounts)) {
        await UserDbCrypto.secureDelete(tmp);
        return stayPlain('row counts differ after export');
      }
      if (!await gateway.integrityOk(tmp, key: key)) {
        await UserDbCrypto.secureDelete(tmp);
        return stayPlain('integrity_check failed on the encrypted copy');
      }

      // Swap: live -> .bak, tmp -> live, with a rollback at each step.
      await UserDbCrypto.secureDelete(bak);
      File(live).renameSync(bak);
      try {
        File(tmp).renameSync(live);
      } catch (e, st) {
        CrashLog.recordError('user db swap', e, st);
        File(bak).renameSync(live); // roll back
        await UserDbCrypto.secureDelete(tmp);
        return stayPlain('swap failed');
      }

      // Prove the file now in place.
      var good = false;
      try {
        good = await gateway.opensWithKey(live, key) && _sameCounts(plainCounts, await gateway.rowCounts(live, key: key));
      } catch (e, st) {
        CrashLog.recordError('user db post-swap check', e, st);
      }
      if (!good) {
        await UserDbCrypto.secureDelete(live);
        File(bak).renameSync(live); // roll back to the untouched plaintext
        return stayPlain('post-swap verification failed');
      }
      return UserDbPlan(mode: UserDbMode.encrypted, path: live, key: key, migratedNow: true, detail: 'migrated ${plainCounts.values.fold<int>(0, (a, b) => a + b)} rows');
    } catch (e, st) {
      CrashLog.recordError('user db migrate', e, st);
      // Whatever happened, the plaintext file must be back in place.
      try {
        if (!File(live).existsSync() && File(bak).existsSync()) File(bak).renameSync(live);
        await UserDbCrypto.secureDelete(tmp);
      } catch (e2, st2) {
        CrashLog.recordError('user db rollback', e2, st2);
      }
      return stayPlain('exception ${e.runtimeType}');
    }
  }

  Future<UserDbPlan> _resetUnreadable(String dir, String live) async {
    // Move the file aside instead of erasing it (a transient engine error must not destroy a database). One slot only.
    try {
      final aside = '$live${UserDbCrypto.unreadableSuffix}';
      await UserDbCrypto.secureDelete(aside);
      File(live).renameSync(aside);
      for (final s in ['-wal', '-shm', '-journal']) {
        await UserDbCrypto.secureDelete('$live$s');
      }
    } catch (e, st) {
      CrashLog.recordError('user db move aside', e, st);
      return UserDbPlan(mode: UserDbMode.memoryOnly, path: live, resetNotice: lockedNotice, detail: 'could not move the unreadable file aside');
    }
    final k = await _createKey(); // a new key: the old one (if any) does not open this file
    if (k == null) return UserDbPlan(mode: UserDbMode.memoryOnly, path: live, resetNotice: lockedNotice, detail: 'cannot store a new key after reset');
    return UserDbPlan(mode: UserDbMode.encrypted, path: live, key: k, resetNotice: resetNotice, detail: 'unreadable database moved aside; started empty');
  }
}
