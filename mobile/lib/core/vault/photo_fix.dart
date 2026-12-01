import 'package:geolocator/geolocator.dart';

import '../location/positioning_fusion_engine.dart';
import '../session/session_controller.dart';

/// A position for a photo, without ever showing a permission prompt in the middle of a capture: if location is not already
/// allowed (or is off) the photo is simply saved without a place. A last-known position is accepted only when it is under
/// 30 seconds old, so a stale fix is never recorded as "where the photo was taken".
Future<FusedFix?> photoFix(SessionController c) async {
  if (!await Geolocator.isLocationServiceEnabled()) return null;
  final perm = await Geolocator.checkPermission();
  if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) return null;
  Position? p;
  try {
    p = await Geolocator.getCurrentPosition(locationSettings: const LocationSettings(accuracy: LocationAccuracy.best, timeLimit: Duration(seconds: 3)));
  } catch (_) {
    // silent-ok: a slow GPS is routine; a very recent last-known position is the designed fallback, otherwise no tag.
    final last = await Geolocator.getLastKnownPosition();
    if (last != null && DateTime.now().toUtc().difference(last.timestamp.toUtc()).inSeconds.abs() <= 30) p = last;
  }
  if (p == null) return null;
  return c.fusion.resolve(lat: p.latitude, lng: p.longitude, accuracyM: p.accuracy);
}
