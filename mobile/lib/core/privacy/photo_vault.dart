import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:path_provider/path_provider.dart';

import '../diagnostics/crash_log.dart';
import '../storage/device_profile_repository.dart' show KeystoreSecretStore, SecretStore;

/// Thrown by [PhotoVault.store] when a photo could not be kept encrypted. Nothing was stored in plain form.
class PhotoStoreException implements Exception {
  const PhotoStoreException(this.reason, {required this.keystoreUnavailable});
  final String reason;

  /// True when the cause is the key store (as opposed to a disk or source-file error).
  final bool keystoreUnavailable;

  /// Plain-language text for a snackbar.
  String get userMessage => keystoreUnavailable
      ? 'Not saved: secure storage is unavailable on this phone, and CurbWatch never keeps a photo unencrypted. Try again after unlocking the phone or restarting it.'
      : 'Not saved: the photo could not be written securely. Check free storage and try again.';

  @override
  String toString() => 'PhotoStoreException($reason)';
}

/// Where the photo key lives. The default implementation uses the same Android Keystore / iOS Keychain wrapper as the
/// vehicle-profile lock ([KeystoreSecretStore]). Returning null from [key] means "secure storage is not usable".
abstract class PhotoKeyProvider {
  /// The 256-bit key, creating it when [create] is true and none exists. Null when unavailable.
  Future<List<int>?> key({required bool create});

  /// Forget the key (used by "Delete all my data"; encrypted files become unreadable even if a copy survived).
  Future<void> destroy();
}

class SecretStoreKeyProvider implements PhotoKeyProvider {
  SecretStoreKeyProvider([SecretStore? store, Random? rng])
      : _store = store ?? KeystoreSecretStore(),
        _rng = rng ?? Random.secure();
  final SecretStore _store;
  final Random _rng;
  static const storageKey = 'curbwatch.photo_key.v1';

  List<int>? _cached;
  Future<void> _chain = Future<void>.value();

  /// Single-flight: every call is queued behind the previous one, so concurrent first reads (several thumbnails on the
  /// first launch after an upgrade) can never create two different keys and overwrite each other. A failed attempt
  /// is not cached, so the next call retries.
  @override
  Future<List<int>?> key({required bool create}) {
    final r = _chain.then((_) => _load(create));
    _chain = r.then((_) {}, onError: (Object _) {});
    return r;
  }

  Future<List<int>?> _load(bool create) async {
    final hit = _cached;
    if (hit != null) return hit;
    try {
      final existing = await _store.read(storageKey);
      if (existing != null && existing.isNotEmpty) {
        final k = base64Url.decode(existing);
        if (k.length == 32) return _cached = k;
      }
      if (!create) return null;
      final k = List<int>.generate(32, (_) => _rng.nextInt(256));
      await _store.write(storageKey, base64Url.encode(k));
      return _cached = k;
    } catch (e, st) {
      CrashLog.recordError('photo key store', e, st);
      return null;
    }
  }

  @override
  Future<void> destroy() {
    final r = _chain.then((_) async {
      _cached = null;
      try {
        await _store.delete(storageKey);
      } catch (e, st) {
        CrashLog.recordError('photo key delete', e, st);
      }
    });
    _chain = r;
    return r;
  }
}

/// App-level encryption at rest for evidence photos (receipts, tickets, paper signs).
///
/// What this is: every photo CurbWatch keeps is written as AES-256-GCM ciphertext (`CWP1` magic, 12-byte random nonce,
/// 16-byte tag, data) using a random key held in the Android Keystore / iOS Keychain through flutter_secure_storage.
/// A copied app-data directory, a rooted-file browser or a stray backup shows only ciphertext.
///
/// What this is NOT: it is not a substitute for the device lock. While the phone is unlocked the app (and anything
/// running as the app) can decrypt, the plaintext exists in memory and in the image cache, the OCR step reads the
/// picker's cache copy before it is encrypted, and shared exports (dispute PDF, "Export my data") are deliberately
/// plain. The SQLite vault/settings text (plates, OCR text) is not encrypted by this class.
///
/// Failure policy (FAIL CLOSED, finding 9): if secure storage is unavailable, or the encrypted copy cannot be written and
/// verified, [store] throws [PhotoStoreException] and NOTHING is kept: no plaintext copy is written to the vault and the
/// picker's plain cache copy is deleted when `deleteSource` is set, so no database row can point at a plain photo. The user
/// is told the photo was not saved. [protection] and Settings say the same. Reads never throw; legacy plain files written by
/// older builds stay readable (they are encrypted in place the first time a key is available).
class PhotoVault {
  PhotoVault({required PhotoKeyProvider keys, Future<Directory> Function()? directory, Random? rng})
      : _keys = keys,
        _dirFn = directory ?? _defaultDir,
        _rng = rng ?? Random.secure();

