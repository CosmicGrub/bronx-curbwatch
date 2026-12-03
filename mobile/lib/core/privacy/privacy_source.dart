import 'dart:io';

import '../models/curb_models.dart';
import '../storage/device_profile_repository.dart';
import '../storage/local_curb_db.dart';
import '../storage/user_db_crypto.dart';

/// The user-owned data CurbWatch keeps on the phone, behind a small interface so export and wipe are testable
/// without SQLite. The curb pack (public NYC data) is deliberately not part of it.
abstract class PrivacySource {
  Future<List<VaultEntry>> vault();
  Future<List<ParkingSession>> sessions();
  Future<Map<String, String>> settings();

  /// The locked vehicle profile as JSON (plate and dimensions), or null when none is locked. Never includes the MAC.
  Future<Map<String, Object?>?> vehicleProfile();

  /// Steps per local day (empty when step counting was never on). Part of "Export my data".
  Future<Map<String, int>> stepsByDay() async => const {};

  /// Delete the vault, parking history, the saved profile row and every setting (the pack revision marker is kept
  /// so the bundled curb pack is not re-copied on the next start).
  Future<void> wipeUserData();

  /// How many user rows are still in the database (vault, sessions, saved profile, settings other than [DbPrivacySource.keepOnWipe]).
  /// "Delete all my data" re-checks this after [wipeUserData] and refuses to report success unless it is zero.
  Future<int> remainingUserRows();
}

class DbPrivacySource implements PrivacySource {
  DbPrivacySource(this.db, this.profiles, {this.userDbDir});
  final LocalCurbDb db;
  final DeviceProfileRepository profiles;

  /// Folder of the user database. When set, the plaintext backup, temp and unreadable files that the encryption
  /// migration can leave next to it are erased by the wipe and counted by [remainingUserRows] (a plaintext copy of the
  /// vault must not survive "Delete all my data").
  final String? userDbDir;

  /// Settings that are bookkeeping for the curb pack, not user data.
  static const keepOnWipe = {'seed_rev'};

  @override
  Future<List<VaultEntry>> vault() => db.listVault();

  @override
  Future<List<ParkingSession>> sessions() => db.sessionHistory(limit: 100000);

  @override
  Future<Map<String, String>> settings() async => {for (final r in await db.user.query('settings')) r['k'] as String: r['v'] as String};

  @override
  Future<Map<String, int>> stepsByDay() => db.stepsByDay();

  @override
  Future<Map<String, Object?>?> vehicleProfile() async => await profiles.isLocked() ? (await profiles.load()).toJson() : null;

  /// Tables holding user data, and where the rows live.
  static const userTables = ['vault', 'sessions', 'user_profile', 'act_steps_day', 'act_step_state'];

  @override
  Future<void> wipeUserData() async {
    // Residue: with secure_delete a DELETE overwrites the freed pages with zeros (a plain DELETE leaves plates and
    // coordinates readable in the file), and VACUUM then rebuilds the file without free pages. The pragma is a query, not a statement.
    await db.user.rawQuery('PRAGMA secure_delete = ON');
    await db.user.transaction((txn) async {
      final existing = {for (final r in await txn.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'")) r['name'] as String};
      for (final t in userTables) {
        if (existing.contains(t)) await txn.delete(t); // tolerate a table an old install never created
      }
      if (existing.contains('settings')) {
        final marks = List.filled(keepOnWipe.length, '?').join(',');
        await txn.delete('settings', where: 'k NOT IN ($marks)', whereArgs: keepOnWipe.toList());
      }
    });
    await db.user.execute('VACUUM');
    await db.user.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)'); // fold any write-ahead log back in and empty it
    final dir = userDbDir;
    if (dir != null) await UserDbCrypto.deleteResidue(dir); // migration backup (plaintext), temp and moved-aside files
  }

  @override
  Future<int> remainingUserRows() async {
    final existing = {for (final r in await db.user.rawQuery("SELECT name FROM sqlite_master WHERE type = 'table'")) r['name'] as String};
    var n = 0;
    Future<int> count(String sql, [List<Object?>? args]) async => ((await db.user.rawQuery(sql, args)).first['n'] as num).toInt();
    for (final t in userTables) {
      if (existing.contains(t)) n += await count('SELECT COUNT(*) AS n FROM $t');
    }
    if (existing.contains('settings')) {
      final marks = List.filled(keepOnWipe.length, '?').join(',');
      n += await count('SELECT COUNT(*) AS n FROM settings WHERE k NOT IN ($marks)', keepOnWipe.toList());
    }
    final dir = userDbDir;
    if (dir != null) n += UserDbCrypto.residuePaths(dir).where((r) => File(r).existsSync()).length; // each leftover file counts as data remaining
    return n;
  }
}
