// ignore_for_file: deprecated_member_use
import '../../core/settings/display_format.dart';
import 'package:flutter/material.dart';

import '../../core/engine/rule_evaluator.dart';
import '../../core/location/geo_utils.dart';
import '../../core/models/street_risk.dart';
import '../../core/session/session_controller.dart';
import '../../core/sync/curbwatch_api.dart';
import '../../core/sync/nyc_open_data.dart';
import '../../core/theme/app_theme.dart';
import 'garage_fallback_card.dart';
import 'likelihood_widgets.dart';
import 'pay_for_parking.dart';
import 'report_311_sheet.dart';
import 'verdict_hero.dart';

Future<void> showCurbInspector(BuildContext context, SessionController c, CurbEval e) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.62,
      minChildSize: 0.35,
      maxChildSize: 0.95,
      builder: (ctx, scroll) => CurbInspectorSheet(controller: c, eval: e, scroll: scroll),
    ),
  );
}

class CurbInspectorSheet extends StatefulWidget {
  const CurbInspectorSheet({super.key, required this.controller, required this.eval, required this.scroll});
  final SessionController controller;
  final CurbEval eval;
  final ScrollController scroll;
  @override
  State<CurbInspectorSheet> createState() => _CurbInspectorSheetState();
}

class _CurbInspectorSheetState extends State<CurbInspectorSheet> {
  late CurbEval _e = widget.eval;
  List<GarageFit> _garages = const [];
  List<CommunityReport> _reports = const [];
  StreetRisk? _risk;

  @override
  void initState() {
    super.initState();
    _loadGarages();
    widget.controller.db.streetRisk(_e.segment.street).then((r) {
      if (mounted) setState(() => _risk = r);
    });
    widget.controller.communityReports(_e.segment.segmentId).then((r) {
      if (mounted) setState(() => _reports = r);
    });
  }

