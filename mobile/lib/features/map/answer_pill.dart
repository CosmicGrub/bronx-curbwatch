// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../core/engine/rule_evaluator.dart';
import '../../core/session/session_controller.dart';
import '../../core/settings/display_format.dart';
import '../../core/theme/app_theme.dart';
import 'verdict_hero.dart';

/// The answer for the curb nearest to you, always on the main screen while no car is parked: one icon, one word, the street
/// and (when something has to be done by a time) the time line. Tapping opens the full sheet for that curb.
///
/// It reads the same [VerdictSummary] as the sheet, so the two can never disagree.
class AnswerPill extends StatelessWidget {
  const AnswerPill({super.key, required this.controller, required this.onOpen});
  final SessionController controller;
  final void Function(CurbEval) onOpen;

  /// The nearest of [list], or null when it is empty.
  static CurbEval? nearest(List<CurbEval> list) {
    CurbEval? best;
    for (final e in list) {
      if (best == null || e.distanceM < best.distanceM) best = e;
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    final e = nearest(controller.nearby);
    if (e == null || controller.session != null || !controller.settings.value.answerPill) return const SizedBox.shrink();
    final s = VerdictSummary.from(e.verdict);
    final base = CurbColors.colorForAnswer(s.kind);
    final text = CurbColors.textForAnswer(s.kind);
    final street = '${e.segment.displayName} · ${e.segment.sideName}';
    final detail = s.timeLine ?? street;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        button: true,
        excludeSemantics: true,
        onTap: () => onOpen(e),
        label: '${s.answer}. ${s.timeLine == null ? '' : '${s.timeLine}. '}$street, ${DisplayFormat.distance(e.distanceM)}',
        child: Material(
          key: const ValueKey('answer-pill'),
          color: CurbColors.surface.withValues(alpha: 0.97),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20), side: BorderSide(color: base.withValues(alpha: 0.7), width: s.kind == Answer.no ? 3 : 1.5)),
          elevation: 4,
          child: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: () => onOpen(e),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 56),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(color: base.withValues(alpha: 0.22), shape: BoxShape.circle),
                    child: Icon(CurbColors.iconForAnswer(s.kind), color: text, size: 26),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(s.answer, style: TextStyle(color: text, fontSize: controller.settings.value.answerSize.heroSp / 2, fontWeight: FontWeight.w900, height: 1.1)),
                      Text(detail, maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
                    ]),
                  ),
                  Icon(Icons.chevron_right, color: CurbColors.ink == Colors.white ? Colors.black54 : Colors.white70),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
