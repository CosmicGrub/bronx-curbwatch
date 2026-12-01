// ignore_for_file: deprecated_member_use
import 'dart:io';

import 'package:flutter/material.dart';

import '../../core/session/session_controller.dart';
import '../../core/settings/app_settings.dart';
import '../../core/settings/storage_usage.dart';
import 'settings_registry.dart';
import 'settings_widgets.dart';

const Map<SettingsSection, String> kSectionBlurbs = {
  SettingsSection.parking: 'Lead times, arrival and walking speed',
  SettingsSection.vehicle: 'Profile, length for curb fit, nickname',
  SettingsSection.map: 'Layers, units, time format, density',
  SettingsSection.accessibility: 'Theme, contrast, text size, voice, motion',
  SettingsSection.notifications: 'Permissions, reminders, quiet hours',
  SettingsSection.automation: 'Motion parking detection, plate watch',
  SettingsSection.data: 'Map data pack, storage, settings backup',
  SettingsSection.privacy: 'Plate consent, export or delete my data',
  SettingsSection.diagnostics: 'Local error log',
  SettingsSection.about: 'Version, credits, licences, limitations',
};

/// Sections whose "Reset section" does something (the others hold no settings, only actions).
const Set<SettingsSection> kResettableSections = {
  SettingsSection.parking,
  SettingsSection.vehicle,
  SettingsSection.map,
  SettingsSection.accessibility,
  SettingsSection.notifications,
  SettingsSection.automation,
  SettingsSection.privacy,
};

/// Categorized settings hub: search at the top, then one expandable card per category.
class SettingsHubScreen extends StatefulWidget {
  const SettingsHubScreen({
    super.key,
    required this.controller,
    this.storageProbe,
    this.cacheDir,
    this.privacySection,
    this.clipboardRead,
    this.clipboardWrite,
    this.shareText,
    this.initiallyExpanded = const {},
  });
  final SessionController controller;

  /// Test hooks (the defaults are the real services).
  final Future<StorageReport> Function()? storageProbe;
  final Future<Directory> Function()? cacheDir;
  final Widget Function(SessionController c)? privacySection;
  final Future<String?> Function()? clipboardRead;
  final Future<void> Function(String text)? clipboardWrite;
  final Future<void> Function(String json)? shareText;
  final Set<SettingsSection> initiallyExpanded;

  @override
  State<SettingsHubScreen> createState() => _SettingsHubScreenState();
}

class _SettingsHubScreenState extends State<SettingsHubScreen> {
  final _search = TextEditingController();
  late final Set<SettingsSection> _open = {...widget.initiallyExpanded};
  String _query = '';
  SessionController get c => widget.controller;

  late final HubEnv _env = HubEnv(
    c: c,
    storageProbe: widget.storageProbe,
    cacheDir: widget.cacheDir,
    privacySection: widget.privacySection,
    clipboardRead: widget.clipboardRead,
    clipboardWrite: widget.clipboardWrite,
    shareText: widget.shareText,
    notice: (m) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
    },
  );
  late final List<SettingEntry> _entries = buildSettingEntries(_env);

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _resetSection(SettingsSection s) async {
    final ok = await confirmDialog(
      context,
      title: 'Reset ${s.title}?',
      body: 'Every setting in "${s.title}" goes back to its default.${s == SettingsSection.privacy ? ' This turns plate lookup consent off.' : ''} Your vehicle profile, tickets, photos and other sections are not touched.',
      action: 'Reset section',
    );
    if (!ok) return;
    await c.settings.resetSection(s);
    await resetServiceSettings(c, s);
    _env.say('${s.title} reset to defaults.');
  }

  Future<void> _resetAll() async {
    final ok = await confirmDialog(
      context,
      title: 'Reset all settings?',
      body: 'Every setting in every section goes back to its default, including automation switches, voice readout and plate lookup consent (all off). '
          'Your vehicle profile, plate, tickets and photos are NOT deleted: use "Delete all my data" in Privacy for that.',
      action: 'Reset all',
    );
    if (!ok) return;
    await c.settings.resetAll();
    for (final s in SettingsSection.values) {
      await resetServiceSettings(c, s);
    }
    _env.say('All settings reset to defaults.');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        actions: [
          PopupMenuButton<String>(
            tooltip: 'More settings actions',
            onSelected: (v) {
              if (v == 'reset') _resetAll();
            },
            itemBuilder: (_) => const [PopupMenuItem(value: 'reset', child: Text('Reset all settings'))],
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: Listenable.merge([c, c.settings]),
        builder: (context, _) {
          final searching = _query.trim().isNotEmpty;
          return ListView(padding: const EdgeInsets.all(16), children: [
            Semantics(
              textField: true,
              label: 'Search settings',
              child: TextField(
                key: const ValueKey('settings-search'),
                controller: _search,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  prefixIcon: const Icon(Icons.search),
                  hintText: 'Search settings',
                  suffixIcon: searching ? IconButton(tooltip: 'Clear search', icon: const Icon(Icons.close), onPressed: () => setState(() {
                        _search.clear();
                        _query = '';
                      })) : null,
                ),
                onChanged: (q) => setState(() => _query = q),
              ),
            ),
            const SizedBox(height: 12),
            if (searching) ..._results() else ..._categories(),
          ]);
        },
      ),
    );
  }

  List<Widget> _results() {
    final hits = _entries.where((e) => e.matches(_query)).toList();
    if (hits.isEmpty) {
      return [Semantics(liveRegion: true, child: Padding(padding: const EdgeInsets.all(24), child: Text('No settings match "${_query.trim()}".', key: const ValueKey('no-results'))))];
    }
    final out = <Widget>[Semantics(liveRegion: true, child: Text('${hits.length} setting${hits.length == 1 ? '' : 's'} found', key: const ValueKey('result-count')))];
    SettingsSection? last;
    for (final e in hits) {
      if (e.section != last) {
        last = e.section;
        out.add(Padding(padding: const EdgeInsets.only(top: 12, bottom: 4), child: SectionHeader(icon: kSectionIcons[e.section]!, title: e.section.title)));
      }
      out.add(Card(child: Padding(padding: const EdgeInsets.all(12), child: e.builder(context))));
      out.add(const SizedBox(height: 8));
    }
    return out;
  }

  List<Widget> _categories() => [
        for (final s in SettingsSection.values) ...[
          Card(
            clipBehavior: Clip.antiAlias,
            child: ExpansionTile(
              key: ValueKey('section-${s.name}'),
              initiallyExpanded: _open.contains(s),
              onExpansionChanged: (x) => setState(() => x ? _open.add(s) : _open.remove(s)),
              leading: Icon(kSectionIcons[s]),
              title: Semantics(header: true, child: Text(s.title)),
              subtitle: Text(kSectionBlurbs[s]!),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: _open.contains(s)
                  ? [
                      if (kResettableSections.contains(s))
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: TextButton.icon(
                            key: ValueKey('reset-section-${s.name}'),
                            onPressed: () => _resetSection(s),
                            icon: const Icon(Icons.restart_alt),
                            label: const Text('Reset section'),
                            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                          ),
                        ),
                      for (final e in _entries.where((e) => e.section == s)) ...[
                        e.builder(context),
                        const Divider(height: 16),
                      ],
                    ]
                  : const [],
            ),
          ),
          const SizedBox(height: 8),
        ],
      ];
}
