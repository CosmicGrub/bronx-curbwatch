import '../engine/rule_evaluator.dart';
import '../models/curb_models.dart';

/// The "parking record": what the app knew at the moment you parked, saved to the vault so it can be shown later (for
/// example when disputing a ticket). It is a snapshot of the app's own reading, not a promise that the reading was right, and
/// it says which data version produced it. Nothing here is sent anywhere.
/// Extra facts about how a spot was found, carried from the fix to the record.
class ParkMeta {
  const ParkMeta({this.accuracyM, this.method, this.ambiguous = false, this.sideNote});
  final double? accuracyM;
  final String? method;
  final bool ambiguous;
  final String? sideNote;
}

class ParkRecord {
  ParkRecord._();

  static Map<String, Object?> dataFor({
    required ParkingSession session,
    required CurbSegment? segment,
    required CurbVerdict? verdict,
    required double? accuracyM,
    required String? method,
    required bool ambiguous,
    required String dataRevision,
    String? sideNote,
    DateTime? flippedAt,
  }) =>
      {
        'sessionId': session.id,
        'source': session.source.name,
        'lat': session.lat,
        'lng': session.lng,
        if (accuracyM != null) 'accuracyM': accuracyM,
        if (method != null) 'method': method,
        'ambiguous': ambiguous,
        if (sideNote != null) 'sideNote': sideNote,
        if (flippedAt != null) 'flippedAt': flippedAt.toUtc().toIso8601String(),
        'segmentId': session.segmentId,
        if (segment != null) 'street': segment.displayName,
        if (segment != null) 'side': segment.sideName,
        if (verdict != null) ...{
          'verdict': verdict.verdict.name,
          // An 'allowed' reading on thin or old data is saved as such, so a later reader sees how sure the app was.
          if (verdict.uncertainty != null) 'uncertainty': verdict.uncertainty!.name,
          if (verdict.packAgeDays != null) 'packAgeDays': verdict.packAgeDays,
          'headline': verdict.headline,
          if (verdict.governing != null) 'governing': verdict.governing!.title,
          if (verdict.moveBy != null) 'moveBy': verdict.moveBy!.toIso8601String(),
          'findings': [
            for (final f in verdict.findings.take(6)) {'severity': f.severity.name, 'title': f.title, 'detail': f.detail},
          ],
        },
        'dataRevision': dataRevision,
      };

  /// The record for [sessionId], newest first, or null.
  static VaultEntry? latestFor(Iterable<VaultEntry> entries, String? sessionId) {
    if (sessionId == null) return null;
    VaultEntry? best;
    for (final e in entries) {
      if (e.kind != VaultKind.parkRecord || e.data['sessionId'] != sessionId) continue;
      if (best == null || e.capturedAt.isAfter(best.capturedAt)) best = e;
    }
    return best;
  }

  /// One-line summary for lists.
  static String summary(VaultEntry e) {
    final d = e.data;
    final where = [d['street'], d['side']].whereType<String>().join(' · ');
    final v = d['verdict'] is String ? d['verdict'] as String : null;
    return [if (where.isNotEmpty) where, if (v != null) v, if (d['headline'] is String) d['headline'] as String].join(' · ');
  }
}
