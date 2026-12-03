/// How trustworthy "no alert" is right now. Pure model (no I/O) so it can be unit tested.
///
/// The live city alerts (ASP suspensions, snow, flood, stadium) come from the server. When the phone could not reach it, or the
/// last good answer is old, an empty banner would look exactly like "nothing is happening". This model names that case.
enum AlertsFreshness {
  /// Checked recently and the last attempt succeeded: an empty banner really means no alert.
  fresh,

  /// The first check of this launch has not finished and nothing was ever checked on this phone.
  checking,

  /// The last attempt failed (or the document was rejected), or the last good check is older than the threshold.
  stale,

  /// No successful live check has ever been recorded on this phone.
  neverChecked,
}

class AlertsStatus {
  const AlertsStatus(this.kind, this.lastChecked);
  final AlertsFreshness kind;

  /// Real instant of the last successful live check, when known.
  final DateTime? lastChecked;

  /// True when the map must not imply "no alert".
  bool get needsNotice => kind != AlertsFreshness.fresh;
  bool get canRetry => kind == AlertsFreshness.stale || kind == AlertsFreshness.neverChecked;
}

/// Alerts older than this are shown as "not checked" even if the last attempt did not visibly fail.
const Duration kAlertsMaxAge = Duration(hours: 3);

AlertsStatus alertsStatus({
  required bool liveDocInUse,
  required DateTime? checkedAt,
  required DateTime nowUtc,
  required bool attempted,
  required bool lastAttemptFailed,
  Duration maxAge = kAlertsMaxAge,
  Duration skew = const Duration(minutes: 10),
}) {
  final at = checkedAt?.toUtc();
  if (at == null) {
    if (!attempted) return const AlertsStatus(AlertsFreshness.checking, null);
    return const AlertsStatus(AlertsFreshness.neverChecked, null);
  }
  final age = nowUtc.toUtc().difference(at);
  final clockBad = age < -skew; // a timestamp from the future cannot vouch for freshness
  if (!liveDocInUse || lastAttemptFailed || clockBad || age > maxAge) return AlertsStatus(AlertsFreshness.stale, at);
  return AlertsStatus(AlertsFreshness.fresh, at);
}

/// Whole days since the pack was built, or null when [builtAt] is missing or not an ISO date.
int? packAgeDays(String? builtAt, DateTime nowUtc) {
  if (builtAt == null) return null;
  final t = DateTime.tryParse(builtAt);
  if (t == null) return null;
  final d = nowUtc.toUtc().difference(t.toUtc()).inDays;
  return d < 0 ? 0 : d;
}

/// Packs older than this get the "may be out of date" wording.
const int kPackOldDays = 45; // must equal packStaleAfter.inDays (rule_evaluator.dart); a test enforces it

/// "2026-12-02 14:05" in the phone's local time: language-neutral, unambiguous, no locale date data needed.
String stampLocal(DateTime t) {
  final l = t.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${l.year}-${two(l.month)}-${two(l.day)} ${two(l.hour)}:${two(l.minute)}';
}

/// "2026-11-03" (date only) from an ISO built_at, falling back to the raw text's first 10 characters.
String packDateLabel(String builtAt) {
  final t = DateTime.tryParse(builtAt);
  if (t == null) return builtAt.length > 10 ? builtAt.substring(0, 10) : builtAt;
  final l = t.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${l.year}-${two(l.month)}-${two(l.day)}';
}