  Future<void> _report() async {
    final kinds = const {
      'hydrant_blocked': 'Hydrant blocked',
      'sign_missing': 'Sign missing',
      'sign_damaged': 'Sign damaged',
      'curb_blocked': 'Curb blocked',
      'rule_wrong': 'Rule is wrong here',
    };
    final pick = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const ListTile(title: Text('Report a problem on this block')),
          for (final e in kinds.entries) ListTile(title: Text(e.value), onTap: () => Navigator.pop(ctx, e.key)),
        ]),
      ),
    );
    if (pick == null) return;
    final res = await widget.controller.reportCurb(_e.segment.segmentId, pick);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(res == 'accepted' ? 'Thanks. Reports show to others once 3 drivers agree.' : res == 'limited' ? 'Daily limit reached.' : res == 'slow_down' ? 'Slow down, try again in a minute.' : 'Could not send. Check your connection.')));
  }

  Future<void> _loadGarages() async {
    final c = widget.controller;
    final gs = await c.db.garagesNear(_e.segment.lat, _e.segment.lng);
    if (!mounted) return;
    setState(() => _garages = RuleEvaluator.rankGarages(c.effectiveProfile, gs, _e.segment.lat, _e.segment.lng, haversineM));
  }

  Future<void> _flip() async {
    final opp = _e.segment.oppositeSegmentId;
    if (opp == null) return;
    final c = widget.controller;
    final seg = await c.db.segment(opp);
    if (seg == null) return;
    final v = await c.evaluateSegment(seg);
    if (!mounted) return;
    setState(() => _e = CurbEval(segment: seg, distanceM: _e.distanceM, verdict: v));
    _loadGarages();
  }

  Future<void> _park() async {
    final c = widget.controller;
    await c.parkHere(_e.segment.segmentId, lat: _e.segment.lat, lng: _e.segment.lng);
    if (mounted) Navigator.pop(context);
  }

  Widget _riskCard(BuildContext context, StreetRisk r) {
    final hot = r.level == 'high';
    final codes = r.topCodes.map((c) => StreetRisk.codeLabel(c.$1)).join(', ');
    final hours = r.peakHours.map(StreetRisk.hourLabel).join(' · ');
    return Card(
      margin: const EdgeInsets.only(top: 10),
      child: ListTile(
        leading: Icon(hot ? Icons.local_police : Icons.receipt_long, color: hot ? CurbColors.restricted : null),
        title: Text('${r.levelLabel} on ${_e.segment.street}'),
        subtitle: Text('${r.total} tickets since July. Most common: $codes.\nBusiest: $hours.\nWhere tickets were written, not a rule. Follow the signs.'),
        isThreeLine: true,
      ),
    );
  }

  Widget _closureCard(BuildContext context, NycClosure cl) {
    final roadway = cl.impact == ClosureImpact.roadway;
    final until = '${cl.end.month}/${cl.end.day}/${cl.end.year}';
    return Card(
      margin: const EdgeInsets.only(top: 10),
      child: ListTile(
        leading: Icon(roadway ? Icons.construction : Icons.engineering, color: roadway ? CurbColors.restricted : null),
        title: Text(roadway ? 'Street work may block this curb' : 'Street work nearby (sidewalk)'),
        subtitle: Text('${cl.purpose.isEmpty ? 'Permitted work' : cl.purpose} · until $until\nCity permit data. Always follow posted signs and cones.'),
        isThreeLine: true,
      ),
    );
  }

  Widget _confidenceChip() {
    final c = widget.controller;
    final (icon, text, color) = c.packIsSynthetic
        ? (Icons.science_outlined, 'Demo data', CurbColors.restricted)
        : _e.ruleCount == 0
            ? (Icons.help_outline, 'Low confidence: no posted rules on file', CurbColors.restricted)
            : (Icons.verified_outlined, _e.ruleCount < 0 ? 'NYC Open Data' : 'Confidence: ${_e.ruleCount} posted rule${_e.ruleCount == 1 ? '' : 's'}', CurbColors.allowed);
    return Chip(avatar: Icon(icon, size: 16, color: color), label: Text(text));
  }

  @override
  Widget build(BuildContext context) {
    final v = _e.verdict;
    final seg = _e.segment;
    final color = CurbColors.forVerdict(v.verdict);
    final theme = Theme.of(context);
    return ListView(
      controller: widget.scroll,
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
      children: [
        Row(children: [
          Icon(CurbColors.iconForVerdict(v.verdict), color: color, size: 30, semanticLabel: CurbColors.labelForVerdict(v.verdict)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(seg.displayName, style: theme.textTheme.titleLarge),
              Text('${seg.sideName} curb · ${DisplayFormat.distance(_e.distanceM)} away', style: theme.textTheme.bodySmall),
            ]),
          ),
        ]),
        const SizedBox(height: 12),
        VerdictHero(
          verdict: v,
          notes: [
            if (v.moveBy != null) 'Move by ${_fmt(v.moveBy!)}',
            if (v.graceUntil != null) 'Grace until ${_fmt(v.graceUntil!)} (5 min)',
          ],
        ),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, children: [
          Chip(
            avatar: Icon(v.fits ? Icons.straighten : Icons.warning_amber, size: 16, color: v.fits ? CurbColors.allowed : CurbColors.forbidden),
            label: Text('${DisplayFormat.length(v.usableFeet)} usable / ${DisplayFormat.length(v.requiredFeet)} needed'),
          ),
          if (v.sweeperMythLocked) const Chip(avatar: Icon(Icons.cleaning_services, size: 16), label: Text('Sweeper myth: sign governs')),
          Chip(label: Text(widget.controller.mission.label)),
          _confidenceChip(),
          for (final r in _reports)
            Chip(avatar: Icon(Icons.groups, size: 16, color: CurbColors.restricted), label: Text('${r.label} (${r.count} drivers)')),
          ActionChip(avatar: const Icon(Icons.flag_outlined, size: 16), label: const Text('Report'), onPressed: _report),
          ActionChip(avatar: const Icon(Icons.campaign_outlined, size: 16), label: const Text('Report to 311'), onPressed: () => showReport311Sheet(context, seg)),
        ]),
        for (final cl in _e.closures) _closureCard(context, cl),
        if (_risk != null) _riskCard(context, _risk!),
        LikelihoodCard(controller: widget.controller, eval: _e),
        if (v.verdict != Verdict.allowed) GarageFallbackCard(garages: _garages, lat: seg.lat, lng: seg.lng, reason: 'Curb parking is restricted here.'),
        if (v.meterPlan != null) ...[
          const SizedBox(height: 12),
          _meterCard(context, v.meterPlan!),
          const SizedBox(height: 8),
          PayForParkingSection(loadZone: widget.controller.db.meterForSegment, segmentId: seg.segmentId),
        ],
        const SizedBox(height: 16),
        Semantics(header: true, child: Text('Details', style: theme.textTheme.titleSmall)),
        const SizedBox(height: 6),
        for (final f in [...v.hard, ...v.soft, ...v.findings.where((f) => f.severity == FindingSeverity.info)]) _finding(context, f),
        if (_garages.isNotEmpty && v.verdict == Verdict.allowed) ...[
          const SizedBox(height: 16),
          Text('Garages nearby', style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          for (final g in _garages.take(3))
            ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              leading: Icon(Icons.local_parking, color: g.heightOk == false ? CurbColors.forbidden : CurbColors.accent),
              title: Text(g.garage.name),
              subtitle: Text([
                DisplayFormat.distance(g.distanceM),
                if (g.garage.maxHeightFt != null) 'clearance ${g.garage.maxHeightFt!.toStringAsFixed(1)} ft',
                if (g.heightOk == false) 'too tall',
                if (g.suvSurchargeLikely) 'SUV surcharge likely',
              ].join(' · ')),
            ),
        ],
        const SizedBox(height: 18),
        Row(children: [
          if (seg.oppositeSegmentId != null)
            Expanded(child: OutlinedButton.icon(onPressed: _flip, icon: const Icon(Icons.swap_horiz), label: Text('Other side (${seg.oppositeSideName})'))),
          if (seg.oppositeSegmentId != null) const SizedBox(width: 10),
          Expanded(
            child: FilledButton.icon(
              onPressed: v.verdict == Verdict.forbidden ? null : _park,
              icon: const Icon(Icons.local_parking),
              label: const Text('Park here'),
            ),
          ),
        ]),
      ],
    );
  }

  Widget _finding(BuildContext context, Finding f) {
    final (color, icon, word) = switch (f.severity) {
      FindingSeverity.hard => (CurbColors.forbidden, Icons.block, 'Not allowed'),
      FindingSeverity.soft => (CurbColors.restricted, Icons.schedule, 'Limit'),
      FindingSeverity.info => (CurbColors.accent, Icons.info_outline, 'Note'),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Semantics(
        container: true,
        label: '$word: ${f.title}. ${f.detail}${f.citation == null ? '' : ' ${f.citation}'}',
        excludeSemantics: true,
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(width: 4, height: 44, margin: const EdgeInsets.only(right: 10), decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(2))),
          Padding(padding: const EdgeInsets.only(right: 8, top: 2), child: Icon(icon, size: 18, color: color)),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(f.title, style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(f.detail, style: Theme.of(context).textTheme.bodyMedium),
              if (f.citation != null) Text(f.citation!, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Colors.white70)),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _meterCard(BuildContext context, MeterPlan m) => Card(
        color: CurbColors.surfaceHi,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.payments_outlined, size: 18),
              const SizedBox(width: 8),
              Text('Meter', style: Theme.of(context).textTheme.titleSmall),
            ]),
            const SizedBox(height: 6),
            Text('Max stay ${m.maxStayMin} min${m.rateCentsPerHour != null ? ' · \$${(m.rateCentsPerHour! / 100).toStringAsFixed(2)}/hr' : ''}'),
            Text('Regulated ${_fmt(m.windowStart)} to ${_fmt(m.windowEnd)}'),
            if (m.canPayAhead) const Text('You can pay ahead before the meter starts.'),
            Text('Pay by plate: ${widget.controller.profile.payByPlate}', style: Theme.of(context).textTheme.bodySmall),
          ]),
        ),
      );

  static String _fmt(DateTime t) {
    return '${const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][t.weekday - 1]} ${DisplayFormat.clock(t)}';
  }
}