  /// The process-wide instance used by the app (tests construct their own).
  static PhotoVault instance = PhotoVault(keys: SecretStoreKeyProvider());

  static Future<Directory> _defaultDir() async => Directory('${(await getApplicationSupportDirectory()).path}/vault');

  final PhotoKeyProvider _keys;
  final Future<Directory> Function() _dirFn;
  final Random _rng;
  static final _alg = AesGcm.with256bits();
  static const _magic = [0x43, 0x57, 0x50, 0x31]; // "CWP1"
  static const _nonceLen = 12, _macLen = 16;
  static const encryptedExtension = '.cwenc';

  /// Result of the most recent attempt: true = encrypted, false = fell back to plain, null = not tried yet.
  bool? _lastEncrypted;
  String? get protection => switch (_lastEncrypted) {
        true => 'Photos are encrypted on this phone (AES-256, key in the Android Keystore).',
        false => 'Secure storage is unavailable on this phone, so new photos are NOT saved (CurbWatch never stores a photo unencrypted).',
        null => null,
      };
  bool? get lastEncrypted => _lastEncrypted;

  static bool isEncrypted(List<int> bytes) =>
      bytes.length >= _magic.length + _nonceLen + _macLen && bytes[0] == _magic[0] && bytes[1] == _magic[1] && bytes[2] == _magic[2] && bytes[3] == _magic[3];

  Future<Directory> directory() async {
    final d = await _dirFn();
    if (!d.existsSync()) d.createSync(recursive: true);
    return d;
  }

  /// Probe the key store without storing anything (for the Settings status line).
  Future<bool> probe() async {
    final k = await _keys.key(create: true);
    _lastEncrypted = k != null;
    return k != null;
  }

  Future<Uint8List> _encrypt(List<int> clear, List<int> key) async {
    final nonce = List<int>.generate(_nonceLen, (_) => _rng.nextInt(256));
    final box = await _alg.encrypt(clear, secretKey: SecretKey(key), nonce: nonce);
    final out = BytesBuilder(copy: false)
      ..add(_magic)
      ..add(box.nonce)
      ..add(box.mac.bytes)
      ..add(box.cipherText);
    return out.toBytes();
  }

  Future<Uint8List?> _decrypt(Uint8List data, List<int> key) async {
    final nonce = data.sublist(4, 4 + _nonceLen);
    final mac = data.sublist(4 + _nonceLen, 4 + _nonceLen + _macLen);
    final cipher = data.sublist(4 + _nonceLen + _macLen);
    final clear = await _alg.decrypt(SecretBox(cipher, nonce: nonce, mac: Mac(mac)), secretKey: SecretKey(key));
    return Uint8List.fromList(clear);
  }

  /// Encrypts [clear], writes it beside [target], reads it back from disk and decrypts it; only if that round-trip equals
  /// [clear] is [target] replaced (atomic rename). On any failure the temp file is removed and [target] is untouched.
  Future<void> _writeEncryptedVerified(File target, Uint8List clear, List<int> key) async {
    final tmp = File('${target.path}.tmp');
    try {
      await tmp.writeAsBytes(await _encrypt(clear, key), flush: true);
      final back = await _decrypt(await tmp.readAsBytes(), key);
      if (back == null || back.length != clear.length) throw StateError('round-trip length mismatch');
      for (var i = 0; i < clear.length; i++) {
        if (back[i] != clear[i]) throw StateError('round-trip content mismatch');
      }
      await tmp.rename(target.path);
    } catch (_) {
      try {
        if (tmp.existsSync()) tmp.deleteSync();
      } catch (e, st) {
        CrashLog.recordError('vault temp cleanup', e, st);
      }
      rethrow;
    }
  }

