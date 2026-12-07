// ignore_for_file: deprecated_member_use
import '../../core/settings/display_format.dart';
import 'package:flutter/material.dart';

import '../../core/engine/rule_evaluator.dart';
import '../../core/models/override_state.dart';
import '../../core/theme/app_theme.dart';
import '../../core/l10n/curb_l10n.dart';
import '../settings/language_picker.dart';

/// Plain-language summary of a [CurbVerdict]: one big answer, an optional time line and a reason of at most two sentences.
///
/// Presentation only. It reads the evaluator's existing fields (`verdict`, `moveBy`, `governing`, `headline`) and never
/// changes a verdict, so rule semantics stay in `rule_evaluator.dart`.
///   * forbidden  -> "No"
///   * restricted -> "Yes, but", with "Move in 42 min (4:30 PM)" when a move-by time exists
///   * allowed    -> "Yes", or "Not sure" when the check was incomplete
class VerdictSummary {
  const VerdictSummary({required this.verdict, required this.kind, required this.answer, required this.reason, this.timeLine});

  /// Engine verdict, kept for rules and the map ("Not sure" is shown with the caution verdict here, as before).
  final Verdict verdict;

  /// What the person sees: yes, yes but, not sure or no. Drives the icon, word and colour.
  final Answer kind;

  /// The big word.
  final String answer;
  final String reason;

  /// "Move in 42 min (4:30 PM)", "Move by Thu 4:30 PM" or "Move now. It was 4:30 PM." Null when nothing has to be done by a time.
  final String? timeLine;

  /// [nowWall] (NYC wall clock) decides the countdown and whether the time needs a weekday.
  factory VerdictSummary.from(CurbVerdict v, {DateTime? nowWall}) {
    final now = nowWall ?? NycClock.nowWall();
    final kind = v.answer;
    // "Allowed" with thin or old data is shown as "Not sure"; the engine verdict itself is unchanged.
    if (kind == Answer.unsure) {
      return VerdictSummary(
        verdict: Verdict.restricted,
        kind: kind,
        answer: CurbColors.wordForAnswer(kind),
        reason: switch (v.uncertainty) { Uncertainty.sideUnconfirmed => CurbL10n.t.verdictUnsureSide, Uncertainty.unreadableSigns => CurbL10n.t.verdictUnsureUnreadable, Uncertainty.noSignData => CurbL10n.t.verdictUnsureNoSigns, _ => null } ?? CurbL10n.t.verdictUnsureOldPack((v.packAgeDays ?? 0).toString()),
      );
    }
    return VerdictSummary(
      verdict: v.verdict,
      kind: kind,
      answer: CurbColors.wordForAnswer(kind),
      reason: reasonFor(v),
      timeLine: v.moveBy == null ? null : moveLine(v.moveBy!, now),
    );
  }

  /// One time rule everywhere: a countdown with the clock under 3 hours, the clock (with weekday) beyond, and a plain "now" once passed.
  static String moveLine(DateTime moveBy, DateTime now) {
    final diff = moveBy.difference(now);
    if (diff <= Duration.zero) return CurbL10n.t.verdictMoveNow(DisplayFormat.clock(moveBy));
    if (diff < const Duration(hours: 3)) {
      final mins = (diff.inSeconds / 60).ceil();
      return CurbL10n.t.verdictMoveIn(mins.toString(), DisplayFormat.clock(moveBy));
    }
    return CurbL10n.t.verdictMoveBy(formatTime(moveBy, now));
  }

  /// "5:05 PM", or "Thu 5:05 PM" when [t] is not today.
  static String formatTime(DateTime t, DateTime now) {
    final base = DisplayFormat.clock(t);
    final sameDay = t.year == now.year && t.month == now.month && t.day == now.day;
    return sameDay ? base : CurbL10n.t.whenWeekdayTime(CurbL10n.weekdayShort(t.weekday), base);
  }

  /// At most two sentences: the governing finding's title plus the first sentence of its detail (sign quotes dropped).
  /// Never cut with an ellipsis; the exact sign text lives in the details section.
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
    return out;
  }
}

/// The inspector's lead card: a large Yes / No / Until time, an icon and word (never colour alone) and a "Why" line.
class VerdictHero extends StatelessWidget {
  const VerdictHero({super.key, required this.verdict, this.nowWall, this.notes = const [], this.answerSp = 38});
  final CurbVerdict verdict;
  final DateTime? nowWall;

  /// Font size of the big word (the Answer size setting: 38, 46 or 56).
  final double answerSp;

  /// Extra secondary lines (move-by, grace period) shown under the reason.
  final List<String> notes;

  @override
  Widget build(BuildContext context) {
    final s = VerdictSummary.from(verdict, nowWall: nowWall);
    final base = CurbColors.colorForAnswer(s.kind);
    final text = CurbColors.textForAnswer(s.kind);
    final theme = Theme.of(context);
    final time = s.timeLine;
    return Semantics(
      container: true,
      // The answer is read first, then the time, then why. The question is the heading, not part of the spoken answer.
      label: '${s.answer}. ${time == null ? '' : '$time. '}${CurbL10n.t.verdictWhyLabel} ${s.reason}${notes.isEmpty ? '' : ' ${notes.join('. ')}.'}${CurbL10n.isTranslated ? ' ${CurbL10n.t.englishGovernsNote} ${CurbL10n.forTag('en').englishGovernsNote}' : ''}',
      excludeSemantics: true,
      child: Container(
        key: const ValueKey('verdict-hero'),
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: base.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(16), border: Border.all(color: base.withValues(alpha: 0.6), width: s.kind == Answer.no ? 3 : 1.5)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(CurbL10n.t.verdictQuestion, style: theme.textTheme.labelLarge?.copyWith(color: text, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          Row(crossAxisAlignment: CrossAxisAlignment.center, children: [
            Container(
              key: const ValueKey('verdict-badge'),
              width: 56,
              height: 56,
              decoration: BoxDecoration(color: base.withValues(alpha: 0.22), shape: BoxShape.circle),
              child: Icon(CurbColors.iconForAnswer(s.kind), color: text, size: 36),
            ),
            const SizedBox(width: 12),
            Expanded(child: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(s.answer, key: const ValueKey('verdict-answer'), style: TextStyle(color: text, fontSize: answerSp, height: 1.1, fontWeight: FontWeight.w900)))),
          ]),
          if (time != null) ...[
            const SizedBox(height: 8),
            Text(time, key: const ValueKey('verdict-time'), style: theme.textTheme.titleLarge?.copyWith(color: text, fontWeight: FontWeight.w800)),
          ],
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
