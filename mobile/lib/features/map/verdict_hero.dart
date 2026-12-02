// ignore_for_file: deprecated_member_use
import '../../core/settings/display_format.dart';
import 'package:flutter/material.dart';

import '../../core/engine/rule_evaluator.dart';
import '../../core/models/override_state.dart';
import '../../core/theme/app_theme.dart';
import '../../core/l10n/curb_l10n.dart';
import '../settings/language_picker.dart';

/// Plain-language summary of a [CurbVerdict]: one big answer and one reason line.
///
/// Presentation only. It reads the evaluator's existing fields (`verdict`, `moveBy`, `governing`, `headline`) and never
/// changes a verdict, so rule semantics stay in `rule_evaluator.dart`.
///   * forbidden  -> "No"
///   * restricted -> "Until 4:30 PM" when a move-by time exists, else "Yes, with limits" (meter, alerts)
///   * allowed    -> "Yes"
class VerdictSummary {
  const VerdictSummary({required this.verdict, required this.answer, required this.reason});
  final Verdict verdict;
  final String answer;
  final String reason;

  static const maxReasonChars = 140;

  /// [nowWall] (NYC wall clock) only decides whether the time needs a weekday ("Until Thu 4:30 PM").
  factory VerdictSummary.from(CurbVerdict v, {DateTime? nowWall}) {
    final now = nowWall ?? NycClock.nowWall();
    // "Allowed" with thin or old data is shown as "Not sure" in the caution colours; the engine verdict itself is unchanged.
    if (v.verdict == Verdict.allowed && v.uncertainty != null) {
      return VerdictSummary(
        verdict: Verdict.restricted,
        answer: CurbL10n.t.verdictAnswerUnsure,
        reason: switch (v.uncertainty) { Uncertainty.sideUnconfirmed => CurbL10n.t.verdictUnsureSide, Uncertainty.unreadableSigns => CurbL10n.t.verdictUnsureUnreadable, Uncertainty.noSignData => CurbL10n.t.verdictUnsureNoSigns, _ => null } ?? CurbL10n.t.verdictUnsureOldPack((v.packAgeDays ?? 0).toString()),
      );
    }
    final answer = switch (v.verdict) {
      Verdict.forbidden => CurbL10n.t.verdictAnswerNo,
      Verdict.allowed => CurbL10n.t.verdictAnswerYes,
      Verdict.restricted => v.moveBy != null ? CurbL10n.t.verdictAnswerUntil(formatTime(v.moveBy!, now)) : CurbL10n.t.verdictAnswerYesLimits,
    };
    return VerdictSummary(verdict: v.verdict, answer: answer, reason: reasonFor(v));
  }

  /// "5:05 PM", or "Thu 5:05 PM" when [t] is not today.
  static String formatTime(DateTime t, DateTime now) {
    final base = DisplayFormat.clock(t);
    final sameDay = t.year == now.year && t.month == now.month && t.day == now.day;
    return sameDay ? base : CurbL10n.t.whenWeekdayTime(CurbL10n.weekdayShort(t.weekday), base);
  }

  /// One sentence: the governing finding's title plus the first sentence of its detail (sign quotes dropped).
  static String reasonFor(CurbVerdict v) {
    final g = v.governing;
    if (g == null) return v.headline;
    final title = g.title.trim();
    var detail = g.detail.split('"').first.trim(); // the quoted raw sign text is shown further down
    final stop = RegExp(r'[.!?。！？](\s|$)|[。！？]').firstMatch(detail);
    if (stop != null) detail = detail.substring(0, stop.start + 1);
    detail = detail.trim();
    final dl = detail.toLowerCase().replaceAll(RegExp(r'[.!?。！？]$'), ''), tl = title.toLowerCase();
    var out = detail.isEmpty || dl.contains(tl) || tl.contains(dl) ? (detail.length > title.length ? detail : title) : '$title. $detail';
    if (!RegExp(r'[.!?。！？]$').hasMatch(out)) out = CurbL10n.isTranslated && CurbL10n.current.tag.startsWith('zh') ? '$out。' : '$out.';
    return out.length <= maxReasonChars ? out : '${out.substring(0, maxReasonChars - 1).trimRight()}…';
  }
}

/// The inspector's lead card: a large Yes / No / Until time, an icon and word (never colour alone) and a "Why" line.
class VerdictHero extends StatelessWidget {
  const VerdictHero({super.key, required this.verdict, this.nowWall, this.notes = const []});
  final CurbVerdict verdict;
  final DateTime? nowWall;

  /// Extra secondary lines (move-by, grace period) shown under the reason.
  final List<String> notes;

  @override
  Widget build(BuildContext context) {
    final s = VerdictSummary.from(verdict, nowWall: nowWall);
    final base = CurbColors.forVerdict(s.verdict);
    final text = CurbColors.textForVerdict(s.verdict);
    final theme = Theme.of(context);
    return Semantics(
      container: true,
      label: '${CurbL10n.t.verdictQuestion} ${s.answer}. ${CurbColors.labelForVerdict(s.verdict)}. ${CurbL10n.t.verdictWhyLabel} ${s.reason}${notes.isEmpty ? '' : ' ${notes.join('. ')}.'}${CurbL10n.isTranslated ? ' ${CurbL10n.t.englishGovernsNote} ${CurbL10n.forTag('en').englishGovernsNote}' : ''}',
      excludeSemantics: true,
      child: Container(
        key: const ValueKey('verdict-hero'),
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: base.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(16), border: Border.all(color: base.withValues(alpha: 0.6), width: 1.5)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(CurbColors.iconForVerdict(s.verdict), color: text, size: 20),
            const SizedBox(width: 6),
            Expanded(child: Text(CurbL10n.t.verdictHeroHeading(CurbColors.labelForVerdict(s.verdict)), style: theme.textTheme.labelLarge?.copyWith(color: text, fontWeight: FontWeight.w700))),
          ]),
          const SizedBox(height: 4),
          Text(s.answer, key: const ValueKey('verdict-answer'), style: TextStyle(color: text, fontSize: 44, height: 1.1, fontWeight: FontWeight.w900)),
          const SizedBox(height: 8),
          Text.rich(
            TextSpan(children: [
              TextSpan(text: '${CurbL10n.t.verdictWhyLabel} ', style: const TextStyle(fontWeight: FontWeight.w700)),
              TextSpan(text: s.reason),
            ]),
            key: const ValueKey('verdict-why'),
            style: theme.textTheme.bodyLarge,
          ),
          for (final n in notes) Padding(padding: const EdgeInsets.only(top: 4), child: Text(n, style: theme.textTheme.bodyMedium)),
          EnglishGovernsNote(),
        ]),
      ),
    );
  }
}
