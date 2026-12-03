import 'dart:math' as math;

/// Decides when a driver is really off the route (audit N10). Pure: feed it every fix, it says "reroute now" or not.
///
/// Rules, in order:
///  1. Accuracy worse than [maxAccuracyM] is ignored and clears any suspicion (a bad fix proves nothing).
///  2. Not off route while within the threshold `max(baseM, 2 x accuracy, speed x 1.5 s)`.
///  3. Beyond the hard threshold `max(hardM, 3 x accuracy)`: reroute at once.
///  4. Otherwise "suspect": reroute only after [confirmFixes] consecutive suspect fixes whose distance from the route does not
///     shrink (the car is moving away, not wandering around a lane edge), or after [confirmAfter] with at least two such fixes.
///  5. A stopped car (known speed under [stoppedBelowMps]) is never "suspect": a wander at a red light is not a deviation.
///     The hard threshold still applies.
///  6. After a reroute, no suspect-based reroute for [holdAfter]; only the hard threshold can act. Three reroutes within
///     [flapWindow] mean the matching is struggling: from then on only the hard threshold can reroute until the window clears.
class RerouteGovernor {
  RerouteGovernor({
    required this.baseM,
    required this.hardM,
    this.stoppedBelowMps = 2.0,
    this.maxAccuracyM = 60,
    this.confirmFixes = 3,
    this.confirmAfter = const Duration(seconds: 6),
    this.holdAfter = const Duration(seconds: 20),
    this.flapWindow = const Duration(minutes: 2),
    this.maxPerWindow = 3,
    this.shrinkToleranceM = 3,
  });

  final double baseM, hardM, stoppedBelowMps, maxAccuracyM;
  final int confirmFixes, maxPerWindow;
  final Duration confirmAfter, holdAfter, flapWindow;
  final double shrinkToleranceM;

  final List<({DateTime at, double cross})> _suspect = [];
  final List<DateTime> _reroutes = [];

  /// True while three reroutes happened inside [flapWindow]: only a hard deviation reroutes.
  bool frozenAt(DateTime now) {
    _reroutes.removeWhere((t) => now.difference(t) > flapWindow);
    return _reroutes.length >= maxPerWindow;
  }

  void reset() => _suspect.clear();

  /// Call when a reroute was actually performed.
  void rerouted(DateTime now) {
    _suspect.clear();
    _reroutes.add(now);
  }

  /// [speedMps] null = unknown (never treated as stopped).
  bool offRoute({required DateTime now, required double crossM, required double accuracyM, double? speedMps}) {
    if (accuracyM > maxAccuracyM) {
      _suspect.clear();
      return false;
    }
    final speed = speedMps ?? 0;
    final thr = math.max(baseM, math.max(2.0 * accuracyM, speed * 1.5));
    if (crossM <= thr) {
      _suspect.clear();
      return false;
    }
    final hard = math.max(hardM, 3.0 * accuracyM);
    if (crossM > hard) {
      _suspect.clear();
      return true;
    }
    final stopped = speedMps != null && speedMps < stoppedBelowMps;
    if (stopped) {
      _suspect.clear();
      return false;
    }
    if (frozenAt(now)) return false;
    if (_reroutes.isNotEmpty && now.difference(_reroutes.last) < holdAfter) return false;
    _suspect.add((at: now, cross: crossM));
    if (_suspect.length > confirmFixes) _suspect.removeAt(0);
    if (_suspect.length < 2) return false;
    var movingAway = true;
    for (var i = 1; i < _suspect.length; i++) {
      if (_suspect[i].cross < _suspect[i - 1].cross - shrinkToleranceM) movingAway = false;
    }
    if (!movingAway) return false;
    final enough = _suspect.length >= confirmFixes || now.difference(_suspect.first.at) >= confirmAfter;
    if (enough) _suspect.clear();
    return enough;
  }
}
