import 'dart:io';

/// What [PackInstaller] learns about a candidate pack file before it may replace the live one.
class PackReport {
  const PackReport({required this.integrityOk, required this.schemaVersion, required this.tables, required this.segmentCount});
  final bool integrityOk;
  final int schemaVersion;
  final Set<String> tables;
  final int segmentCount;
}

/// A downloaded pack was refused or the swap had to be undone. The previous pack is still the live one when this is thrown.
class PackInstallException implements Exception {
  PackInstallException(this.message, {this.rolledBack = false});
  final String message;

  /// True when the new file was already swapped in and the previous pack had to be restored.
  final bool rolledBack;
  @override
  String toString() => 'PackInstallException: $message';
}

/// Safe pack swap: validate the new bytes first, install through a temp file + rename, keep the previous pack as
/// `<live>.bak`, and restore it if opening the new pack fails. The live database is not closed until the new file has passed
/// every check, so the app never goes without curb data.
class PackInstaller {
  PackInstaller({
    required this.livePath,
    required this.inspect,
    required this.closeLive,
    required this.openLive,
    this.restoreBundled,
    this.expectedSchemaVersion = 3,
    this.requiredTables = const {'meta', 'curb_segments', 'sign_rules'},
    this.minSegments = 100,
    this.minFractionOfCurrent = 0.5,
    Future<void> Function(File from, String to)? rename,
  }) : _rename = rename ?? ((f, to) async => f.rename(to));

  final String livePath;

  /// Opens [path] read-only and reports integrity, schema version, tables and curb_segments row count. May throw for a non-SQLite file.
  final Future<PackReport> Function(String path) inspect;
  final Future<void> Function() closeLive;

  /// Opens the file at [livePath] as the live database and proves it answers a query. Throws if it cannot.
  final Future<void> Function() openLive;

  /// Last resort when even the rollback copy will not open: re-copy the bundled seed asset and open it.
  final Future<void> Function()? restoreBundled;
  final int expectedSchemaVersion;
  final Set<String> requiredTables;

  /// Absolute floor for curb_segments (a real borough pack has ~12k).
  final int minSegments;

  /// New pack must keep at least this fraction of the rows in the pack it replaces.
  final double minFractionOfCurrent;
  final Future<void> Function(File from, String to) _rename;

  String get _newPath => '$livePath.new';
  String get bakPath => '$livePath.bak';

  /// Pure acceptance rule, exposed for tests. Returns null when [r] is acceptable, else the reason.
  String? reject(PackReport r, {int? currentSegments}) {
    if (!r.integrityOk) return 'integrity_check failed';
    if (r.schemaVersion < expectedSchemaVersion) return 'schema ${r.schemaVersion} is older than $expectedSchemaVersion';
    final missing = requiredTables.difference(r.tables);
    if (missing.isNotEmpty) return 'missing tables ${(missing.toList()..sort()).join(', ')}';
    if (r.segmentCount < minSegments) return 'only ${r.segmentCount} curb segments';
    if (currentSegments != null && currentSegments > 0 && r.segmentCount < currentSegments * minFractionOfCurrent) {
      return '${r.segmentCount} curb segments is under ${(minFractionOfCurrent * 100).round()}% of the current $currentSegments';
    }
    return null;
  }

  Future<void> install(File downloaded, {int? currentSegments}) async {
    final candidate = File(_newPath);
    await _deleteQuietly(candidate);
    await downloaded.copy(candidate.path);

    // 1. Validate the exact bytes that will be installed. The live DB is untouched (and still open) if this fails.
    String? why;
    try {
      why = reject(await inspect(candidate.path), currentSegments: currentSegments);
    } catch (e) {
      why = 'not a readable pack ($e)'; // silent-ok: the reason is returned to the caller in PackInstallException
    }
    if (why != null) {
      await _deleteQuietly(candidate);
      throw PackInstallException('Pack rejected: $why. Current data is unchanged.');
    }

    // 2. Swap. Previous pack becomes the rollback copy.
    await closeLive();
    final live = File(livePath);
    final bak = File(bakPath);
    final hadLive = live.existsSync();
    var movedOld = false;
    try {
      await _deleteQuietly(bak);
      if (live.existsSync()) {
        await _rename(live, bak.path);
        movedOld = true;
      }
      await _clearSidecars(livePath);
      await _rename(candidate, livePath);
      await openLive();
    } catch (e) {
      // 3a. The very first rename failed: the previous pack is still at livePath and untouched. Never delete it; just reopen it.
      if (hadLive && !movedOld) {
        await _deleteQuietly(candidate);
        try {
          await openLive();
        } catch (e2) {
          // silent-ok: falls through to the bundled-seed last resort; both reasons end up in the thrown message.
          await _deleteQuietly(live);
          await _lastResort('install failed ($e), reopening the untouched pack failed ($e2)');
        }
        throw PackInstallException('Pack install failed ($e); the previous pack is unchanged.', rolledBack: true);
      }
      // 3b. Roll back: discard whatever sits at livePath, put the previous pack back, reopen it.
      await _deleteQuietly(live);
      await _deleteQuietly(candidate);
      await _clearSidecars(livePath);
      if (movedOld && bak.existsSync()) {
        try {
          await _rename(bak, livePath);
          await openLive();
          throw PackInstallException('Pack install failed ($e); the previous pack was restored.', rolledBack: true);
        } on PackInstallException {
          rethrow;
        } catch (e2) {
          // silent-ok: falls through to the bundled-seed last resort below; both reasons end up in the thrown message.
          await _deleteQuietly(File(livePath));
          await _lastResort('install failed ($e), rollback failed ($e2)');
        }
      }
      await _lastResort('install failed ($e), no rollback copy');
    }
  }

  Future<Never> _lastResort(String reason) async {
    final restore = restoreBundled;
    if (restore != null) {
      try {
        await restore();
      } catch (e) {
        throw PackInstallException('$reason; bundled restore also failed ($e)');
      }
      throw PackInstallException('$reason; the bundled pack was restored.', rolledBack: true);
    }
    throw PackInstallException(reason);
  }

  static Future<void> _deleteQuietly(File f) async {
    try {
      if (f.existsSync()) await f.delete();
    } on FileSystemException {
      // silent-ok: best-effort cleanup of a scratch file; a leftover is overwritten on the next install.
    }
  }

  static Future<void> _clearSidecars(String path) async {
    for (final s in const ['-wal', '-shm', '-journal']) {
      await _deleteQuietly(File('$path$s'));
    }
  }
}
