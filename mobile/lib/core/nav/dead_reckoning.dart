import 'dart:math' as math;

/// A position worked out from the last good fix when GPS drops (tunnels, garages). Always marked as an estimate and dropped after [maxGap].
class DeadReckoning {
  DeadReckoning({this.maxGap = const Duration(seconds: 60), this.minSpeedMps = 1.0, this.maxSpeedMps = 45.0});
  final Duration maxGap;
  final double minSpeedMps;
  final double maxSpeedMps;

  double? _lat, _lng, _speed, _heading;
  DateTime? _at;

  /// Remember a real fix. Fixes with no heading or too little speed cannot be projected.
  void fix({required double lat, required double lng, required double speedMps, required double? headingDeg, required DateTime at}) {
    _lat = lat;
    _lng = lng;
    _speed = speedMps;
    _heading = headingDeg;
    _at = at;
  }

  void reset() => _at = null;

  /// Estimated position at [now], or null when there is nothing safe to say.
  ({double lat, double lng, bool estimated})? at(DateTime now) {
    final t = _at;
    if (t == null || _heading == null || _speed == null) return null;
    final dt = now.difference(t);
    if (dt <= Duration.zero || dt > maxGap) return null;
    if (_speed! < minSpeedMps) return null;
    final v = _speed!.clamp(minSpeedMps, maxSpeedMps);
    final d = v * dt.inMilliseconds / 1000.0;
    const r = 6371000.0;
    final br = _heading! * math.pi / 180, la = _lat! * math.pi / 180, lo = _lng! * math.pi / 180;
    final la2 = math.asin(math.sin(la) * math.cos(d / r) + math.cos(la) * math.sin(d / r) * math.cos(br));
    final lo2 = lo + math.atan2(math.sin(br) * math.sin(d / r) * math.cos(la), math.cos(d / r) - math.sin(la) * math.sin(la2));
    return (lat: la2 * 180 / math.pi, lng: lo2 * 180 / math.pi, estimated: true);
  }
}
