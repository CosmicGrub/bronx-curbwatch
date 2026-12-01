import 'dart:math' as math;

/// Pure geometry for the map experience (Team M). No Flutter, no plugin: unit-testable on the host.
///
/// The pack stores one centre point, a bearing and a length per curb segment. [curbLine] turns that into a short line
/// along the street, shifted to the curb side, so the map can colour the kerb itself instead of drawing only a dot.
/// It is an approximation (straight segment, fixed offset); it does not follow curved streets.
class LatLngPoint {
  const LatLngPoint(this.lat, this.lng);
  final double lat;
  final double lng;
  @override
  bool operator ==(Object other) => other is LatLngPoint && other.lat == lat && other.lng == lng;
  @override
  int get hashCode => Object.hash(lat, lng);
  @override
  String toString() => 'LatLngPoint($lat, $lng)';
}

const double _mPerDegLat = 111320.0;
const double _feetToM = 0.3048;

/// Which side of the street the curb is on, looking along the bearing.
enum CurbSide { left, right }

/// Returns the two end points of the curb line. [bearingDeg] is the street direction (0 = north, clockwise).
/// [lengthFt] is clamped to 20..400 ft so a bad row cannot draw a street-long line; [offsetM] shifts toward the curb side.
/// Returns an empty list for non-finite input so callers can skip the segment instead of crashing a redraw.
List<LatLngPoint> curbLine({
  required double lat,
  required double lng,
  required double? bearingDeg,
  required double lengthFt,
  CurbSide side = CurbSide.right,
  double offsetM = 4.0,
}) {
  if (!lat.isFinite || !lng.isFinite || !lengthFt.isFinite || lat.abs() > 90 || lng.abs() > 180) return const [];
  final b = bearingDeg;
  if (b == null || !b.isFinite) return const []; // no direction known: a dot is honest, a guessed line is not
  final half = (lengthFt.clamp(20.0, 400.0)) * _feetToM / 2;
  final rad = b * math.pi / 180;
  final mPerDegLng = _mPerDegLat * math.cos(lat * math.pi / 180);
  if (mPerDegLng.abs() < 1) return const [];
  // Unit vector along the street (east, north) and perpendicular toward the chosen side.
  final ue = math.sin(rad), un = math.cos(rad);
  final pe = side == CurbSide.right ? un : -un, pn = side == CurbSide.right ? -ue : ue;
  LatLngPoint at(double along) => LatLngPoint(
        lat + (un * along + pn * offsetM) / _mPerDegLat,
        lng + (ue * along + pe * offsetM) / mPerDegLng,
      );
  return [at(-half), at(half)];
}
