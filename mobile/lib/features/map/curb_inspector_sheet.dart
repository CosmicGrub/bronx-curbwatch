// ignore_for_file: deprecated_member_use
import '../../core/settings/display_format.dart';
import 'package:flutter/material.dart';
import '../../core/ui/adaptive.dart';
import 'transit_notes_view.dart';

import '../../core/engine/rule_evaluator.dart';
import '../../core/models/override_state.dart';
import '../../core/models/data_freshness.dart';
import '../../core/location/geo_utils.dart';
import '../../core/models/street_risk.dart';
import '../../core/session/session_controller.dart';
import '../../core/sync/curbwatch_api.dart';
import '../../core/sync/nyc_open_data.dart';
import '../../core/theme/app_theme.dart';
import 'garage_fallback_card.dart';
import 'likelihood_widgets.dart';
import 'curb_planner_card.dart';
import 'pay_for_parking.dart';
import 'report_311_sheet.dart';
import 'verdict_hero.dart';
import '../../core/l10n/curb_l10n.dart';

Future<void> showCurbInspector(
    BuildContext context, SessionController c, CurbEval e) {
  if (useSidePane(MediaQuery.sizeOf(context))) {
    return showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Close curb details',
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (ctx, _, __) => Align(
        alignment: Alignment.centerLeft,
        child: SizedBox(
          key: const ValueKey('curb-side-pane'),
          width: leftPaneWidth(MediaQuery.of(ctx).displayFeatures),
          child: Material(
            elevation: 8,
            color: Theme.of(ctx).colorScheme.surface,
            child: SafeArea(
              child: _SidePaneBody(controller: c, eval: e),
            ),
          ),
        ),
      ),
    );
  }
  final mq = MediaQuery.of(context);
  final below = belowHorizontalFold(mq.size, mq.displayFeatures);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: below == null ? null : BoxConstraints(maxHeight: below),
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: below == null ? 0.62 : 1.0,
      minChildSize: 0.35,
      maxChildSize: 0.95,
      builder: (ctx, scroll) =>
          CurbInspectorSheet(controller: c, eval: e, scroll: scroll),
    ),
  );
}

class _SidePaneBody extends StatefulWidget {
  const _SidePaneBody({required this.controller, required this.eval});
  final SessionController controller;
  final CurbEval eval;
  @override
  State<_SidePaneBody> createState() => _SidePaneBodyState();
}

