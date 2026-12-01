import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqflite/sqflite.dart';

import '../models/vehicle_profile.dart';
import '../diagnostics/crash_log.dart';

/// Where the per-install device secret lives (Android Keystore-backed, never leaves the device).
abstract class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class KeystoreSecretStore implements SecretStore {
  KeystoreSecretStore([FlutterSecureStorage? s])
      : _s = s ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(encryptedSharedPreferences: true), // AndroidKeyStore master key
              iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
            );
  final FlutterSecureStorage _s;
  @override
  Future<String?> read(String key) => _s.read(key: key);
  @override
  Future<void> write(String key, String value) => _s.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _s.delete(key: key);
}

class ProfileRow {
  const ProfileRow({required this.profileJson, required this.mac, required this.lockedAtMs, required this.mission});
  final String profileJson;
  final String mac;
  final int lockedAtMs;
  final String? mission;
}

/// SQLite `user_profile` singleton row (CHECK(id = 1)).
abstract class ProfileRowStore {
  Future<ProfileRow?> get();
  Future<void> put(ProfileRow row);
  Future<void> setMission(String mission);
  Future<void> clear();
}

class SqfliteProfileRowStore implements ProfileRowStore {
  SqfliteProfileRowStore(this.db);
  final Database db;

  static const createSql = '''
    CREATE TABLE IF NOT EXISTS user_profile(
      id INTEGER PRIMARY KEY CHECK(id = 1),
      profile_json TEXT NOT NULL,
      mac TEXT NOT NULL,
      locked_at INTEGER NOT NULL,
      mission TEXT
    )''';

  @override
  Future<ProfileRow?> get() async {
    final r = await db.query('user_profile', where: 'id = 1', limit: 1);
    if (r.isEmpty) return null;
    final m = r.first;
    return ProfileRow(
      profileJson: m['profile_json'] as String,
      mac: m['mac'] as String,
      lockedAtMs: m['locked_at'] as int,
      mission: m['mission'] as String?,
    );
  }

  @override
  Future<void> put(ProfileRow row) => db.insert(
        'user_profile',
        {'id': 1, 'profile_json': row.profileJson, 'mac': row.mac, 'locked_at': row.lockedAtMs, 'mission': row.mission},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

  @override
  Future<void> setMission(String mission) => db.update('user_profile', {'mission': mission}, where: 'id = 1');

  @override
  Future<void> clear() => db.delete('user_profile');
}

class ProfileLockException implements Exception {
  ProfileLockException(this.message);
  final String message;
  @override
  String toString() => 'ProfileLockException: $message';
}

/// Single-user, hardware-locked vehicle profile.
///
/// * The profile JSON lives in SQLite (`user_profile`, a one-row table).
/// * An HMAC-SHA256 of that JSON is stored beside it, keyed by a random 256-bit secret generated on
///   first lock and kept only in the Android Keystore / iOS Keychain (device-local, excluded from backup).
/// * If the database is restored on another device (secret absent) or edited (MAC mismatch) the profile
///   is rejected and the app falls back to the default civilian profile.
class DeviceProfileRepository {
  DeviceProfileRepository({required this.secrets, required this.rows, DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  final SecretStore secrets;
  final ProfileRowStore rows;
  final DateTime Function() _clock;

  static const _secretKey = 'curbwatch.device_lock_secret.v1';

  bool _tampered = false;

  /// True when a stored profile failed MAC verification on the last [load].
  bool get tamperDetected => _tampered;

  Future<String> _secret({required bool create}) async {
    var s = await secrets.read(_secretKey);
    if (s == null && create) {
      final rnd = Random.secure();
      s = base64Url.encode(List<int>.generate(32, (_) => rnd.nextInt(256)));
      await secrets.write(_secretKey, s);
    }
    return s ?? '';
  }

  String _mac(String secret, String json, int lockedAtMs) =>
      Hmac(sha256, utf8.encode(secret)).convert(utf8.encode('$lockedAtMs|$json')).toString();

  Future<bool> isLocked() async => (await _verified()) != null;

  Future<({VehicleProfile profile, DateTime lockedAt})?> _verified() async {
    final row = await rows.get();
    if (row == null) return null;
    final secret = await _secret(create: false);
    if (secret.isEmpty || _mac(secret, row.profileJson, row.lockedAtMs) != row.mac) {
      _tampered = true;
      return null;
    }
    _tampered = false;
    try {
      final p = VehicleProfile.fromJson((jsonDecode(row.profileJson) as Map).cast<String, Object?>());
      return (profile: p, lockedAt: DateTime.fromMillisecondsSinceEpoch(row.lockedAtMs, isUtc: true));
    } catch (e, st) {
      CrashLog.recordError('vehicle profile decode', e, st); // stored JSON unreadable: treated like tamper, default profile used
      _tampered = true;
      return null;
    }
  }

  /// The locked profile, or the default civilian profile when none is locked / verification fails.
  Future<VehicleProfile> load() async => (await _verified())?.profile ?? VehicleProfile.civilianDefault;

  Future<DateTime?> lockedAt() async => (await _verified())?.lockedAt;

  /// Locks [profile] to this device and returns the Rule Lock-In Receipt. Re-locking an already
  /// locked device requires [replace] (the UI asks the user to confirm).
  Future<RuleLockInReceipt> lock(VehicleProfile profile, {bool replace = false}) async {
    final err = profile.validate();
    if (err != null) throw ProfileLockException(err);
    if (!replace && await isLocked()) {
      throw ProfileLockException('A vehicle is already locked to this device. Unlock it first to change it.');
    }
    final canonical = profile.copyWith(licensePlate: profile.licensePlate.trim().toUpperCase());
    final json = canonical.toCanonicalJson();
    final at = _clock().toUtc();
    final ms = at.millisecondsSinceEpoch;
    final secret = await _secret(create: true);
    final existing = await rows.get();
    await rows.put(ProfileRow(profileJson: json, mac: _mac(secret, json, ms), lockedAtMs: ms, mission: existing?.mission));
    return RuleLockInReceipt.forProfile(canonical, at);
  }

  Future<void> unlock() async {
    await rows.clear();
    await secrets.delete(_secretKey);
    _tampered = false;
  }

  Future<Mission> loadMission() async {
    final row = await rows.get();
    return Mission.values.firstWhere((m) => m.name == row?.mission, orElse: () => Mission.parkUnattended);
  }

  /// Mission is a UI preference stored beside the profile; it is not part of the MAC.
  Future<void> saveMission(Mission m) async {
    if (await rows.get() != null) await rows.setMission(m.name);
  }
}
