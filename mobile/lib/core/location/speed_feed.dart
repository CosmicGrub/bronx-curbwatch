import 'dart:async';

import 'package:geolocator/geolocator.dart';

import '../diagnostics/crash_log.dart';

/// Stream of ground speed in m/s. Injectable so tests use a fake.
typedef SpeedStreamFactory = Stream<double> Function();

/// Production speed source: a medium-accuracy position stream at one fix every 10 s, mapped to m/s.
///
/// Battery and privacy: it never asks for a permission (it just ends if location is not already allowed), keeps no
/// positions, and is only ever started by [SpeedFeed] while a parking decision is pending.
Stream<double> geolocatorSpeedStream() async* {
  if (!await Geolocator.isLocationServiceEnabled()) return;
  final perm = await Geolocator.checkPermission();
  if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) return;
  yield* Geolocator.getPositionStream(
    locationSettings: AndroidSettings(accuracy: LocationAccuracy.medium, distanceFilter: 0, intervalDuration: const Duration(seconds: 10)),
  ).where((p) => p.speed >= 0 && (p.speedAccuracy <= 0 || p.speedAccuracy <= 5)).map((p) => p.speed);
}

/// Short-lived speed subscription feeding `ParkingDetector.onSpeed`.
///
/// Started by the automation service only while an automation prompt candidate (or an end-of-session offer) is
/// pending, stopped as soon as the decision is made, and hard-capped at [maxRun] per start as a safety net so a
/// stuck candidate can never keep GPS on.
class SpeedFeed {
  SpeedFeed({SpeedStreamFactory? streamFactory, this.maxRun = const Duration(minutes: 10), void Function(double mps)? onSpeed})
      : _factory = streamFactory ?? geolocatorSpeedStream,
        onSpeed = onSpeed ?? _noop;

  static void _noop(double _) {}

  final SpeedStreamFactory _factory;
  final Duration maxRun;

  /// Receives each speed sample (m/s).
  void Function(double mps) onSpeed;

  StreamSubscription<double>? _sub;
  Timer? _cap;
  bool _disposed = false;

  bool get running => _sub != null;

  /// Idempotent. A second call while running keeps the existing subscription (and its cap timer).
  void start() {
    if (_disposed || _sub != null) return;
    try {
      _sub = _factory().listen(
        (v) {
          if (!_disposed && v.isFinite && v >= 0) onSpeed(v);
        },
        onError: (Object e, StackTrace st) {
          unawaited(CrashLog.record('speed feed', '$e', st));
          unawaited(stop());
        },
        onDone: () {
          _sub = null;
          _cap?.cancel();
          _cap = null;
        },
        cancelOnError: false,
      );
      _cap = Timer(maxRun, () => unawaited(stop()));
    } catch (e, st) {
      _sub = null;
      unawaited(CrashLog.record('speed feed', 'start failed: $e', st));
    }
  }

  Future<void> stop() async {
    _cap?.cancel();
    _cap = null;
    final s = _sub;
    _sub = null;
    await s?.cancel();
  }

  Future<void> dispose() async {
    _disposed = true;
    await stop();
  }
}
