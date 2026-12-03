import 'dart:async';

import 'package:geolocator/geolocator.dart';

import '../diagnostics/crash_log.dart';
import '../engine/rule_evaluator.dart';
import '../notifications/alarm_scheduler.dart';
import 'geo_utils.dart';

/// Geo-fenced meter drift guard (`34 RCNY § 4-08(h)(4)`): a meter/ParkNYC receipt covers only the zone where it
/// was paid. If the phone (and so the driver, or the car if it is moved) leaves that zone while the receipt is
/// armed, warn once so a re-park on another block does not end in a ticket.
class GeoFencedMeterDriftGuard {
  GeoFencedMeterDriftGuard({required this.notifier, this.radiusM = 70});

  final Notifier notifier;
  final double radiusM;

  StreamSubscription<Position>? _sub;
  bool _fired = false;

  bool get isArmed => _sub != null;

  static bool outsideZone({required double zoneLat, required double zoneLng, required double lat, required double lng, double radiusM = 70}) =>
      haversineM(zoneLat, zoneLng, lat, lng) > radiusM;

  Future<void> arm({required double zoneLat, required double zoneLng}) async {
    await disarm();
    _fired = false;
    _sub = Geolocator.getPositionStream(
      locationSettings: const LocationSettings(accuracy: LocationAccuracy.medium, distanceFilter: 15),
    ).listen((p) async {
      if (_fired) return;
      if (outsideZone(zoneLat: zoneLat, zoneLng: zoneLng, lat: p.latitude, lng: p.longitude, radiusM: radiusM)) {
        _fired = true;
        await notifier.showNow(
          'You left your paid meter zone',
          'A meter receipt is valid only where it was bought. Re-pay at your new block. ${Citations.meterDrift}',
        );
      }
    }, onError: (Object e, StackTrace st) => CrashLog.recordError('meter drift guard', e, st));
  }

  Future<void> disarm() async {
    await _sub?.cancel();
    _sub = null;
  }
}
