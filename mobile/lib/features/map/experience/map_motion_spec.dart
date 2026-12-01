/// Motion budget for map animation (Team M scaffold). Pure data so it can be tested and tuned in one place.
///
/// Rules: nothing animates when reduce-motion is on; looping animations run at most [maxFps]; everything stops when the
/// app is backgrounded or the map is idle for [idleStopMs]; no animation may delay showing the verdict.
class MapMotionSpec {
  const MapMotionSpec({this.maxFps = 24, this.pulsePeriodMs = 1600, this.verdictFadeMs = 220, this.idleStopMs = 6000, this.dashPeriodMs = 1200});
  final int maxFps;
  final int pulsePeriodMs; // selected spot / your car / destination ring
  final int verdictFadeMs; // colour cross-fade when a verdict changes (time scrub, rule change)
  final int idleStopMs; // stop looping animations after this long without interaction
  final int dashPeriodMs; // animated route line toward the chosen spot

  int get frameIntervalMs => (1000 / maxFps).round();

  /// Effective animation intensity 0..1 for a looping effect at [tMs]; always 0 when motion is reduced.
  double pulse(int tMs, {required bool reduceMotion}) {
    if (reduceMotion) return 0;
    final phase = (tMs % pulsePeriodMs) / pulsePeriodMs;
    return phase < 0.5 ? phase * 2 : (1 - phase) * 2; // triangle wave: cheap, no trig per frame
  }
}
