import 'curb_line_geometry.dart';

/// One curb to draw as a line. Plain data so the builder is testable without the map plugin or the pack database.
class KerbInput {
  const KerbInput({required this.segmentId, required this.lat, required this.lng, required this.axisDeg, required this.lengthFt, required this.colorHex, this.ringHex});
  final String segmentId;
  final double lat;
  final double lng;
  final double? axisDeg; // street direction from the pack (axis_deg); null = unknown, so no line
  final double lengthFt;
  final String colorHex; // verdict colour
  final String? ringHex; // optional likelihood colour (null = none)
}

/// Layer and source ids for the kerb-line experience (Team M, M0 foundation).
class KerbIds {
  const KerbIds._();
  static const source = 'cw-kerb-src';
  static const casing = 'cw-kerb-casing';
  static const line = 'cw-kerb-line';
  static const carSource = 'cw-car-src';
  static const carHalo = 'cw-car-halo';
  static const all = [casing, line, carHalo];
}

/// Builds the GeoJSON the kerb layers read. Segments without a known street direction are skipped (never guessed),
/// so the result may have fewer features than inputs; the dot for every curb is still drawn by the existing path.
Map<String, dynamic> buildKerbGeoJson(Iterable<KerbInput> items) {
  final features = <Map<String, dynamic>>[];
  for (final k in items) {
    final pts = curbLine(lat: k.lat, lng: k.lng, bearingDeg: k.axisDeg, lengthFt: k.lengthFt);
    if (pts.length != 2) continue;
    features.add({
      'type': 'Feature',
      'properties': {'id': k.segmentId, 'color': k.colorHex, 'ring': k.ringHex ?? ''},
      'geometry': {
        'type': 'LineString',
        'coordinates': [for (final p in pts) [p.lng, p.lat]], // GeoJSON order is [lng, lat]
      },
    });
  }
  return {'type': 'FeatureCollection', 'features': features};
}

/// GeoJSON for the single "your car" point the halo layer pulses around. Empty collection when there is no session.
Map<String, dynamic> buildCarGeoJson(double? lat, double? lng) => {
      'type': 'FeatureCollection',
      'features': [
        if (lat != null && lng != null && lat.isFinite && lng.isFinite)
          {
            'type': 'Feature',
            'properties': const <String, dynamic>{},
            'geometry': {'type': 'Point', 'coordinates': [lng, lat]},
          },
      ],
};

/// Halo radius (px) and opacity for a pulse intensity 0..1. At 0 (reduce-motion or idle) the halo is a still ring.
({double radius, double opacity}) haloAt(double intensity) {
  final t = intensity.clamp(0.0, 1.0);
  return (radius: 18 + 12 * t, opacity: 0.55 - 0.40 * t);
}
