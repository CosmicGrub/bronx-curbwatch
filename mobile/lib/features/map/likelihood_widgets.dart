// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/engine/spot_likelihood.dart';
import '../../core/models/override_state.dart';
import '../../core/session/arrival_plan.dart';
import '../../core/session/discovery_controller.dart';
import '../../core/session/session_controller.dart';
import '../../core/diagnostics/crash_log.dart';

/// Colours for the likelihood ring/chip. Deliberately not the green/amber/red of rule verdicts, so the two never read as one signal.
class LikelihoodColors {
  LikelihoodColors._();
  static const easy = Color(0xFF19C3A6);
  static const moderate = Color(0xFF9B7BFF);
  static const hard = Color(0xFFE0558A);

  static Color forLabel(LikelihoodLabel l) => switch (l) {
        LikelihoodLabel.easy => easy,
        LikelihoodLabel.moderate => moderate,
        LikelihoodLabel.hard => hard,
      };

  static String hexForLabel(LikelihoodLabel l) => '#${(forLabel(l).toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
}

/// "Arrive at" chooser: Now / +30 min / +1 h / custom time.
class ArrivalChips extends StatelessWidget {
  const ArrivalChips({super.key, required this.plan, required this.nowWall});
  final ArrivalPlan plan;
  final DateTime Function() nowWall;

  Future<void> _pickCustom(BuildContext context) async {
    final now = nowWall();
    final t = await showTimePicker(context: context, initialTime: TimeOfDay(hour: now.hour, minute: now.minute), helpText: 'ARRIVE AT (NEW YORK TIME)');
    if (t == null) return;
    plan.setCustom(ArrivalPlan.nextClockTime(t.hour, t.minute, nowWall()));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: plan,
        builder: (context, _) {
          Widget chip(String label, bool selected, VoidCallback onTap) =>
              ChoiceChip(label: Text(label), selected: selected, onSelected: (_) => onTap());
          return Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            const Text('Arrive', style: TextStyle(fontSize: 12)),
            chip('Now', plan.isNow, () => plan.setOffset(0)),
            chip('+30 min', !plan.isCustom && plan.offsetMin == 30, () => plan.setOffset(30)),
            chip('+1 h', !plan.isCustom && plan.offsetMin == 60, () => plan.setOffset(60)),
            chip(plan.isCustom ? plan.label(nowWall()) : 'Custom', plan.isCustom, () => _pickCustom(context)),
          ]);
        },
      );
}

/// Small "Easy 78" pill. Always reads as an estimate.
class LikelihoodPill extends StatelessWidget {
  const LikelihoodPill({super.key, required this.likelihood});
  final SpotLikelihood likelihood;
  @override
  Widget build(BuildContext context) {
    final c = LikelihoodColors.forLabel(likelihood.label);
    return Semantics(
      label: 'Estimated spot likelihood ${likelihood.label.text}, score ${likelihood.score} of 100. Estimate, not live availability.',
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(color: c.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(12), border: Border.all(color: c.withValues(alpha: 0.7))),
        child: Text('${likelihood.label.text} ${likelihood.score}', style: TextStyle(color: c, fontWeight: FontWeight.w700, fontSize: 12)),
      ),
    );
  }
}

/// Inspector card: spot-likelihood estimate for this block at the chosen arrival time.
class LikelihoodCard extends StatefulWidget {
  const LikelihoodCard({super.key, required this.controller, required this.eval});
  final SessionController controller;
  final CurbEval eval;
  @override
  State<LikelihoodCard> createState() => _LikelihoodCardState();
}

class _LikelihoodCardState extends State<LikelihoodCard> {
  ArrivalEstimate? _est;
  int _gen = 0;

  SessionController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    c.arrival.addListener(_load);
    _load();
  }

  @override
  void didUpdateWidget(LikelihoodCard old) {
    super.didUpdateWidget(old);
    if (old.eval.segment.segmentId != widget.eval.segment.segmentId) _load();
  }

  @override
  void dispose() {
    c.arrival.removeListener(_load);
    _gen++;
    super.dispose();
  }

  Future<void> _load() async {
    final gen = ++_gen;
    final at = c.arrival.resolve(NycClock.nowWall());
    try {
      final e = await DiscoveryService(c).estimate(widget.eval.segment, at,
          knownNow: c.arrival.isNow ? widget.eval.verdict : null, ruleCount: widget.eval.ruleCount);
      if (!mounted || gen != _gen) return;
      setState(() => _est = e);
    } catch (e, st) {
      CrashLog.recordError('spot likelihood', e, st);
      if (!mounted || gen != _gen) return;
      setState(() => _est = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final e = _est;
    final theme = Theme.of(context);
    final now = NycClock.nowWall();
    return Card(
      margin: const EdgeInsets.only(top: 10),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            const Icon(Icons.travel_explore, size: 18),
            const SizedBox(width: 8),
            // Expanded (not Spacer) so the title wraps instead of overflowing at large text sizes.
            Expanded(child: Text('Spot likelihood (estimate)', style: theme.textTheme.titleSmall)),
            if (e != null) ...[const SizedBox(width: 8), LikelihoodPill(likelihood: e.likelihood)],
          ]),
          const SizedBox(height: 8),
          ArrivalChips(plan: c.arrival, nowWall: NycClock.nowWall),
          const SizedBox(height: 8),
          if (e == null)
            const Text('Estimating...')
          else ...[
            if (!c.arrival.isNow)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text('Rules at ${ArrivalPlan.formatArrival(e.arrival, now)}: ${e.verdict.headline}', style: theme.textTheme.bodyMedium),
              ),
            for (final r in e.likelihood.reasons.take(4))
              Padding(padding: const EdgeInsets.only(bottom: 2), child: Text('• $r', style: theme.textTheme.bodyMedium)),
          ],
          const SizedBox(height: 6),
          Text(SpotLikelihood.disclaimer, style: theme.textTheme.bodySmall?.copyWith(color: CurbColors.ink.withValues(alpha: .78))),
        ]),
      ),
    );
  }
}
