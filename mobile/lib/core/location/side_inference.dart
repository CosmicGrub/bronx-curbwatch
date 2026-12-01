import 'geo_utils.dart';

/// Picks the curb you most likely parked at when GPS cannot tell the two sides of a street apart.
///
/// In the US you normally park on the right-hand curb of the way you were driving. If the last driving heading is known and
/// is roughly along the street, the curb on the right of that heading is the likely one. This is a tie-break only: the caller
/// uses it when the fix is ambiguous, says so out loud, and the Flip chip is always one tap away. One-way streets (where
/// parking on the left is legal) and U-turns make it wrong sometimes; it is never applied when the fix was not ambiguous.
class SideInference {
  SideInference._();

  /// Heading (degrees, 0 = north) must be within this of the street axis (either direction) to count as "along the street".
  static const double maxOffAxisDeg = 30;

  /// The two curbs must be at least this far apart for the geometry to mean anything.
  static const double minCurbSeparationM = 4;

  /// Returns `true` when curb A (lat/lng a) is on the right of [headingDeg], `false` when curb B is, `null` when it cannot
  /// say (heading not along the street, curbs too close, or both on the same side).
  static bool? rightCurbIsA({
    required double headingDeg,
    required double? axisDeg,
    required double aLat,
    required double aLng,
    required double bLat,
    required double bLng,
  }) {
    if (headingDeg.isNaN || headingDeg < 0) return null;
    final sep = haversineM(aLat, aLng, bLat, bLng);
    if (sep < minCurbSeparationM) return null;
    final axis = axisDeg ?? bearingDeg(aLat, aLng, bLat, bLng) + 90; // a curb pair lies across the street, so the street runs 90 degrees from it
    if (_offAxis(headingDeg, axis) > maxOffAxisDeg) return null;
    final midLat = (aLat + bLat) / 2, midLng = (aLng + bLng) / 2;
    final right = (headingDeg + 90) % 360;
    final toA = _diff(bearingDeg(midLat, midLng, aLat, aLng), right);
    final toB = _diff(bearingDeg(midLat, midLng, bLat, bLng), right);
    if ((toA - toB).abs() < 45) return null; // not clearly different sides
    return toA < toB;
  }

  static double _diff(double a, double b) {
    final d = (a - b).abs() % 360;
    return d > 180 ? 360 - d : d;
  }

  static double _offAxis(double heading, double axis) {
    final d = _diff(heading, axis % 360);
    return d > 90 ? 180 - d : d;
  }
}
