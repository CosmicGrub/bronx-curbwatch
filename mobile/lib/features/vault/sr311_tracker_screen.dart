// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../core/privacy/secure_screen.dart';
import '../../core/models/sr311.dart';
import '../../core/session/session_controller.dart';
import '../../core/storage/sr311_store.dart';
import '../../core/sync/nyc_open_data.dart';
import '../../core/diagnostics/crash_log.dart';
import '../../core/ui/adaptive.dart';

/// Saved 311 request numbers with a live status lookup from NYC Open Data. The agency's closure text is shown exactly as published.
class Sr311TrackerScreen extends StatefulWidget {
  const Sr311TrackerScreen({super.key, required this.controller});
  final SessionController controller;
  @override
  State<Sr311TrackerScreen> createState() => _Sr311TrackerScreenState();
}

class _Sr311TrackerScreenState extends State<Sr311TrackerScreen> {
  SessionController get c => widget.controller;
  List<SavedServiceRequest> _items = const [];
  final _busy = <String>{};

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final l = await c.db.sr311.all();
    if (mounted) setState(() => _items = l);
  }

  void _snack(String s) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  }

  Future<void> _add() async {
    final r = await showDialog<({String number, String label})>(context: context, builder: (_) => const _AddRequestDialog());
    if (r == null || !mounted) return;
    final saved = await c.db.sr311.save(r.number, label: r.label);
    if (!saved) {
      _snack('That does not look like a 311 request number (7 to 10 digits).');
      return;
    }
    await _reload();
    final n = Sr311Number.normalize(r.number);
    if (n != null) await _check(n);
  }

  Future<void> _check(String number) async {
    setState(() => _busy.add(number));
    try {
      final s = await c.openData.lookup311(number);
      if (s == null) {
        _snack('Not in NYC Open Data yet. New requests can take a day or more to appear.');
      } else {
        await c.db.sr311.updateStatus(number, s); // saved even if the screen was closed meanwhile
      }
    } catch (e, st) {
      CrashLog.recordError('311 status lookup', e, st);
      _snack(NycOpenData.failureMessage(e));
    } finally {
      if (mounted) setState(() => _busy.remove(number));
    }
    await _reload();
  }

  Future<void> _delete(SavedServiceRequest r) async {
    await c.db.sr311.delete(r.number);
    await _reload();
  }

  @override
  Widget build(BuildContext context) => SecureScreen(child: _buildSecured(context));

  Widget _buildSecured(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('311 requests')),
      floatingActionButton: FloatingActionButton.extended(onPressed: _add, icon: const Icon(Icons.add), label: const Text('Save number')),
      body: AdaptiveBody(child: _items.isEmpty
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(32),
                child: Text('Save the request number 311 gives you after you report a problem. We look up its status from NYC Open Data and show the agency\'s own closure text.', textAlign: TextAlign.center),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
              itemCount: _items.length + 1,
              separatorBuilder: (_, __) => const SizedBox(height: 8),
              itemBuilder: (_, i) => i == _items.length
                  ? Text('Source: NYC Open Data 311 Service Requests (erm2-nwe9). Updates can lag the agency by a day or more. Only the request number is sent, to data.cityofnewyork.us.', style: Theme.of(context).textTheme.bodySmall)
                  : _card(_items[i]),
            )),
    );
  }

  static String _d(DateTime? t) => t == null ? '' : '${t.month}/${t.day}/${t.year}';

  Widget _card(SavedServiceRequest r) {
    final s = r.lastStatus;
    final busy = _busy.contains(r.number);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('311-${r.number}', style: Theme.of(context).textTheme.titleMedium)),
            IconButton(tooltip: 'Remove', icon: const Icon(Icons.delete_outline), onPressed: () => _delete(r)),
          ]),
          if (r.label.isNotEmpty) Text(r.label),
          if (s == null)
            const Padding(padding: EdgeInsets.only(top: 6), child: Text('Status not checked yet.'))
          else ...[
            const SizedBox(height: 6),
            Wrap(spacing: 8, children: [
              Chip(avatar: Icon(s.isClosed ? Icons.task_alt : Icons.hourglass_bottom, size: 16), label: Text(s.status.isEmpty ? 'Unknown' : s.status)),
              if (s.agency.isNotEmpty) Chip(label: Text(s.agencyName.isEmpty ? s.agency : s.agencyName)),
            ]),
            Text([
              if (s.complaintType.isNotEmpty) s.complaintType,
              if (s.descriptor.isNotEmpty) s.descriptor,
              if (s.address.isNotEmpty) s.address,
            ].join(' · ')),
            Text([
              if (s.createdDate != null) 'Opened ${_d(s.createdDate)}',
              if (s.closedDate != null) 'Closed ${_d(s.closedDate)}',
              if (s.dueDate != null && !s.isClosed) 'Due ${_d(s.dueDate)}',
            ].join(' · '), style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 8),
            Text('What the agency says', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 2),
            SelectableText(s.resolutionDescription.isEmpty ? 'The agency has not published any resolution text for this request.' : s.resolutionDescription),
          ],
          const SizedBox(height: 8),
          Row(children: [
            FilledButton.tonalIcon(
              onPressed: busy ? null : () => _check(r.number),
              icon: busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.refresh),
              label: Text(busy ? 'Checking' : 'Check status'),
            ),
            const SizedBox(width: 10),
            if (r.lastChecked != null) Text('Checked ${_d(r.lastChecked!.toLocal())}', style: Theme.of(context).textTheme.bodySmall),
          ]),
        ]),
      ),
    );
  }
}

/// Number + note. The dialog owns its controllers, so they are disposed with the dialog (not while it animates out).
class _AddRequestDialog extends StatefulWidget {
  const _AddRequestDialog();
  @override
  State<_AddRequestDialog> createState() => _AddRequestDialogState();
}

class _AddRequestDialogState extends State<_AddRequestDialog> {
  final _num = TextEditingController();
  final _label = TextEditingController();

  @override
  void dispose() {
    _num.dispose();
    _label.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Save a 311 request'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(controller: _num, autofocus: true, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Request number', hintText: '311-12345678 or 12345678')),
            TextField(controller: _label, decoration: const InputDecoration(labelText: 'Note (optional)', hintText: 'Blocked hydrant, Grant Ave')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, (number: _num.text, label: _label.text)), child: const Text('Save')),
        ],
      );
}
