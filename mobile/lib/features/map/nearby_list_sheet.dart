// ignore_for_file: deprecated_member_use
import '../../core/settings/display_format.dart';
import 'package:flutter/material.dart';

import '../../core/session/session_controller.dart';
import '../../core/theme/app_theme.dart';
import 'curb_inspector_sheet.dart';
import 'verdict_hero.dart';

/// Screen-reader and keyboard friendly alternative to tapping curb dots on the map: the nearby curbs as a list, each row
/// with a verdict icon, the verdict in words and the distance. Opens the same inspector sheet.
Future<void> showNearbyCurbsSheet(BuildContext context, SessionController c) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => NearbyCurbsList(controller: c, onOpen: (e) {
        Navigator.pop(ctx);
        showCurbInspector(context, c, e);
      }),
    );

class NearbyCurbsList extends StatelessWidget {
  const NearbyCurbsList({super.key, required this.controller, required this.onOpen, this.nowWall});
  final SessionController controller;
  final void Function(CurbEval) onOpen;
  final DateTime? nowWall;

  @override
  Widget build(BuildContext context) {
    final items = controller.filteredNearby;
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: Semantics(header: true, child: Text('Curbs near the map centre', style: Theme.of(context).textTheme.titleMedium)),
        ),
        if (items.isEmpty)
          const Padding(padding: EdgeInsets.all(12), child: Text('No curb data near this spot. Pan the map or tap Locate me.')),
        for (final e in items)
          Builder(builder: (context) {
            final s = VerdictSummary.from(e.verdict, nowWall: nowWall);
            return Semantics(
              button: true,
              onTap: () => onOpen(e), // excludeSemantics drops the ListTile's own tap action, so the row must carry one itself
              label: '${e.segment.displayName}, ${e.segment.sideName} side, ${DisplayFormat.distanceSpoken(e.distanceM)}. Parking: ${s.answer}. ${s.timeLine == null ? '' : '${s.timeLine}. '}${s.reason}',
              excludeSemantics: true,
              child: ListTile(
                minVerticalPadding: 8,
                leading: Icon(CurbColors.iconForAnswer(s.kind), color: CurbColors.textForAnswer(s.kind)), // text-grade colour: the base amber is 2:1 on a light sheet
                title: Text('${e.segment.displayName} · ${e.segment.sideName}'),
                subtitle: Text('${s.answer}. ${s.timeLine == null ? '' : '${s.timeLine}. '}${s.reason}'),
                trailing: Text(DisplayFormat.distance(e.distanceM)),
                onTap: () => onOpen(e),
              ),
            );
          }),
      ],
    );
  }
}
