import 'dart:math' as math;

/// Small flat-earth helpers for routing inside one borough (errors well under 0.1% at Bronx scale).
const double _kLat = 111320.0;

double _kLng(double lat) => _kLat * math.cos(lat * math.pi / 180);

/// Metres between two points.
double metersBetween(double lat1, double lng1, double lat2, double lng2) {
  final dy = (lat2 - lat1) * _kLat;
  final dx = (lng2 - lng1) * _kLng((lat1 + lat2) / 2);
  return math.sqrt(dx * dx + dy * dy);
}

/// Initial compass bearing 0..360 from point 1 to point 2.
double bearingBetween(double lat1, double lng1, double lat2, double lng2) {
  final dy = (lat2 - lat1) * _kLat;
  final dx = (lng2 - lng1) * _kLng((lat1 + lat2) / 2);
  final b = math.atan2(dx, dy) * 180 / math.pi;
  return (b + 360) % 360;
}

/// Signed smallest turn from bearing [from] to bearing [to]: positive = right, negative = left, range -180..180.
double turnAngle(double from, double to) {
  var d = (to - from) % 360;
  if (d > 180) d -= 360;
  if (d <= -180) d += 360;
  return d;
}

/// Where a point projects onto a segment a->b: fraction 0..1 along it and the distance to it in metres.
({double t, double distM}) projectOnSegment(double lat, double lng, double aLat, double aLng, double bLat, double bLng) {
  final kx = _kLng(lat);
  final ax = (aLng - lng) * kx, ay = (aLat - lat) * _kLat;
  final bx = (bLng - lng) * kx, by = (bLat - lat) * _kLat;
  final dx = bx - ax, dy = by - ay;
  final len2 = dx * dx + dy * dy;
  var t = len2 == 0 ? 0.0 : (-(ax * dx + ay * dy)) / len2;
  t = t.clamp(0.0, 1.0);
  final px = ax + t * dx, py = ay + t * dy;
  return (t: t, distM: math.sqrt(px * px + py * py));
}

class LatLngPoint {
  const LatLngPoint(this.lat, this.lng);
  final double lat;
  final double lng;
  @override
  bool operator ==(Object other) => other is LatLngPoint && other.lat == lat && other.lng == lng;
  @override
  int get hashCode => Object.hash(lat, lng);
  @override
  String toString() => '($lat, $lng)';
}

/// Which side of the final street the destination point is on, travelling along the route's last stretch:
/// -1 left, +1 right, 0 when it cannot be told (point within [minOffsetM] of the street line, or the route has no usable end).
/// [pts] is the route geometry as (lat, lng) pairs; the last stretch is the last 10 m or more of distinct points.
int arrivalSideOf(List<LatLngPoint> pts, double destLat, double destLng, {double minOffsetM = 6}) {
  if (pts.length < 2) return 0;
  final end = pts.last;
  var i = pts.length - 2;
  while (i > 0 && metersBetween(pts[i].lat, pts[i].lng, end.lat, end.lng) < 10) {
    i--;
  }
  final a = pts[i];
  if (metersBetween(a.lat, a.lng, end.lat, end.lng) < 3) return 0;
  final k = _kLng((a.lat + end.lat) / 2);
  final abx = (end.lng - a.lng) * k, aby = (end.lat - a.lat) * _kLat;
  final apx = (destLng - end.lng) * k, apy = (destLat - end.lat) * _kLat;
  final len = math.sqrt(abx * abx + aby * aby);
  final cross = abx * apy - aby * apx; // > 0: point is to the left of the direction of travel
  if (cross.abs() / len < minOffsetM) return 0;
  return cross > 0 ? -1 : 1;
}
