/// Motion budget for map animation (Team M scaffold). Pure data so it can be tested and tuned in one place.
///
/// Rules: nothing pulses or flashes (standing rule, section 30); nothing animates when reduce-motion is on; looping animations run at most [maxFps]; everything stops when the
/// app is backgrounded or the map is idle for [idleStopMs]; no animation may delay showing the verdict.
class MapMotionSpec {
  const MapMotionSpec({this.maxFps = 24, this.pulsePeriodMs = 1600, this.verdictFadeMs = 220, this.idleStopMs = 6000, this.dashPeriodMs = 1200});
  final int maxFps;
  final int pulsePeriodMs; // selected spot / your car / destination ring
  final int verdictFadeMs; // colour cross-fade when a verdict changes (time scrub, rule change)
  final int idleStopMs; // stop looping animations after this long without interaction
  final int dashPeriodMs; // animated route line toward the chosen spot

  int get frameIntervalMs => (1000 / maxFps).round();

  /// Effective animation intensity 0..1 for a looping effect at [tMs]. ALWAYS 0: MASTERFILE section 30 forbids flashing
  /// and pulsing, so the parked-car ring is a static ring for everyone, not only under reduce-motion. The signature is
  /// kept so callers and tests keep compiling; do not reintroduce a wave here without changing that standing rule.
  double pulse(int tMs, {required bool reduceMotion}) => 0;
}
