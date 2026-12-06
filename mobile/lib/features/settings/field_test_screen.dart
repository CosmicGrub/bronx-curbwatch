// ignore_for_file: deprecated_member_use
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/diagnostics/crash_log.dart';
import '../../core/fieldtest/field_test_model.dart';
import '../../core/fieldtest/field_test_probes.dart';
import '../../core/fieldtest/field_test_registry.dart';
import '../../core/fieldtest/field_test_store.dart';
import '../../core/privacy/temp_exports.dart';
import '../../core/ui/adaptive.dart';
import 'settings_registry.dart' show kAppBuildNumber, kAppVersionName;

/// Guided device checks. Results are saved on the phone as you go; "Share report" writes one JSON file with no location,
/// plate, address or id in it, and hands it to the share sheet. English only: this is a tester screen.
class FieldTestScreen extends StatefulWidget {
  const FieldTestScreen({super.key, required this.store, required this.envFor, this.checks = FieldTestRegistry.checks, this.shareFile, this.tempDir, this.osVersion = '', this.clock});
  final FieldTestStore store;
  final ProbeEnv Function(BuildContext) envFor;
  final List<FieldCheck> checks;
  final Future<void> Function(File f)? shareFile;
  final Future<Directory> Function()? tempDir;
  final String osVersion;
  final DateTime Function()? clock;

  static const devices = ['Fold 5 cover', 'Fold 5 inner', 'Tab S9 FE', 'Other'];

  @override
  State<FieldTestScreen> createState() => _FieldTestScreenState();
}

class _FieldTestScreenState extends State<FieldTestScreen> {
  Map<String, FieldResult> _r = {};
  String _device = '';
  bool _busy = false;
  String _note = '';
  final _notes = <String, TextEditingController>{};

  /// Cards the tester has open. Kept here, not in PageStorage: a note field inside a card stores its own scroll offset under
  /// the same storage bucket, and a bool there crashes it.
  final _open = <String>{};
  final _testerNote = TextEditingController();

