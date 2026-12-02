import 'dart:async';

import 'package:flutter/foundation.dart';

import '../settings/display_format.dart';
import '../settings/app_settings.dart';

/// How the app presents itself, decided only by how it is being used.
///
/// [onFoot]: the phone on its own. Finding parking, tracking the parked car and getting back to it on foot.
/// [onWheels]: Android Auto / CarPlay is connected (or was a moment ago). Driving words only: distances in feet and miles,
/// "Route to curb", no walking times and no walking directions anywhere.
enum ExperienceMode { onFoot, onWheels }

/// Creates the grace timer. The default is [Timer.new]; tests pass a fake or run under `fakeAsync`.
typedef GraceTimerFactory = Timer Function(Duration after, void Function() onFire);

/// Turns the car-connection signal into an [ExperienceMode].
///
/// * Connect: [ExperienceMode.onWheels] immediately, and any pending switch back is cancelled.
/// * Disconnect: stays [ExperienceMode.onWheels] for [disconnectGrace] (a brief drop in the cable or Bluetooth must not flash
///   walking text at someone still in the car), then switches to [ExperienceMode.onFoot].
/// * A reconnect inside the grace cancels the switch. A second disconnect does not restart the countdown.
///
/// There is deliberately no manual override: the mode follows the car and nothing else.
class ExperienceModeController extends ChangeNotifier {
  ExperienceModeController({
    this.disconnectGrace = defaultGrace,
    GraceTimerFactory? timerFactory,
  }) : _timerFactory = timerFactory ?? Timer.new;

  static const Duration defaultGrace = Duration(seconds: 10);

  final Duration disconnectGrace;
  final GraceTimerFactory _timerFactory;

  ExperienceMode _mode = ExperienceMode.onFoot;
  Timer? _graceTimer;
  bool _carConnected = false;
  bool _disposed = false;

  ExperienceMode get mode => _mode;

  /// True only while the phone is on its own. Every walking word, icon and button is guarded by this.
  bool get walkingAllowed => _mode == ExperienceMode.onFoot;

  /// What the car last reported (false during the grace period after a disconnect, even though [mode] is still onWheels).
  bool get carIsConnected => _carConnected;

  /// True between a disconnect and the switch to [ExperienceMode.onFoot].
  bool get inGrace => _graceTimer != null;

  /// Feed the car-connection state here (Android Auto / CarPlay connect and disconnect).
  void carConnected(bool connected) {
    if (_disposed) return;
    _carConnected = connected;
    if (connected) {
      _cancelGrace();
      _setMode(ExperienceMode.onWheels);
      return;
    }
    // Disconnect: nothing to do when we never left foot mode, or when the countdown is already running.
    if (_mode == ExperienceMode.onFoot || _graceTimer != null) return;
    _graceTimer = _timerFactory(disconnectGrace, _graceElapsed);
  }

  void _graceElapsed() {
    _graceTimer = null;
    if (_disposed || _carConnected) return;
    _setMode(ExperienceMode.onFoot);
  }

  void _cancelGrace() {
    _graceTimer?.cancel();
    _graceTimer = null;
  }

  void _setMode(ExperienceMode m) {
    if (m == _mode) return;
    _mode = m;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelGrace();
    super.dispose();
  }
}

/// Driving-oriented text, used where the on-foot UI would say minutes of walking.
class DriveText {
  DriveText._();

  static const double _ftPerM = 3.28084;

  /// "450 ft" under a quarter mile, "0.4 mi" above it. Metric users (Settings: Metres everywhere) get "450 m" / "1.2 km".
  /// Feet and miles are the default for driving; the walking display's metres are not used on wheels.
  static String distance(double meters) {
    final m = meters.isFinite && meters > 0 ? meters : 0.0;
    if (DisplayFormat.units == UnitSystem.metric) {
      return m < 1000 ? '${(m / 10).round() * 10} m' : '${(m / 1000).toStringAsFixed(1)} km';
    }
    final ft = m * _ftPerM;
    if (ft >= 1320) return '${(ft / 5280).toStringAsFixed(1)} mi';
    return '${(ft / 10).round() * 10} ft';
  }
}
