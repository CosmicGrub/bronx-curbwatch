import 'dart:io';

import '../diagnostics/crash_log.dart';
import '../storage/local_curb_db.dart';
import '../sync/curbwatch_api.dart';
import '../sync/freshness_guard.dart';
import '../sync/manifest_signature.dart';

/// Result of one "check for a newer pack" run. [message] is calm, human-readable and safe to show as-is.
class PackSyncResult {
  const PackSyncResult(this.message, {this.installed = false});
  final String message;

  /// True when a new pack replaced the old one (the caller must re-evaluate nearby curbs).
  final bool installed;
}

/// Manifest check, signature gate, download and install of a newer Bronx pack.
///
/// Extracted from `SessionController.syncPack` (audit item A2) with the same decisions: nothing is downloaded when the
/// manifest signature fails, a 429 shows "server is busy", every other failure leaves the current pack untouched.
class PackSyncService {
  PackSyncService({required this.db, required this.api});
  final LocalCurbDb db;
  final CurbWatchApi api;

  Future<PackSyncResult> sync({required Future<String> Function() tempDir}) async {
    try {
      final packs = await api.fetchManifest();
      final bronx = packs.where((p) => p.boroCode == 'B').toList();
      if (bronx.isEmpty) return const PackSyncResult('Server has no Bronx pack yet.');
      final local = await db.packMeta();
      if (local['built_at'] != null && bronx.first.builtAt != null && local['built_at']!.compareTo(bronx.first.builtAt!) >= 0 && local['source'] != 'fixture-synthetic') {
        return PackSyncResult('Bronx pack is up to date (${local['built_at']}).');
      }
      final dir = await tempDir();
      final f = await api.downloadPack(bronx.first, File('$dir/bronx_download.db'));
      await db.installPack(f);
      return PackSyncResult('Installed Bronx pack built ${bronx.first.builtAt}.', installed: true);
    } on ManifestSignatureException catch (e) {
      // Nothing was downloaded or installed; the current pack stays. Calm wording, reason goes to the crash log.
      CrashLog.recordError('pack manifest', e.reason, null);
      return const PackSyncResult('Update check failed. Your current data is unchanged.');
    } on FreshnessException catch (e) {
      // Expired, replayed or unstamped manifest: same outcome as a bad signature.
      CrashLog.recordError('pack manifest freshness', e.reason, null);
      return const PackSyncResult('Update check failed. Your current data is unchanged.');
    } on RateLimitedException catch (e) {
      return PackSyncResult('The server is busy. Try again in ${(e.retryAfter.inSeconds / 60).ceil()} min.');
    } catch (e, st) {
      CrashLog.recordError('pack sync', e, st);
      return PackSyncResult(CrashLog.isOfflineError(e)
          ? 'Could not reach the update server. Your current data is unchanged.'
          : 'Update failed. Your current data is unchanged. Details are in Settings > Diagnostics.');
    }
  }
}