  DateTime _now() => (widget.clock ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final c in _notes.values) {
      c.dispose();
    }
    _testerNote.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final r = await widget.store.load();
    final d = await widget.store.device();
    final tn = await widget.store.testerNote();
    if (!mounted) return;
    setState(() {
      _r = r;
      _device = d;
      _testerNote.text = tn;
    });
  }

  TextEditingController _noteFor(String id) => _notes.putIfAbsent(id, () => TextEditingController(text: _r[id]?.note ?? ''));

  Future<void> _mark(FieldCheck c, CheckStatus s) async {
    final all = await widget.store.put(c.id, s, note: _noteFor(c.id).text, data: _r[c.id]?.data ?? const {});
    if (mounted) setState(() => _r = all);
  }

  Future<void> _runAuto(FieldCheck c) async {
    final env = widget.envFor(context);
    final o = await FieldProbes.run(c.id, env);
    final all = await widget.store.put(c.id, o.status, note: o.note, data: o.data);
    if (mounted) setState(() => _r = all);
  }

  Future<void> _runAllAuto() async {
    setState(() {
      _busy = true;
      _note = 'Running measured checks...';
    });
    for (final c in widget.checks.where((c) => c.kind == CheckKind.auto)) {
      if (!mounted) return;
      await _runAuto(c);
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _note = 'Measured checks done.';
      });
    }
  }

  Map<String, Object?> _report() => FieldReport.build(
        appVersion: kAppVersionName,
        appBuild: kAppBuildNumber,
        device: _device,
        osVersion: widget.osVersion,
        checks: widget.checks,
        results: _r,
        now: _now(),
        testerNote: _testerNote.text,
      );

  Future<void> _share() async {
    if (_device.isEmpty) {
      setState(() => _note = 'Choose which screen or device you are testing first, so the report says where it ran.');
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.store.setTesterNote(_testerNote.text);
      final dir = await (widget.tempDir ?? getTemporaryDirectory)();
      final t = _now().toUtc();
      String two(int n) => n.toString().padLeft(2, '0');
      final f = File('${dir.path}/curbwatch_fieldtest_${t.year}${two(t.month)}${two(t.day)}_${two(t.hour)}${two(t.minute)}.json');
      await f.writeAsString(const JsonEncoder.withIndent('  ').convert(_report()), flush: true);
      if (widget.shareFile != null) {
        await widget.shareFile!(f);
      } else {
        await Share.shareXFiles([XFile(f.path, mimeType: 'application/json')], subject: 'Bronx CurbWatch field test report');
        await TempExports.deleteAfterShare(f);
      }
      if (mounted) setState(() => _note = 'Report ready. Send it back in the chat.');
    } catch (e, st) {
      CrashLog.recordError('field test share', e, st);
      if (mounted) setState(() => _note = 'Could not create the report. Your results are still saved.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear all field test results?'),
        content: const Text('This removes the saved results on this phone. A report you already shared is not affected.'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep')), TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Clear'))],
      ),
    );
    if (ok != true) return;
    await widget.store.clear();
    for (final c in _notes.values) {
      c.clear();
    }
    if (mounted) {
      setState(() {
        _r = {};
        _note = 'Results cleared.';
      });
    }
  }

  static const _labels = {CheckStatus.pending: 'Not done', CheckStatus.pass: 'Passed', CheckStatus.fail: 'Failed', CheckStatus.skip: 'Skipped', CheckStatus.info: 'Recorded'};

  IconData _icon(CheckStatus s) => switch (s) {
        CheckStatus.pass => Icons.check_circle_outline,
        CheckStatus.fail => Icons.cancel_outlined,
        CheckStatus.skip => Icons.remove_circle_outline,
        CheckStatus.info => Icons.info_outline,
        CheckStatus.pending => Icons.radio_button_unchecked,
      };

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context);
    final groups = <String, List<FieldCheck>>{};
    for (final c in widget.checks) {
      groups.putIfAbsent(c.group, () => []).add(c);
    }
    final counts = {for (final s in CheckStatus.values) s: 0};
    for (final c in widget.checks) {
      final s = _r[c.id]?.status ?? CheckStatus.pending;
      counts[s] = counts[s]! + 1;
    }
    final done = widget.checks.length - counts[CheckStatus.pending]!;
    return Scaffold(
      appBar: AppBar(title: const Text('Field test')),
      body: SafeArea(
        child: AdaptiveBody(
          child: ListView(padding: const EdgeInsets.all(16), children: [
            Text('Checks that need a real phone. Results are saved here as you go and stay on this phone. When you are done, share the report file and send it back. It holds no location, plate, address or id.', style: t.textTheme.bodyMedium),
            const SizedBox(height: 12),
            Text('Which screen are you testing?', style: t.textTheme.titleSmall),
            const SizedBox(height: 4),
            Wrap(spacing: 8, runSpacing: 4, children: [
              for (final d in FieldTestScreen.devices)
                ChoiceChip(
                  label: Text(d),
                  selected: _device == d,
                  onSelected: (_) async {
                    await widget.store.setDevice(d);
                    if (mounted) setState(() => _device = d);
                  },
                ),
            ]),
            const SizedBox(height: 12),
            Semantics(liveRegion: true, child: Text('$done of ${widget.checks.length} done · ${counts[CheckStatus.pass]} passed · ${counts[CheckStatus.fail]} failed', key: const ValueKey('ft-summary'), style: t.textTheme.titleSmall)),
            const SizedBox(height: 8),
            FilledButton.icon(
              key: const ValueKey('ft-run-auto'),
              style: FilledButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: _busy ? null : _runAllAuto,
              icon: const Icon(Icons.play_arrow),
              label: const Text('Run measured checks'),
            ),
            for (final g in groups.entries) ...[
              const SizedBox(height: 16),
              Text(g.key, style: t.textTheme.titleMedium),
              const SizedBox(height: 4),
              for (final c in g.value) _card(c, t),
            ],
            const SizedBox(height: 16),
            TextField(controller: _testerNote, maxLength: FieldResult.maxNote, minLines: 1, maxLines: 4, decoration: const InputDecoration(labelText: 'Anything else (optional)', helperText: 'Please do not type plates or addresses.')),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.tonalIcon(key: const ValueKey('ft-share'), style: FilledButton.styleFrom(minimumSize: const Size(48, 48)), onPressed: _busy ? null : _share, icon: const Icon(Icons.ios_share), label: const Text('Share report')),
              TextButton(key: const ValueKey('ft-clear'), style: TextButton.styleFrom(minimumSize: const Size(48, 48)), onPressed: _busy ? null : _clear, child: const Text('Clear results')),
            ]),
            if (_note.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Semantics(liveRegion: true, child: Text(_note, key: const ValueKey('ft-note'), style: t.textTheme.bodySmall))),
          ]),
        ),
      ),
    );
  }

  Widget _card(FieldCheck c, ThemeData t) {
    final r = _r[c.id];
    final s = r?.status ?? CheckStatus.pending;
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: ExpansionTile(
        key: ValueKey('ft-tile-${c.id}'),
        initiallyExpanded: _open.contains(c.id),
        onExpansionChanged: (v) => v ? _open.add(c.id) : _open.remove(c.id),
        leading: Icon(_icon(s), color: s == CheckStatus.fail ? t.colorScheme.error : (s == CheckStatus.pass ? t.colorScheme.primary : null)),
        title: Text(c.title),
        subtitle: Text(_labels[s]!, key: ValueKey('ft-status-${c.id}')),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (c.safety != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(c.safety!, style: t.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.bold))),
          if (c.needs != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text('Needs: ${c.needs}', style: t.textTheme.bodySmall)),
          for (var i = 0; i < c.steps.length; i++) Padding(padding: const EdgeInsets.only(bottom: 4), child: Text('${i + 1}. ${c.steps[i]}')),
          if (c.expect.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4, bottom: 8), child: Text('Expect: ${c.expect}', style: t.textTheme.bodySmall)),
          if (r != null && r.data.isNotEmpty) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(r.data.entries.map((e) => '${e.key}: ${e.value}').join(' · '), key: ValueKey('ft-data-${c.id}'), style: t.textTheme.bodySmall)),
          if (r != null && r.note.isNotEmpty && c.kind == CheckKind.auto) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(r.note, style: t.textTheme.bodySmall)),
          if (c.kind == CheckKind.auto)
            Align(alignment: Alignment.centerLeft, child: OutlinedButton(key: ValueKey('ft-run-${c.id}'), style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48)), onPressed: _busy ? null : () => _runAuto(c), child: const Text('Run this check')))
          else ...[
            TextField(controller: _noteFor(c.id), maxLength: FieldResult.maxNote, minLines: 1, maxLines: 3, decoration: const InputDecoration(labelText: 'What you saw (optional)')),
            Wrap(spacing: 8, runSpacing: 4, children: [
              for (final b in const [(CheckStatus.pass, 'Pass'), (CheckStatus.fail, 'Fail'), (CheckStatus.skip, 'Skip')])
                Semantics(
                  label: '${b.$2}: ${c.title}',
                  excludeSemantics: true,
                  button: true,
                  onTap: () => _mark(c, b.$1),
                  child: OutlinedButton(key: ValueKey('ft-${b.$1.name}-${c.id}'), style: OutlinedButton.styleFrom(minimumSize: const Size(64, 48)), onPressed: () => _mark(c, b.$1), child: Text(b.$2)),
                ),
            ]),
          ],
        ],
      ),
    );
  }
}
