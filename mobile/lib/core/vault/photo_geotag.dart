import '../location/positioning_fusion_engine.dart';
import '../models/curb_models.dart';

/// Where a vault photo was taken. Stored inside the photo's own vault entry (`data['geo']`), so it lives, is exported and is
/// deleted exactly like the photo: on the phone only. The photo file is encrypted when secure storage is available, but the
/// vault's database row (which holds this place) is NOT encrypted. Nothing here is ever sent anywhere.
class PhotoGeotag {
  const PhotoGeotag({required this.lat, required this.lng, required this.accuracyM, required this.at, this.segmentId, this.street});

  final double lat;
  final double lng;
  final double accuracyM;
  final DateTime at; // real instant the fix was taken
  /// The curb block (one side of a street) the photo was taken on. Only set when the fix was accurate (see
  /// [PhotoGeotagger.maxSegmentAccuracyM]) and unambiguous; the street name needs only [PhotoGeotagger.maxStreetAccuracyM].
  final String? segmentId;
  final String? street;

  Map<String, Object?> toJson() => {
        'lat': lat,
        'lng': lng,
        'acc_m': accuracyM,
        'at': at.toUtc().toIso8601String(),
        if (segmentId != null) 'segment_id': segmentId,
        if (street != null) 'street': street,
      };

  /// Lenient: anything malformed is "no geotag", never an error (old entries and hand-edited data stay readable).
  static PhotoGeotag? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final lat = raw['lat'], lng = raw['lng'], acc = raw['acc_m'];
    final at = DateTime.tryParse('${raw['at']}');
    if (lat is! num || lng is! num || acc is! num || at == null) return null;
    if (!lat.isFinite || !lng.isFinite || lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;
    final seg = raw['segment_id'], st = raw['street'];
    return PhotoGeotag(
      lat: lat.toDouble(),
      lng: lng.toDouble(),
      accuracyM: acc.toDouble(),
      at: at.toUtc(),
      segmentId: seg is String && seg.isNotEmpty ? seg : null,
      street: st is String && st.isNotEmpty ? st : null,
    );
  }

  /// The geotag of a vault entry, or null.
  static PhotoGeotag? of(VaultEntry e) => tryParse(e.data['geo']);

  /// Short text for a card: "Taken near Webster Ave" or "Taken at 40.8448, -73.8648 (about 20 m)".
  String get label {
    final where = street ?? '${lat.toStringAsFixed(4)}, ${lng.toStringAsFixed(4)}';
    final rough = accuracyM > 60 ? ' (rough: about ${accuracyM.round()} m)' : '';
    return street != null ? 'Taken near $where$rough' : 'Taken at $where$rough';
  }
}

/// Takes a one-shot fix at the moment a photo is taken. Pure of platform code: the position comes in as a function, so it
/// is unit-testable and the screen only has to pass `fusion.resolve`.
class PhotoGeotagger {
  const PhotoGeotagger({this.timeout = const Duration(seconds: 6), this.maxAccuracyM = 150, this.maxStreetAccuracyM = 50, this.maxSegmentAccuracyM = 25});

  /// A fix slower than this (6 s: 3 s GPS wait plus the block lookup) is abandoned: saving the photo never waits long for GPS.
  final Duration timeout;

  /// A fix worse than this is not stored at all (a wrong pin is worse than none).
  final double maxAccuracyM;

  /// The street name is only recorded when the fix is at least this accurate.
  final double maxStreetAccuracyM;

  /// The block (one side of a street, which can override where a temporary sign is filed) is only recorded when the fix is at
  /// least this accurate: dense Bronx streets have opposite curbs closer than 50 m.
  final double maxSegmentAccuracyM;

  Future<PhotoGeotag?> capture(Future<FusedFix?> Function() fix, {DateTime Function()? now}) async {
    FusedFix? f;
    try {
      f = await fix().timeout(timeout);
    } catch (_) {
      // silent-ok: no location permission, GPS off or too slow: the photo is simply saved without a place.
      return null;
    }
    if (f == null || !f.lat.isFinite || !f.lng.isFinite || !f.accuracyM.isFinite || f.accuracyM > maxAccuracyM) return null;
    final seg = f.segment;
    final sure = seg != null && f.accuracyM <= maxSegmentAccuracyM && !f.ambiguous;
    return PhotoGeotag(
      lat: f.lat,
      lng: f.lng,
      accuracyM: f.accuracyM,
      at: (now ?? DateTime.now)().toUtc(),
      segmentId: sure ? seg.segmentId : null,
      street: seg != null && f.accuracyM <= maxStreetAccuracyM ? seg.street : null,
    );
  }
}
