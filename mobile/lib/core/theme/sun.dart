import 'dart:math' as math;

/// Day and night from the sun's position, computed on the phone from the date alone (no location permission, no network).
///
/// The app only covers the Bronx, so one reference point is enough: the difference in sunset time across the borough is
/// well under a minute. The formula is the low-precision solar position from the Astronomical Almanac (accurate to about a
/// minute for sunrise and sunset), which is plenty for choosing a colour scheme.
class SunClock {
  const SunClock._();

  /// Reference point (Bronx, NY).
  static const double refLat = 40.8448;
  static const double refLng = -73.8648;

  /// The sun's upper edge touching the horizon, corrected for refraction: the usual definition of sunrise and sunset.
  static const double horizonDeg = -0.833;

  /// Solar elevation in degrees above the horizon at [utc] for the reference point.
  static double elevationDeg(DateTime utc, {double lat = refLat, double lng = refLng}) {
    final u = utc.toUtc();
    final n = u.millisecondsSinceEpoch / 86400000.0 + 2440587.5 - 2451545.0; // days since J2000.0
    final l = _wrap(280.460 + 0.9856474 * n); // mean longitude
    final g = _rad(_wrap(357.528 + 0.9856003 * n)); // mean anomaly
    final lambda = _rad(l + 1.915 * math.sin(g) + 0.020 * math.sin(2 * g)); // ecliptic longitude
    final eps = _rad(23.439 - 0.0000004 * n);
    final decl = math.asin(math.sin(eps) * math.sin(lambda));
    final ra = math.atan2(math.cos(eps) * math.sin(lambda), math.cos(lambda));
    final gmst = _wrap(280.46061837 + 360.98564736629 * n);
    final lha = _rad(gmst + lng) - ra;
    final latR = _rad(lat);
    final s = math.sin(latR) * math.sin(decl) + math.cos(latR) * math.cos(decl) * math.cos(lha);
    return _deg(math.asin(s.clamp(-1.0, 1.0)));
  }

  /// True from sunset to sunrise.
  static bool isNight(DateTime utc, {double thresholdDeg = horizonDeg}) => elevationDeg(utc) < thresholdDeg;

  /// The next moment day turns to night or night to day, found by stepping and bisecting to the minute. Null if nothing
  /// changes within [within] (never happens at this latitude with the default 30 hours).
  static DateTime? nextChange(DateTime utc, {Duration within = const Duration(hours: 30), double thresholdDeg = horizonDeg}) {
    final start = utc.toUtc();
    final now = isNight(start, thresholdDeg: thresholdDeg);
    var lo = start;
    const step = Duration(minutes: 10);
    for (var t = start.add(step); !t.isAfter(start.add(within)); t = t.add(step)) {
      if (isNight(t, thresholdDeg: thresholdDeg) != now) {
        var hi = t;
        while (hi.difference(lo) > const Duration(minutes: 1)) {
          final mid = lo.add(Duration(milliseconds: hi.difference(lo).inMilliseconds ~/ 2));
          if (isNight(mid, thresholdDeg: thresholdDeg) == now) {
            lo = mid;
          } else {
            hi = mid;
          }
        }
        return hi;
      }
      lo = t;
    }
    return null;
  }

  static double _wrap(double d) => d - 360.0 * (d / 360.0).floorToDouble();
  static double _rad(double d) => d * math.pi / 180.0;
  static double _deg(double r) => r * 180.0 / math.pi;
}
