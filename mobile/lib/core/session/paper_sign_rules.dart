import '../diagnostics/crash_log.dart';
import '../engine/rule_evaluator.dart';
import '../models/curb_models.dart';

/// Turns scanned temporary paper signs (vault entries of kind `paperSign`) into dated [SignRule]s.
///
/// Pure function, extracted from `SessionController.buildTempRules` (audit item A2) so it can be tested without a database.
/// The controller still reads the vault once and passes the entries in.
class PaperSignRules {
  PaperSignRules._();

  /// Dated paper-sign rules in force at [wallNow] within [horizon], keyed by segment id.
  static Map<String, List<SignRule>> build(Iterable<VaultEntry> paperSigns, DateTime wallNow, Duration horizon) {
    final out = <String, List<SignRule>>{};
    for (final e in paperSigns) {
      try {
        _add(out, e, wallNow, horizon);
      } catch (err, st) {
        // One damaged vault row (bad date, missing field) must not take every curb verdict down with it: skip that sign.
        CrashLog.recordError('paper sign rule', err, st);
      }
    }
    return out;
  }

  static void _add(Map<String, List<SignRule>> out, VaultEntry e, DateTime wallNow, Duration horizon) {
    final segId = e.data['segmentId'] as String?;
    final ts = e.data['tempSign'] as Map?;
    if (segId == null || ts == null) return;
    final from = ts['validFrom'] == null ? null : DateTime.parse(ts['validFrom'] as String);
    final to = ts['validTo'] == null ? null : DateTime.parse(ts['validTo'] as String);
    if (to == null || !to.isAfter(wallNow)) return;
    if (from != null && from.isAfter(wallNow.add(horizon))) return;
    final cat = RuleCategory.fromDb(ts['category'] as String);
    // A dated paper sign only applies on its printed dates: restrict the weekday mask to those within the horizon.
    var mask = 0;
    for (var d = DateTime.utc(wallNow.year, wallNow.month, wallNow.day); !d.isAfter(wallNow.add(horizon)); d = d.add(const Duration(days: 1))) {
      final inRange = (from == null || !d.isBefore(DateTime.utc(from.year, from.month, from.day))) && !d.isAfter(DateTime.utc(to.year, to.month, to.day));
      if (inRange) mask |= 1 << (d.weekday - 1);
    }
    if (mask == 0) return;
    out.putIfAbsent(segId, () => []).add(SignRule(
          ruleId: 'tmp-${e.id}',
          segmentId: segId,
          category: cat,
          daysMask: mask & (ts['daysMask'] as int),
          startMin: ts['startMin'] as int,
          endMin: ts['endMin'] as int,
          maxStayMin: null,
          isPaid: false,
          schoolDaysOnly: false,
          permitExempt: const {},
          rawText: '${Citations.tempSign}: ${e.rawText.replaceAll(RegExp(r'\s+'), ' ').trim()}',
        ));
  }
}
