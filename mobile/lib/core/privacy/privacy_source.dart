import '../models/curb_models.dart';
import '../storage/device_profile_repository.dart';
import '../storage/local_curb_db.dart';

/// The user-owned data CurbWatch keeps on the phone, behind a small interface so export and wipe are testable
/// without SQLite. The curb pack (public NYC data) is deliberately not part of it.
abstract class PrivacySource {
  Future<List<VaultEntry>> vault();
  Future<List<ParkingSession>> sessions();
  Future<Map<String, String>> settings();

  /// The locked vehicle profile as JSON (plate and dimensions), or null when none is locked. Never includes the MAC.
  Future<Map<String, Object?>?> vehicleProfile();

  /// Delete the vault, parking history, the saved profile row and every setting (the pack revision marker is kept
  /// so the bundled curb pack is not re-copied on the next start).
  Future<void> wipeUserData();
}

class DbPrivacySource implements PrivacySource {
  DbPrivacySource(this.db, this.profiles);
  final LocalCurbDb db;
  final DeviceProfileRepository profiles;

  /// Settings that are bookkeeping for the curb pack, not user data.
  static const keepOnWipe = {'seed_rev'};

  @override
  Future<List<VaultEntry>> vault() => db.listVault();

  @override
  Future<List<ParkingSession>> sessions() => db.sessionHistory(limit: 100000);

  @override
  Future<Map<String, String>> settings() async => {for (final r in await db.user.query('settings')) r['k'] as String: r['v'] as String};

  @override
  Future<Map<String, Object?>?> vehicleProfile() async => await profiles.isLocked() ? (await profiles.load()).toJson() : null;

  @override
  Future<void> wipeUserData() async {
    await db.user.transaction((txn) async {
      final existing = {for (final r in await txn.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'")) r['name'] as String};
      for (final t in const ['vault', 'sessions', 'user_profile']) {
        if (existing.contains(t)) await txn.delete(t); // tolerate a table an old install never created
      }
      if (existing.contains('settings')) {
        final marks = List.filled(keepOnWipe.length, '?').join(',');
        await txn.delete('settings', where: 'k NOT IN ($marks)', whereArgs: keepOnWipe.toList());
      }
    });
  }
}
