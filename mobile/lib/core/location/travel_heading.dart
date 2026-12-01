import 'package:geolocator/geolocator.dart';

/// Where the last driving heading comes from. Kept behind an interface so tests (and any platform without a heading)
/// can supply their own.
abstract class TravelHeadingSource {
  /// Degrees clockwise from north, or null when there is no recent, trustworthy heading.
  Future<double?> recentHeading();
}

/// Uses the phone's last known position. A heading counts only if it is fresh (not stale from an earlier trip), was recorded
/// while actually moving (heading from a stationary phone is noise), and is a valid number. Never prompts for permission.
class GeolocatorTravelHeading implements TravelHeadingSource {
  const GeolocatorTravelHeading({this.maxAge = const Duration(seconds: 90), this.minSpeedMps = 2.0});
  final Duration maxAge;
  final double minSpeedMps;

  @override
  Future<double?> recentHeading() async {
    try {
      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) return null;
      final p = await Geolocator.getLastKnownPosition();
      if (p == null) return null;
      return acceptHeading(heading: p.heading, speedMps: p.speed, at: p.timestamp, now: DateTime.now().toUtc(), maxAge: maxAge, minSpeedMps: minSpeedMps);
    } catch (_) {
      // silent-ok: no heading is a normal outcome; the caller falls back to the existing "flip if wrong" prompt.
      return null;
    }
  }

  /// Pure rule, unit-tested.
  static double? acceptHeading({required double heading, required double speedMps, required DateTime at, required DateTime now, required Duration maxAge, required double minSpeedMps}) {
    if (heading.isNaN || heading < 0 || heading >= 360) return null;
    if (speedMps.isNaN || speedMps < minSpeedMps) return null;
    if (now.difference(at.toUtc()).abs() > maxAge) return null;
    return heading;
  }
}
