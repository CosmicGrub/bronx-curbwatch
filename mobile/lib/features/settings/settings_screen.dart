// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../core/diagnostics/crash_log.dart';
import '../../core/session/session_controller.dart';
import '../../core/theme/app_theme.dart';

/// Settings & data transparency. English only for now (localisation is a later milestone).
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.controller});
  final SessionController controller;
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  SessionController get c => widget.controller;
  bool _busy = false;
  String _note = '';

  Future<void> _perms() async {
    setState(() => _busy = true);
    try {
      await c.alarms.requestPermissions();
      _note = c.alarms.exactAlarmsAllowed
          ? 'Notifications and exact alarms are allowed.'
          : 'Exact alarms are off: reminders may arrive a few minutes late. Enable "Alarms & reminders" for CurbWatch in Android settings.';
    } catch (e) {
      _note = 'Could not request permissions: $e';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _testAlert() async {
    await c.alarms.showNow('CurbWatch test alert', 'If you can read this, move-your-car alerts will reach you.');
    if (mounted) setState(() => _note = 'Test alert sent.');
  }

  @override
  Widget build(BuildContext context) {
    final info = c.packInfo;
    final synthetic = c.packIsSynthetic;
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListenableBuilder(
        listenable: c,
        builder: (context, _) => ListView(padding: const EdgeInsets.all(16), children: [
          Text('Data', style: t.titleSmall),
          const SizedBox(height: 6),
          Card(
            color: synthetic ? CurbColors.restricted.withValues(alpha: 0.16) : CurbColors.surfaceHi,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Icon(synthetic ? Icons.science_outlined : Icons.verified_outlined, color: synthetic ? CurbColors.restricted : CurbColors.allowed),
                  const SizedBox(width: 8),
                  Expanded(child: Text(synthetic ? 'Demo data (synthetic)' : 'NYC Open Data', style: const TextStyle(fontWeight: FontWeight.w700))),
                ]),
                const SizedBox(height: 6),
                if (synthetic)
                  const Text('This pack is a built-in demo. Verdicts are NOT based on real street signs. Sync a live pack before relying on them.'),
                Text('Pack built: ${info['built_at'] ?? 'unknown'}'),
                Text('Source: ${info['source'] ?? 'unknown'}'),
                Text('Schema: v${info['schema_version'] ?? '?'}'),
                const SizedBox(height: 4),
                Text('Verdicts are a planning aid, not legal advice. Always read the posted sign.', style: t.bodySmall),
              ]),
            ),
          ),
          const SizedBox(height: 18),
          Text('Driving', style: t.titleSmall),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Driving mode'),
            subtitle: const Text('Larger text and controls on the map HUD.'),
            value: c.drivingMode,
            onChanged: c.setDrivingMode,
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Voice readout'),
            subtitle: const Text('Speak the verdict when you park.'),
            value: c.voiceEnabled,
            onChanged: c.setVoiceEnabled,
          ),
          const SizedBox(height: 10),
          Text('Alerts', style: t.titleSmall),
          const SizedBox(height: 6),
          const Text('First "move soon" alert'),
          const SizedBox(height: 4),
          Wrap(spacing: 8, children: [
            for (final m in const [30, 60, 120])
              ChoiceChip(label: Text(m < 60 ? '$m min' : '${m ~/ 60} h'), selected: c.alertLeadMin == m, onSelected: (_) => c.setAlertLeads(lead: m)),
          ]),
          const SizedBox(height: 10),
          const Text('Last-chance alert'),
          const SizedBox(height: 4),
          Wrap(spacing: 8, children: [
            for (final m in const [5, 10, 15])
              ChoiceChip(label: Text('$m min'), selected: c.alertFinalMin == m, onSelected: (_) => c.setAlertLeads(finalLead: m)),
          ]),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.tonalIcon(onPressed: _busy ? null : _perms, icon: const Icon(Icons.notifications_active_outlined), label: const Text('Check alert permissions')),
            OutlinedButton.icon(onPressed: _testAlert, icon: const Icon(Icons.send_outlined), label: const Text('Send test alert')),
          ]),
          if (_note.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_note, style: t.bodySmall)),
          const SizedBox(height: 18),
          Text('Diagnostics', style: t.titleSmall),
          const SizedBox(height: 4),
          const Text('Errors are logged on this phone only. Nothing is uploaded unless you share the file.'),
          const SizedBox(height: 6),
          Wrap(spacing: 8, children: [
            OutlinedButton.icon(
              icon: const Icon(Icons.ios_share),
              label: const Text('Share log'),
              onPressed: () async {
                final ok = await CrashLog.share();
                if (mounted) setState(() => _note = ok ? 'Log ready to share.' : 'No errors logged.');
              },
            ),
            TextButton(onPressed: () async { await CrashLog.clear(); if (mounted) setState(() => _note = 'Log cleared.'); }, child: const Text('Clear')),
          ]),
          const SizedBox(height: 18),
          Text('Language', style: t.titleSmall),
          const ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.language), title: Text('English (US)'), subtitle: Text('More languages are planned.')),
          const SizedBox(height: 10),
          Text('About', style: t.titleSmall),
          const ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.info_outline), title: Text('Bronx CurbWatch'), subtitle: Text('Offline-first NYC curb rules. Zero paywall.')),
        ]),
      ),
    );
  }
}