class _SidePaneBodyState extends State<_SidePaneBody> {
  final _scroll = ScrollController();
  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(children: [
        CurbInspectorSheet(
            controller: widget.controller, eval: widget.eval, scroll: _scroll),
        Positioned(
          top: 4,
          right: 4,
          child: IconButton(
            tooltip: 'Close',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ),
      ]);
}

class CurbInspectorSheet extends StatefulWidget {
  const CurbInspectorSheet(
      {super.key,
      required this.controller,
      required this.eval,
      required this.scroll});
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
    final kinds = {
      'hydrant_blocked': CurbL10n.t.inspectorReportHydrant,
      'sign_missing': CurbL10n.t.inspectorReportSignMissing,
      'sign_damaged': CurbL10n.t.inspectorReportSignDamaged,
      'curb_blocked': CurbL10n.t.inspectorReportCurbBlocked,
      'rule_wrong': CurbL10n.t.inspectorReportRuleWrong,
    };
    final pick = await showModalBottomSheet<String>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: Text(CurbL10n.t.inspectorReportTitle)),
          for (final e in kinds.entries)
            ListTile(
                title: Text(e.value), onTap: () => Navigator.pop(ctx, e.key)),
        ]),
      ),
    );
    if (pick == null) return;
    final res = await widget.controller.reportCurb(_e.segment.segmentId, pick);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(res == 'accepted'
            ? CurbL10n.t.inspectorReportThanks
            : res == 'limited'
                ? CurbL10n.t.inspectorReportDaily
                : res == 'slow_down'
                    ? CurbL10n.t.inspectorReportSlow
                    : CurbL10n.t.inspectorReportFailed)));
  }

  Future<void> _loadGarages() async {
    final c = widget.controller;
    final gs = await c.db.garagesNear(_e.segment.lat, _e.segment.lng);
    if (!mounted) return;
    setState(() => _garages = RuleEvaluator.rankGarages(
        c.effectiveProfile, gs, _e.segment.lat, _e.segment.lng, haversineM));
  }

  Future<void> _flip() async {
    final opp = _e.segment.oppositeSegmentId;
    if (opp == null) return;
    final c = widget.controller;
    final seg = await c.db.segment(opp);
    if (seg == null) return;
    final v = await c.evaluateSegment(seg);
    if (!mounted) return;
    setState(
        () => _e = CurbEval(segment: seg, distanceM: _e.distanceM, verdict: v));
    _loadGarages();
  }

  Future<void> _park() async {
    final c = widget.controller;
    await c.parkHere(_e.segment.segmentId,
        lat: _e.segment.lat, lng: _e.segment.lng);
    if (mounted) Navigator.pop(context);
  }

  Widget _riskCard(BuildContext context, StreetRisk r) {
    final hot = r.level == 'high';
    final codes = r.topCodes.map((c) => StreetRisk.codeLabel(c.$1)).join(', ');
    final hours = r.peakHours.map(StreetRisk.hourLabel).join(' · ');
    return Card(
      margin: const EdgeInsets.only(top: 10),
      child: ListTile(
        leading: Icon(hot ? Icons.local_police : Icons.receipt_long,
            color: hot ? CurbColors.restricted : null),
        title: Text('${r.levelLabel} on ${_e.segment.street}'),
        subtitle: Text(
            '${r.total} tickets since July. Most common: $codes.\nBusiest: $hours.\nWhere tickets were written, not a rule. Follow the signs.'),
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
        leading: Icon(roadway ? Icons.construction : Icons.engineering,
            color: roadway ? CurbColors.restricted : null),
        title: Text(roadway
            ? CurbL10n.t.inspectorClosureRoadway
            : CurbL10n.t.inspectorClosureSidewalk),
        subtitle: Text(
            '${CurbL10n.t.inspectorClosureLine(cl.purpose.isEmpty ? CurbL10n.t.inspectorClosurePurposeDefault : cl.purpose, until)}\n${CurbL10n.t.inspectorClosureNote}'),
        isThreeLine: true,
      ),
    );
  }

  Widget _confidenceChip() {
    final c = widget.controller;
    final (icon, text, color) = c.packIsSynthetic
        ? (
            Icons.science_outlined,
            CurbL10n.t.inspectorDemoData,
            CurbColors.restricted
          )
        : _e.ruleCount == 0
            ? (
                Icons.help_outline,
                CurbL10n.t.inspectorLowConfidence,
                CurbColors.restricted
              )
            : (
                Icons.verified_outlined,
                _e.ruleCount < 0
                    ? CurbL10n.t.inspectorOpenData
                    : CurbL10n.t.inspectorConfidence(_e.ruleCount),
                CurbColors.allowed
              );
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
          Icon(CurbColors.iconForVerdict(v.verdict),
              color: color,
              size: 30,
              semanticLabel: CurbColors.labelForVerdict(v.verdict)),
          const SizedBox(width: 10),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(seg.displayName, style: theme.textTheme.titleLarge),
              Text(
                  CurbL10n.t.inspectorCurbDistance(
                      seg.sideName, DisplayFormat.distance(_e.distanceM)),
                  style: theme.textTheme.bodySmall),
            ]),
          ),
        ]),
        const SizedBox(height: 12),
        VerdictHero(
          verdict: v,
          answerSp: widget.controller.settings.value.answerSize.heroSp,
          notes: [
            if (v.moveBy != null) CurbL10n.t.inspectorMoveBy(_fmt(v.moveBy!)),
            if (v.graceUntil != null)
              CurbL10n.t.inspectorGraceUntil(_fmt(v.graceUntil!)),
          ],
        ),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(CurbL10n.t.inspectorSignsRule,
              style: theme.textTheme.bodySmall),
        ),
        for (final n in dataAgeNotes(widget.controller))
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(n, style: theme.textTheme.bodySmall),
          ),
        TransitNotesView(
            controller: widget.controller, lat: seg.lat, lng: seg.lng),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, children: [
          Chip(
            avatar: Icon(v.fits ? Icons.straighten : Icons.warning_amber,
                size: 16,
                color: v.fits ? CurbColors.allowed : CurbColors.forbidden),
            label: Text(CurbL10n.t.inspectorFit(
                DisplayFormat.length(v.usableFeet),
                DisplayFormat.length(v.requiredFeet))),
          ),
          if (v.sweeperMythLocked)
            Chip(
                avatar: const Icon(Icons.cleaning_services, size: 16),
                label: Text(CurbL10n.t.inspectorSweeperMyth)),
          Chip(label: Text(widget.controller.mission.label)),
          _confidenceChip(),
          for (final r in _reports)
            Chip(
                avatar:
                    Icon(Icons.groups, size: 16, color: CurbColors.restricted),
                label: Text(CurbL10n.t
                    .inspectorReporters(r.label, r.count.toString()))),
          ActionChip(
              avatar: const Icon(Icons.flag_outlined, size: 16),
              label: Text(CurbL10n.t.inspectorReport),
              onPressed: _report),
          ActionChip(
              avatar: const Icon(Icons.campaign_outlined, size: 16),
              label: Text(CurbL10n.t.inspectorReport311),
              onPressed: () => showReport311Sheet(context, seg)),
        ]),
        for (final cl in _e.closures) _closureCard(context, cl),
        if (_risk != null) _riskCard(context, _risk!),
        LikelihoodCard(controller: widget.controller, eval: _e),
        if (v.verdict != Verdict.allowed)
          GarageFallbackCard(
              garages: _garages,
              lat: seg.lat,
              lng: seg.lng,
              reason: CurbL10n.t.inspectorGarageReason),
        if (v.meterPlan != null) ...[
          const SizedBox(height: 12),
          _meterCard(context, v.meterPlan!),
          const SizedBox(height: 8),
          PayForParkingSection(
              loadZone: widget.controller.db.meterForSegment,
              segmentId: seg.segmentId),
        ],
        const SizedBox(height: 16),
        Semantics(
            header: true,
            child: Text(CurbL10n.t.inspectorDetails,
                style: theme.textTheme.titleSmall)),
        const SizedBox(height: 6),
        for (final f in [
          ...v.hard,
          ...v.soft,
          ...v.findings.where((f) => f.severity == FindingSeverity.info)
        ])
          _finding(context, f),
        if (_garages.isNotEmpty && v.verdict == Verdict.allowed) ...[
          const SizedBox(height: 16),
          Text(CurbL10n.t.inspectorGaragesNearby,
              style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          for (final g in _garages.take(3))
            ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              leading: Icon(Icons.local_parking,
                  color: g.heightOk == false
                      ? CurbColors.forbidden
                      : CurbColors.accent),
              title: Text(g.garage.name),
              subtitle: Text([
                DisplayFormat.distance(g.distanceM),
                if (g.garage.maxHeightFt != null)
                  CurbL10n.t.inspectorClearance(
                      g.garage.maxHeightFt!.toStringAsFixed(1)),
                if (g.heightOk == false) CurbL10n.t.inspectorTooTall,
                if (g.suvSurchargeLikely) CurbL10n.t.inspectorSuvSurcharge,
              ].join(' · ')),
            ),
        ],
        const SizedBox(height: 18),
        CurbPlannerCard(
          key: ValueKey('planner-${seg.segmentId}'),
          nowWall: NycClock.nowWall,
          stayVerdict: (stay) => widget.controller.evaluateSegment(seg, stay: stay),
          loadStrip: () => widget.controller.weekStrip(seg),
        ),
        Row(children: [
          if (seg.oppositeSegmentId != null)
            Expanded(
                child: OutlinedButton.icon(
                    onPressed: _flip,
                    icon: const Icon(Icons.swap_horiz),
                    label: Text(
                        CurbL10n.t.inspectorOtherSide(seg.oppositeSideName)))),
          if (seg.oppositeSegmentId != null) const SizedBox(width: 10),
          Expanded(
            child: FilledButton.icon(
              onPressed: v.verdict == Verdict.forbidden ? null : _park,
              icon: const Icon(Icons.local_parking),
              label: Text(CurbL10n.t.inspectorParkHere),
            ),
          ),
        ]),
      ],
    );
  }

  Widget _finding(BuildContext context, Finding f) {
    final (color, icon, word) = switch (f.severity) {
      FindingSeverity.hard => (
          CurbColors.forbidden,
          Icons.block,
          CurbL10n.t.findingWordHard
        ),
      FindingSeverity.soft => (
          CurbColors.restricted,
          Icons.schedule,
          CurbL10n.t.findingWordSoft
        ),
      FindingSeverity.info => (
          CurbColors.accent,
          Icons.info_outline,
          CurbL10n.t.findingWordInfo
        ),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Semantics(
        container: true,
        label:
            '$word: ${f.title}. ${f.detail}${f.citation == null ? '' : ' ${f.citation}'}',
        excludeSemantics: true,
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
              width: 4,
              height: 44,
              margin: const EdgeInsets.only(right: 10),
              decoration: BoxDecoration(
                  color: color, borderRadius: BorderRadius.circular(2))),
          Padding(
              padding: const EdgeInsets.only(right: 8, top: 2),
              child: Icon(icon, size: 18, color: color)),
          Expanded(
            child:
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(f.title,
                  style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(f.detail, style: Theme.of(context).textTheme.bodyMedium),
              if (f.citation != null)
                Text(f.citation!,
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: CurbColors.ink.withValues(alpha: .85))),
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
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const Icon(Icons.payments_outlined, size: 18),
              const SizedBox(width: 8),
              Text(CurbL10n.t.inspectorMeter,
                  style: Theme.of(context).textTheme.titleSmall),
            ]),
            const SizedBox(height: 6),
            Text(m.rateCentsPerHour != null
                ? CurbL10n.t.inspectorMeterMaxStayRate(m.maxStayMin.toString(),
                    (m.rateCentsPerHour! / 100).toStringAsFixed(2))
                : CurbL10n.t.inspectorMeterMaxStay(m.maxStayMin.toString())),
            Text(CurbL10n.t.inspectorMeterRegulated(
                _fmt(m.windowStart), _fmt(m.windowEnd))),
            if (m.canPayAhead) Text(CurbL10n.t.inspectorMeterPayAhead),
            Text(
                CurbL10n.t.inspectorMeterPayByPlate(
                    CurbL10n.isolate(widget.controller.profile.payByPlate)),
                style: Theme.of(context).textTheme.bodySmall),
          ]),
        ),
      );

  static String _fmt(DateTime t) {
    return CurbL10n.t.whenWeekdayTime(
        CurbL10n.weekdayShort(t.weekday), DisplayFormat.clock(t));
  }
}

/// Data-age lines for the curb sheet: when the live alerts were not checked (so no alert is not read as "none"), and how old
/// the street pack is. The pack line is skipped for the synthetic demo pack (it has its own banner) and when no date is known.
@visibleForTesting
List<String> dataAgeNotes(SessionController c, {DateTime? nowUtc}) {
  final now = (nowUtc ?? DateTime.now()).toUtc();
  final t = CurbL10n.t;
  final out = <String>[];
  final st = c.alertsStatusAt(now);
  if (st.needsNotice && st.kind != AlertsFreshness.checking) {
    out.add(st.lastChecked == null ? t.alertsNeverBanner : t.alertsStaleBanner(stampLocal(st.lastChecked!)));
  }
  final built = c.packInfo['built_at'];
  final days = packAgeDays(built, now);
  if (built != null && days != null && !c.packIsSynthetic) {
    final date = packDateLabel(built);
    out.add(days >= kPackOldDays ? t.packOldLine(date, days) : t.packBuiltLine(date));
  }
  return out;
}
