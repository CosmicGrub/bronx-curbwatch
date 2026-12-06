// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../core/engine/destination_ranker.dart';
import '../../core/engine/spot_likelihood.dart';
import '../../core/models/override_state.dart';
import '../../core/session/arrival_plan.dart';
import '../../core/l10n/curb_l10n.dart';
import '../../core/session/discovery_controller.dart';
import '../../core/session/experience_mode.dart';
import '../../core/session/session_controller.dart';
import '../../core/theme/app_theme.dart';
import 'garage_fallback_card.dart';
import 'likelihood_widgets.dart';

/// Bottom-left map panel: destination search, "arrive at" chooser, likelihood layer toggle and ranked results.
/// Everything here is an estimate from rules and history, never live availability.
class DiscoveryPanel extends StatefulWidget {
  const DiscoveryPanel(
      {super.key,
      required this.controller,
      required this.discovery,
      required this.onRecentre});
  final SessionController controller;
  final DiscoveryController discovery;

  /// Recentre the map on a point (the screen owns the map controller).
  final void Function(double lat, double lng) onRecentre;

  @override
  State<DiscoveryPanel> createState() => _DiscoveryPanelState();
}

class _DiscoveryPanelState extends State<DiscoveryPanel> {
  final _text = TextEditingController();
  bool _expanded = false;

