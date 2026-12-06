import 'rule_evaluator.dart';

/// "Legal in N minutes": a curb that is blocked right now only because of a time window that ends soon.
///
/// The claim is made only when it can be checked: the caller must re-evaluate the curb just after [legalAt] and confirm it is
/// allowed with no uncertainty, and must not offer any of this when the alerts that can extend a restriction (snow, flood,
/// special events) were not freshly checked. A promise that a curb opens is worse than saying nothing.
class WaitInfo {
  const WaitInfo({required this.legalAt, required this.minutes});
  final DateTime legalAt;
  final int minutes;

  /// Wall-clock time the curb opens, so a card left open does not keep counting from a stale "N min".
  String get clock => '${legalAt.hour.toString().padLeft(2, '0')}:${legalAt.minute.toString().padLeft(2, '0')}';

  String get label => minutes <= 1 ? 'legal in about 1 min' : 'legal in about $minutes min';
}

class WaitThenPark {
  WaitThenPark._();

  /// Longest wait that is offered.
  static const maxWaitMinutes = 60;

  /// How old the weather and suspension data may be and still support a "legal soon" claim.
  static const maxOverrideAgeMinutes = 30;

  /// True when the alerts were successfully fetched from the server recently enough for a wait claim. [checkedAt] must be the
  /// persisted real instant of the last successful fetch: `OverrideState.fetchedAt` is re-stamped when a cached document is
  /// decoded at launch, so it would make days-old data look fresh.
  static bool overridesFresh({required bool fromServer, required DateTime? checkedAt, required bool refreshFailed, required DateTime realNow}) {
    if (!fromServer || refreshFailed || checkedAt == null) return false;
    return !realNow.isBefore(checkedAt) && realNow.difference(checkedAt).inMinutes <= maxOverrideAgeMinutes;
  }

  /// A following restriction this close after the curb opens makes "legal soon" worthless.
  static const lookaheadMinutes = 30;

  /// The moment every restriction active at [now] has ended, or null when this verdict is not a short wait: the curb is already
  /// allowed, some active hard finding has no end time, or the wait is longer than [maxWaitMinutes]. The real answer at that
  /// moment is NOT known here: re-evaluate before telling anyone.
  static DateTime? candidate(CurbVerdict v, DateTime now) {
    if (v.verdict == Verdict.allowed) return null;
    DateTime? latest;
    var anyActive = false;
    for (final f in v.findings) {
      if (f.severity != FindingSeverity.hard) continue;
      final starts = f.startsAt;
      final active = starts == null || !starts.isAfter(now);
      if (!active) continue;
      anyActive = true;
      final end = f.endsAt;
      if (end == null) return null; // unbounded: no promise
      if (latest == null || end.isAfter(latest)) latest = end;
    }
    if (!anyActive || latest == null) return null;
    final mins = latest.difference(now).inMinutes;
    if (mins <= 0 || mins > maxWaitMinutes) return null;
    return latest;
  }

  /// Builds the claim from confirmed re-evaluations just past [legalAt]: [after] one minute past, [later] (optional) six minutes
  /// past, beyond the 5-minute grace. Refused when either is not allowed, carries uncertainty or any grace period, or when any
  /// restriction (hard or soft) starts within [lookaheadMinutes] of [legalAt]: a back-to-back rule must never read as legal.
  static WaitInfo? confirm({required DateTime legalAt, required DateTime now, required CurbVerdict after, CurbVerdict? later}) {
    for (final v in [after, if (later != null) later]) {
      if (v.verdict != Verdict.allowed || v.uncertainty != null || v.graceUntil != null) return null;
      for (final f in v.findings) {
        if (f.severity == FindingSeverity.hard) return null;
        final st = f.startsAt;
        if (f.severity == FindingSeverity.soft && st != null && st.difference(legalAt).inMinutes < lookaheadMinutes) return null;
      }
    }
    final mins = (legalAt.difference(now).inSeconds / 60).ceil();
    if (mins <= 0 || mins > maxWaitMinutes) return null;
    return WaitInfo(legalAt: legalAt, minutes: mins);
  }
}