  /// Copy [srcPath] into app storage as `<id>.cwenc` (AES-256-GCM, verified by a read-back) and return that path.
  /// With [deleteSource] the original (the picker's cache copy) is removed after a successful write AND when the write
  /// fails, so a plain copy never outlives a failed save.
  /// Throws [PhotoStoreException] when there is no key or the encrypted write fails; nothing plain is left in the vault.
  Future<String> store(String srcPath, String id, {bool deleteSource = false}) async {
    Future<void> dropSource() async {
      if (!deleteSource) return;
      try {
        final f = File(srcPath);
        if (f.existsSync()) await f.delete();
      } catch (e, st) {
        CrashLog.recordError('vault source cleanup', e, st);
      }
    }

    final String dest;
    try {
      final dir = await directory();
      final clear = await File(srcPath).readAsBytes();
      final key = await _keys.key(create: true);
      if (key == null) {
        _lastEncrypted = false;
        CrashLog.recordError('vault photo store', 'secure storage unavailable: photo not stored (fail closed)', null);
        await dropSource();
        throw const PhotoStoreException('no key', keystoreUnavailable: true);
      }
      dest = '${dir.path}/$id$encryptedExtension';
      await _writeEncryptedVerified(File(dest), clear, key);
      _lastEncrypted = true;
    } on PhotoStoreException {
      rethrow;
    } catch (e, st) {
      CrashLog.recordError('vault photo store', e, st);
      await dropSource();
      throw PhotoStoreException('write failed: ${e.runtimeType}', keystoreUnavailable: false);
    }
    if (srcPath != dest) await dropSource();
    return dest;
  }

  /// Plain bytes of a stored photo, or null when missing/unreadable (never throws).
  ///
  /// Legacy plain files are encrypted in place on first read (same path, so database rows stay valid) when a key is
  /// available. Callers must always read through this method: a migrated `.jpg` no longer decodes as an image on its own.
  Future<Uint8List?> read(String path) async {
    try {
      final f = File(path);
      if (!f.existsSync()) return null;
      final data = await f.readAsBytes();
      if (isEncrypted(data)) {
        final key = await _keys.key(create: false);
        if (key == null) {
          CrashLog.recordError('vault photo read', 'encrypted photo but no key available', null);
          return null;
        }
        return await _decrypt(data, key);
      }
      await _migrateInPlace(f, data);
      return data;
    } catch (e, st) {
      CrashLog.recordError('vault photo read', e, st); // wrong key / corrupt file: the UI shows a placeholder
      return null;
    }
  }

  final _migrating = <String, Future<void>>{};

  /// Runs [body] for [path] only after earlier work on the same path has finished. Two readers of one legacy photo (a thumbnail
  /// and the export, say) would otherwise write the same `.tmp` file at once and one could rename the other's half-written data.
  Future<T> _exclusive<T>(String path, Future<T> Function() body) {
    final prev = _migrating[path] ?? Future<void>.value();
    final done = Completer<void>();
    final mine = done.future;
    _migrating[path] = mine;
    return prev.then((_) => body()).whenComplete(() {
      done.complete();
      if (identical(_migrating[path], mine)) _migrating.remove(path);
    });
  }

  /// True when the file is now ciphertext.
  Future<bool> _migrateInPlace(File f, Uint8List plain) => _exclusive(f.path, () async {
        try {
          final head = f.existsSync() ? await f.readAsBytes() : null;
          if (head == null) return false; // deleted meanwhile
          if (isEncrypted(head)) return true; // an earlier caller already converted it
          final key = await _keys.key(create: true);
          if (key == null) {
            _lastEncrypted = false;
            return false;
          }
          await _writeEncryptedVerified(f, head, key); // the plain original is replaced only after a verified round-trip
          _lastEncrypted = true;
          return true;
        } catch (e, st) {
          CrashLog.recordError('vault photo migrate', e, st); // the plain file stays readable; retried on the next read
          return false;
        }
      });

  /// Encrypt every plain file under [paths] now (optional eager migration). Returns how many were converted.
  Future<int> migrateAll(Iterable<String> paths) async {
    var n = 0;
    for (final p in paths) {
      try {
        final f = File(p);
        if (!f.existsSync()) continue;
        final data = await f.readAsBytes();
        if (isEncrypted(data)) continue;
        if (await _migrateInPlace(f, data)) n++;
      } catch (e, st) {
        CrashLog.recordError('vault photo migrate all', e, st);
      }
    }
    return n;
  }

  /// Delete one stored photo (when its vault entry is deleted). Never throws.
  Future<void> delete(String path) async {
    try {
      final f = File(path);
      if (f.existsSync()) await f.delete();
    } catch (e, st) {
      CrashLog.recordError('vault photo delete', e, st);
    }
  }

  /// Delete every stored photo and forget the key. Returns the number of files removed.
  Future<int> deleteAll() async {
    var n = 0;
    try {
      final d = await _dirFn();
      if (d.existsSync()) {
        n = d.listSync(recursive: true).whereType<File>().length;
        d.deleteSync(recursive: true); // nested folders too
      }
    } catch (e, st) {
      CrashLog.recordError('vault photo wipe', e, st);
    }
    await _keys.destroy();
    _lastEncrypted = null;
    return n;
  }
}
