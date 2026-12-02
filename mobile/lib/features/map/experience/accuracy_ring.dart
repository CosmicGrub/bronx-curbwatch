import 'dart:math' as math;

/// The soft accuracy circle drawn around a "Pinpoint me" fix (radius = the fix's accuracy in metres).
///
/// It is drawn as a map polygon in real ground metres, not as a screen-pixel circle, so it is the right size at every zoom
/// and latitude with no per-zoom bookkeeping and no listener on camera moves. Pure maths (no map plugin), so it is unit-tested.
/// Style follows docs/MASTERFILE.md section 30: calm colours, no pure white or black, never animated or pulsing.
class AccuracyRing {
  const AccuracyRing._();

  /// Mean Earth radius (metres), the same value the repo's haversine uses.
  static const double earthRadiusM = 6371008.8;

  /// Vertices around the circle. 64 keeps the chord error under 0.13% of the radius.
  static const int steps = 64;

  /// Accuracy readings are capped so one wild value cannot paint half the borough. Anything this loose is "poor" anyway.
  static const double maxRadiusM = 500;

  /// Radius to draw for [accuracyM], or null when there is nothing honest to draw (not finite, zero or negative).
  static double? radiusFor(double accuracyM) {
    if (!accuracyM.isFinite || accuracyM <= 0) return null;
    return math.min(accuracyM, maxRadiusM);
  }

  /// One closed ring of `[lat, lng]` pairs (first point repeated at the end) lying [radiusM] metres from the centre on the
  /// sphere. Returns an empty list for a centre or radius that cannot be drawn. The east-west spread widens by 1/cos(latitude),
  /// which is the latitude correction: at the Bronx a degree of longitude is about 76% of a degree of latitude.
  static List<List<double>> polygon(double lat, double lng, double radiusM, {int vertices = steps}) {
    if (!lat.isFinite || !lng.isFinite || lat.abs() > 85 || lng.abs() > 180) return const [];
    if (!radiusM.isFinite || radiusM <= 0 || vertices < 8) return const [];
    final d = radiusM / earthRadiusM; // angular distance
    final phi1 = lat * math.pi / 180, lam1 = lng * math.pi / 180;
    final out = <List<double>>[];
    for (var i = 0; i < vertices; i++) {
      final brg = 2 * math.pi * i / vertices;
      final phi2 = math.asin(math.sin(phi1) * math.cos(d) + math.cos(phi1) * math.sin(d) * math.cos(brg));
      final lam2 = lam1 +
          math.atan2(math.sin(brg) * math.sin(d) * math.cos(phi1), math.cos(d) - math.sin(phi1) * math.sin(phi2));
      out.add([phi2 * 180 / math.pi, ((lam2 * 180 / math.pi + 540) % 360) - 180]);
    }
    out.add(List<double>.of(out.first));
    return out;
  }

  /// How many screen pixels [radiusM] spans at [zoom] and [lat] (MapLibre 512 px tiles). The polygon does not need this, it is
  /// here so the on-screen size can be reasoned about and tested: a fix of 8 m at zoom 18.5 in the Bronx is about 50 px in radius.
  static double pixelRadius(double radiusM, double lat, double zoom) {
    final mPerPx = 78271.51696402048 * math.cos(lat * math.pi / 180) / math.pow(2, zoom);
    return radiusM / mPerPx;
  }

  /// Fill colour, opacity and outline for the ring. Soft blue, lighter on the night basemap so it never glares.
  static AccuracyRingStyle style({required bool dark}) => dark
      ? const AccuracyRingStyle(fillHex: '#8DB1DE', fillOpacity: 0.14, outlineHex: '#A9C4E6')
      : const AccuracyRingStyle(fillHex: '#5B86BC', fillOpacity: 0.16, outlineHex: '#7396C6');
}

class AccuracyRingStyle {
  const AccuracyRingStyle({required this.fillHex, required this.fillOpacity, required this.outlineHex});
  final String fillHex;
  final double fillOpacity;
  final String outlineHex;
}