  DiscoveryController get d => widget.discovery;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    FocusScope.of(context).unfocus();
    await d.search(_text.text);
    if (!mounted) return;
    final p = d.destination;
    if (p != null) widget.onRecentre(p.lat, p.lng);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([d, widget.controller.experience]),
      builder: (context, _) {
        final theme = Theme.of(context);
        // Cap at 42% of the screen, and never more than the parent offers (the overlay layout gives only the
        // space left under the HUD). The search row stays pinned; everything below it scrolls.
        return LayoutBuilder(builder: (context, box) {
          final cap = MediaQuery.sizeOf(context).height * 0.42;
          final maxH = box.maxHeight.isFinite
              ? (box.maxHeight < cap ? box.maxHeight : cap)
              : cap;
          return Semantics(
            container: true,
            label: 'Destination search and parking likelihood',
            child: Material(
              color: CurbColors.surface.withValues(alpha: 0.97),
              borderRadius: BorderRadius.circular(18),
              elevation: 4,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxH),
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(children: [
                          Expanded(
                            child: TextField(
                              controller: _text,
                              textInputAction: TextInputAction.search,
                              onSubmitted: (_) => _go(),
                              onTap: () => setState(() => _expanded = true),
                              decoration: InputDecoration(
                                isDense: true,
                                hintText: 'Where to? Address or place',
                                prefixIcon: const Icon(Icons.search),
                                suffixIcon: d.destination != null ||
                                        _text.text.isNotEmpty
                                    ? IconButton(
                                        tooltip: 'Clear',
                                        icon: const Icon(Icons.close),
                                        onPressed: () {
                                          _text.clear();
                                          d.clearSearch();
                                          setState(() {});
                                        },
                                      )
                                    : null,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          IconButton.filled(
                              tooltip: 'Search destination',
                              onPressed: d.searching ? null : _go,
                              icon: const Icon(Icons.arrow_forward)),
                        ]),
                        Flexible(
                          fit: FlexFit.loose,
                          child: SingleChildScrollView(
                            key: const ValueKey('discovery-panel-scroll'),
                            child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (_expanded ||
                                      d.destination != null ||
                                      d.layerOn) ...[
                                    const SizedBox(height: 6),
                                    ArrivalChips(
                                        plan: d.arrival,
                                        nowWall: NycClock.nowWall),
                                    const SizedBox(height: 4),
                                    Wrap(
                                        spacing: 6,
                                        runSpacing: 4,
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        children: [
                                          FilterChip(
                                            tooltip:
                                                'Show spot likelihood rings on the map (estimate)',
                                            avatar: const Icon(
                                                Icons.blur_circular,
                                                size: 16),
                                            label:
                                                const Text('Likelihood layer'),
                                            selected: d.layerOn,
                                            onSelected: d.setLayer,
                                          ),
                                          if (d.layerOn) ...[
                                            for (final l
                                                in LikelihoodLabel.values)
                                              Semantics(
                                                label:
                                                    'Map ring colour legend: ${l.text} likelihood',
                                                excludeSemantics: true,
                                                child: Row(
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      Icon(
                                                          Icons.circle_outlined,
                                                          size: 12,
                                                          color:
                                                              LikelihoodColors
                                                                  .forLabel(l)),
                                                      const SizedBox(width: 3),
                                                      Text(l.text,
                                                          style:
                                                              const TextStyle(
                                                                  fontSize:
                                                                      11)),
                                                    ]),
                                              ),
                                          ],
                                        ]),
                                    if (d.layerOn || d.destination != null)
                                      Padding(
                                        padding: const EdgeInsets.only(top: 2),
                                        child: Text(SpotLikelihood.disclaimer,
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                                    color: CurbColors.ink.withValues(alpha: .78),
                                                    fontSize: 11)),
                                      ),
                                  ],
                                  if (d.searching)
                                    const Padding(
                                        padding: EdgeInsets.only(top: 8),
                                        child: LinearProgressIndicator()),
                                  if (d.message.isNotEmpty)
                                    Padding(
                                        padding: const EdgeInsets.only(top: 8),
                                        child: Text(d.message,
                                            style: theme.textTheme.bodyMedium)),
                                  if (d.places.length > 1 && !d.searching)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 6),
                                      child: Wrap(
                                          spacing: 6,
                                          runSpacing: 4,
                                          children: [
                                            for (final p in d.places.take(4))
                                              ChoiceChip(
                                                label: Text(p.label,
                                                    overflow:
                                                        TextOverflow.ellipsis),
                                                selected:
                                                    identical(p, d.destination),
                                                onSelected: (_) async {
                                                  await d.choosePlace(p);
                                                  widget.onRecentre(
                                                      p.lat, p.lng);
                                                },
                                              ),
                                          ]),
                                    ),
                                  if (d.destination != null && !d.searching)
                                    ..._results(context),
                                ]),
                          ),
                        ),
                      ]),
                ),
              ),
            ),
          );
        });
      },
    );
  }

  List<Widget> _results(BuildContext context) {
    final theme = Theme.of(context);
    final dest = d.destination!;
    final usable = d.usableResults;
    final at = d.resultsArrival;
    return [
      const SizedBox(height: 8),
      Text(
        'Near ${dest.label}${at == null ? '' : ' · arriving ${d.arrival.isNow ? 'now' : ArrivalPlan.formatArrival(at, NycClock.nowWall())}'}',
        style: theme.textTheme.titleSmall,
      ),
      const SizedBox(height: 4),
      Wrap(spacing: 6, runSpacing: 0, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text('How long will you stay?', style: theme.textTheme.bodySmall),
        for (final o in const [(null, 'Not set'), (Duration(minutes: 30), '30 min'), (Duration(hours: 1), '1 h'), (Duration(hours: 2), '2 h'), (Duration(hours: 4), '4 h'), (Duration(hours: 8), '8 h')])
          ChoiceChip(
            key: ValueKey('stay-${o.$2}'),
            label: Text(o.$2),
            selected: d.stay == o.$1,
            onSelected: (_) => d.setStay(o.$1),
          ),
      ]),
      for (final r in usable)
        Semantics(
          button: true,
          onTapHint: 'Centre the map on this curb',
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            minTileHeight: 56,
            leading: Icon(CurbColors.iconForVerdict(r.verdict.verdict),
                color: CurbColors.forVerdict(r.verdict.verdict)),
            title: Text('${r.segment.displayName} · ${r.segment.sideName}'),
            // Ranking keeps using the walk estimate; only the words change on wheels (driving distance, no minutes of walking).
            subtitle: Text([
              widget.controller.experience.walkingAllowed
                  ? '${CurbColors.labelForVerdict(r.verdict.verdict)} · ${r.walk.label}'
                  : CurbL10n.t.discoverDriveSubtitle(CurbColors.labelForVerdict(r.verdict.verdict), DriveText.distance(r.straightLineM)),
              if (r.cost?.label != null) r.cost!.label!,
            ].join('\n')),
            trailing: LikelihoodPill(likelihood: r.likelihood),
            isThreeLine: r.cost?.label != null,
            onTap: () => widget.onRecentre(r.segment.lat, r.segment.lng),
          ),
        ),
      if (d.waitResults.isNotEmpty) ...[
        const SizedBox(height: 8),
        Text('Legal soon', style: theme.textTheme.titleSmall),
        for (final r in d.waitResults)
          ListTile(
            key: ValueKey('wait-${r.segment.segmentId}'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: const Icon(Icons.schedule),
            title: Text('${r.segment.displayName} · ${r.segment.sideName}'),
            subtitle: Text('${d.waits[r.segment.segmentId]!.label} (about ${d.waits[r.segment.segmentId]!.clock}). Alerts were fetched within 30 minutes of this search; read the signs when you get there.'),
            onTap: () => widget.onRecentre(r.segment.lat, r.segment.lng),
          ),
      ],
      if (usable.isNotEmpty)
        Text(
            widget.controller.experience.walkingAllowed
                ? WalkEstimate.noteFor(widget.controller.settings.value.walkMetersPerMinute)
                : CurbL10n.t.discoverDriveNote,
            style: theme.textTheme.bodySmall
                ?.copyWith(color: theme.colorScheme.onSurface.withValues(alpha: 0.7), fontSize: 11)),
      if (usable.isEmpty)
        GarageFallbackCard(
          garages: d.destinationGarages,
          lat: dest.lat,
          lng: dest.lng,
          title: 'Garages near the destination',
          reason: 'No legal curb found nearby at that time.',
        ),
    ];
  }
}
