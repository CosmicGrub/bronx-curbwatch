import 'package:uuid/uuid.dart';

import '../diagnostics/crash_log.dart';
import '../models/curb_models.dart';
import '../privacy/photo_vault.dart';
import '../session/session_controller.dart';
import 'photo_fix.dart';
import 'photo_geotag.dart';

/// "Photo of my spot": a picture of where the car is, kept with the parking session so it can be shown when you come back.
/// There is nothing to read, so it skips OCR entirely. It lives in the vault (same encrypted photo store, same export and
/// delete behaviour) as [VaultKind.spotPhoto]. The place is recorded only when "Remember where photos were taken" is on.
class SpotPhotos {
  SpotPhotos._();

  /// The fields stored with a spot photo. [tag] may be null (no fix, or geotagging off).
  static Map<String, Object?> dataFor(String sessionId, PhotoGeotag? tag, {String? garage}) => {
        'sessionId': sessionId,
        if (garage != null && garage.isNotEmpty) 'garage': garage,
        if (tag != null) 'geo': tag.toJson(),
      };

  /// Newest spot photo for a session, or null. [entries] may be in any order.
  static VaultEntry? latestFor(Iterable<VaultEntry> entries, String? sessionId) {
    if (sessionId == null) return null;
    VaultEntry? best;
    for (final e in entries) {
      if (e.kind != VaultKind.spotPhoto || e.data['sessionId'] != sessionId) continue;
      if (best == null || e.capturedAt.isAfter(best.capturedAt)) best = e;
    }
    return best;
  }

  /// Keeps the picture at [srcPath] as the spot photo for the current session. Returns null if there is no session.
  /// The picker's temporary copy is always removed. A retake replaces the earlier photo for the same session.
  static Future<VaultEntry?> save(SessionController c, String srcPath, {String? garage}) async {
    final s = c.session;
    if (s == null) {
      await PhotoVault.instance.delete(srcPath);
      return null;
    }
    PhotoGeotag? tag;
    if (c.settings.value.geotagPhotos) tag = await const PhotoGeotagger().capture(() => photoFix(c));
    final id = const Uuid().v4();
    String? kept;
    var written = false;
    try {
      kept = await PhotoVault.instance.store(srcPath, id, deleteSource: true);
      final old = latestFor(await c.db.listVault(kinds: {VaultKind.spotPhoto}), s.id);
      final entry = VaultEntry(id: id, kind: VaultKind.spotPhoto, capturedAt: DateTime.now().toUtc(), rawText: '', data: dataFor(s.id, tag, garage: garage), imagePath: kept);
      await c.db.putVault(entry);
      written = true;
      if (old != null) {
        try {
          await c.db.deleteVault(old.id);
          if (old.imagePath != null) await PhotoVault.instance.delete(old.imagePath!);
        } catch (e, st) {
          CrashLog.recordError('spot photo: remove replaced photo', e, st); // the new photo IS saved; do not report failure
        }
      }
      return entry;
    } finally {
      if (!written && kept != null && kept != srcPath) await PhotoVault.instance.delete(kept); // no orphaned photo
      if (kept != srcPath) await PhotoVault.instance.delete(srcPath); // the picker's cache copy
    }
  }
}
