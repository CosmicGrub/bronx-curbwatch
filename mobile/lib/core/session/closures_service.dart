import 'dart:convert';

import '../diagnostics/crash_log.dart';
import '../models/override_state.dart';
import '../storage/local_curb_db.dart';
import '../sync/nyc_open_data.dart';

/// Street-work closures from NYC Open Data, cached in the settings table for 6 hours so they still show offline.
///
/// Extracted from `SessionController` (audit item A2). The controller keeps its public `closures`, `openData` and
/// `refreshClosures` API and delegates here; it still owns re-evaluating the nearby curbs afterwards.
class ClosuresService {
  ClosuresService({required this.db, NycOpenData? openData}) : openData = openData ?? NycOpenData();
  final LocalCurbDb db;

  /// Also used directly by the vault (plate lookup, 311 status), which is why the controller exposes it.
  final NycOpenData openData;

  List<NycClosure> closures = const [];

  static const cacheTtl = Duration(hours: 6);
  static const closuresKey = 'closures_json';
  static const closuresAtKey = 'closures_at';

  /// Loads the cached closures and, when the cache is older than [cacheTtl] (or [force]), fetches fresh ones.
  /// Never throws: offline or API errors keep whatever is cached.
  Future<void> refresh({bool force = false}) async {
    try {
      final cachedAt = DateTime.tryParse(await db.getSetting(closuresAtKey) ?? '');
      final cached = await db.getSetting(closuresKey);
      if (closures.isEmpty && cached != null) {
        try {
          closures = [for (final j in (jsonDecode(cached) as List)) NycClosure.fromJson(j as Map)];
        } catch (e, st) {
          // A damaged cache must not block the refresh below, or the cache would never be rewritten.
          CrashLog.recordError('street closures cache', e, st);
          closures = const [];
        }
      }
      if (!force && cachedAt != null && DateTime.now().toUtc().difference(cachedAt) < cacheTtl) return;
      closures = await openData.fetchBronxClosures(NycClock.nowWall());
      await db.setSetting(closuresKey, jsonEncode([for (final c in closures) c.toJson()]));
      await db.setSetting(closuresAtKey, DateTime.now().toUtc().toIso8601String());
    } catch (e, st) {
      // Offline or API down: keep whatever is cached. Plain connectivity errors are not logged; anything else is.
      CrashLog.recordError('street closures', e, st);
    }
  }
}
