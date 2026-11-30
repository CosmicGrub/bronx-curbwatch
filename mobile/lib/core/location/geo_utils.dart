import 'dart:math' as math;

const double _earthR = 6371008.8;
const double metersPerFoot = 0.3048;
const double feetPerMeter = 3.280839895;

double _rad(double d) => d * math.pi / 180.0;
double _deg(double r) => r * 180.0 / math.pi;

double haversineM(double lat1, double lng1, double lat2, double lng2) {
  final dPhi = _rad(lat2 - lat1);
  final dLmb = _rad(lng2 - lng1);
  final a = math.pow(math.sin(dPhi / 2), 2) +
      math.cos(_rad(lat1)) * math.cos(_rad(lat2)) * math.pow(math.sin(dLmb / 2), 2);
  return 2 * _earthR * math.asin(math.sqrt(a.toDouble()));
}

double bearingDeg(double lat1, double lng1, double lat2, double lng2) {
  final p1 = _rad(lat1), p2 = _rad(lat2), dl = _rad(lng2 - lng1);
  final y = math.sin(dl) * math.cos(p2);
  final x = math.cos(p1) * math.sin(p2) - math.sin(p1) * math.cos(p2) * math.cos(dl);
  return (_deg(math.atan2(y, x)) + 360) % 360;
}

/// Local east/north metres of (lat,lng) relative to (originLat, originLng) (equirectangular, fine at block scale).
({double x, double y}) toLocalM(double originLat, double originLng, double lat, double lng) {
  final x = _rad(lng - originLng) * math.cos(_rad(originLat)) * _earthR;
  final y = _rad(lat - originLat) * _earthR;
  return (x: x, y: y);
}

/// Distance in metres from a point to the finite line segment of [halfLengthM] either side of
/// (cLat, cLng), oriented along [alongBearingDeg].
double distanceToLineSegmentM({
  required double lat,
  required double lng,
  required double cLat,
  required double cLng,
  required double alongBearingDeg,
  required double halfLengthM,
}) {
  final p = toLocalM(cLat, cLng, lat, lng);
  final th = _rad(alongBearingDeg);
  final ux = math.sin(th), uy = math.cos(th); // unit vector (east, north)
  final along = p.x * ux + p.y * uy;
  final across = -p.x * uy + p.y * ux;
  final clamped = along.clamp(-halfLengthM, halfLengthM).toDouble();
  final dAlong = along - clamped;
  return math.sqrt(dAlong * dAlong + across * across);
}

/// Signed side of a point relative to a directed line through (cLat, cLng): >0 = left of travel direction.
double signedSideM(double lat, double lng, double cLat, double cLng, double alongBearingDeg) {
  final p = toLocalM(cLat, cLng, lat, lng);
  final th = _rad(alongBearingDeg);
  return -p.x * math.cos(th) + p.y * math.sin(th);
}

/// Bounding box (minLat, maxLat, minLng, maxLng) around a point.
({double minLat, double maxLat, double minLng, double maxLng}) bboxAround(double lat, double lng, double radiusM) {
  final dLat = _deg(radiusM / _earthR);
  final dLng = _deg(radiusM / (_earthR * math.cos(_rad(lat))));
  return (minLat: lat - dLat, maxLat: lat + dLat, minLng: lng - dLng, maxLng: lng + dLng);
}
