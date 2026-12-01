// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../core/session/session_controller.dart';

/// Settings block for the opt-in automation features. Every switch defaults to off and says what is used.
class AutomationSettingsSection extends StatelessWidget {
  const AutomationSettingsSection({super.key, required this.controller});
  final SessionController controller;

  @override
  Widget build(BuildContext context) {
    final a = controller.automation;
    final t = Theme.of(context).textTheme;
    return ListenableBuilder(
      listenable: a,
      builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Automation (optional)', style: t.titleSmall),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Detect parking from motion'),
          subtitle: const Text(
            'Uses Android "Physical activity" recognition (driving, walking, still) and Android Auto disconnects to ask '
            '"Park here?" when you stop driving, and to offer to end your session when you drive off. '
            'Works on this phone only: nothing is uploaded. It never starts a session without your tap, '
            'and may be delayed or missed when Android restricts the app in the background.',
          ),
          value: a.motionEnabled,
          onChanged: a.setMotionEnabled,
        ),
        if (a.motionEnabled) ...[
          const SizedBox(height: 4),
          const Text('Wait this long after you stop before asking'),
          const SizedBox(height: 4),
          Wrap(spacing: 8, children: [
            for (final m in a.allowedMinStopOptions)
              ChoiceChip(label: Text('$m min'), selected: a.minStopMinutes == m, onSelected: (_) => a.setMinStopMinutes(m)),
          ]),
          const SizedBox(height: 6),
        ],
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Watch my plate for new tickets'),
          subtitle: const Text(
            'About every 12 hours, checks the public NYC Open Data parking-violations table for your saved plate and '
            'notifies you about new open summonses. Only your plate and state are sent, only to data.cityofnewyork.us. '
            'Needs plate-lookup consent. Android may delay or skip checks to save battery, so timing is not guaranteed '
            'and the city data can lag the real ticket.',
          ),
          value: a.plateWatchEnabled,
          onChanged: a.setPlateWatchEnabled,
        ),
        if (a.note.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4, bottom: 4), child: Text(a.note, style: t.bodySmall)),
      ]),
    );
  }
}
