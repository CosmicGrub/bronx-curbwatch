import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:geolocator/geolocator.dart';
import 'package:url_launcher/url_launcher.dart';

import 'geo_utils.dart';

/// "Where is my car from here": distance, compass direction and a walking-time estimate. Pure maths plus two small
/// platform calls (a quiet position read and a hand-off to the maps app). Nothing is stored or sent by this class.
class WalkBack {
  const WalkBack({required this.distanceM, required this.bearing});
  final double distanceM;
  final double bearing;

  /// Below this the person is effectively at the car and the guidance is hidden.
  static const double hideBelowM = 40;

  bool get atCar => distanceM < hideBelowM;

  static WalkBack from({required double lat, required double lng, required double carLat, required double carLng}) =>
      WalkBack(distanceM: haversineM(lat, lng, carLat, carLng), bearing: bearingDeg(lat, lng, carLat, carLng));

  static const _names = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
  String get compass => _names[((bearing + 22.5) % 360 / 45).floor() % 8];

  /// "320 m" under a kilometre (rounded to 10), otherwise "1.4 km".
  String get distanceText => distanceM < 1000 ? '${(distanceM / 10).round() * 10} m' : '${(distanceM / 1000).toStringAsFixed(1)} km';

  int minutes(double metersPerMinute) => (distanceM / metersPerMinute).ceil().clamp(1, 999);

  /// A fresh, low-power position, only if location is already allowed (never prompts). Null when unavailable.
  static Future<({double lat, double lng})?> quickPosition() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return null;
      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) return null;
      final p = await Geolocator.getCurrentPosition(locationSettings: const LocationSettings(accuracy: LocationAccuracy.medium, timeLimit: Duration(seconds: 4)));
      return (lat: p.latitude, lng: p.longitude);
    } catch (_) {
      // silent-ok: no position right now is normal (indoors, slow GPS); the guidance simply stays hidden until the next try.
      return null;
    }
  }

  /// The maps-app link for directions to the car. iPhone: Apple Maps. Everything else: the Google Maps link, which opens the
  /// Google Maps app when installed. Pure, so it is unit-tested. Turn-by-turn is done by that app, not by CurbWatch.
  static Uri directionsUri(double carLat, double carLng, TravelMode mode, {required bool ios}) {
    final dest = '${carLat.toStringAsFixed(6)},${carLng.toStringAsFixed(6)}';
    if (ios) {
      return Uri.parse('https://maps.apple.com/?daddr=$dest&dirflg=${mode.appleFlag}');
    }
    return Uri.parse('https://www.google.com/maps/dir/?api=1&destination=$dest&travelmode=${mode.googleName}');
  }

  /// Opens directions to the car in the maps app. The car's position goes to that app only because the person tapped.
  static Future<bool> openDirections(double carLat, double carLng, {TravelMode mode = TravelMode.walk}) =>
      launchUrl(directionsUri(carLat, carLng, mode, ios: defaultTargetPlatform == TargetPlatform.iOS), mode: LaunchMode.externalApplication);
}

/// Ways to get back to the car. Walking is the default and the one the app is built around.
enum TravelMode {
  walk('Walk', 'walking', 'w'),
  transit('Transit', 'transit', 'r'),
  bike('Bike', 'bicycling', 'w'), // Apple Maps has no bike flag in its link format: it opens walking there
  drive('Drive', 'driving', 'd');

  const TravelMode(this.label, this.googleName, this.appleFlag);
  final String label;
  final String googleName;
  final String appleFlag;
}
