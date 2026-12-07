// ignore_for_file: deprecated_member_use
import '../../core/privacy/exif_stripper.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:share_plus/share_plus.dart';
import 'package:uuid/uuid.dart';

import '../../core/privacy/secure_screen.dart';
import '../../core/models/curb_models.dart';
import '../../core/models/dispute.dart';
import '../../core/models/override_state.dart';
import '../../core/ocr/receipt_ocr_service.dart';
import '../../core/ocr/ticket_defect_auditor.dart';
import '../../core/sync/nyc_open_data.dart';
import '../../core/session/session_controller.dart';
import '../../core/theme/app_theme.dart';
import 'dispute_exporter.dart';
import 'sr311_tracker_screen.dart';
import '../../core/diagnostics/crash_log.dart';
import '../../core/vault/park_record.dart';
import '../../core/vault/photo_fix.dart';
import '../../core/vault/photo_geotag.dart';
import '../../core/privacy/photo_vault.dart';
import '../../core/privacy/secure_image.dart';
import '../../core/l10n/curb_l10n.dart';
import '../../core/ui/adaptive.dart';

/// Offline vault: scan receipts, temporary paper signs and summonses. Everything is OCR'd on-device.
class ReceiptVaultScreen extends StatefulWidget {
  const ReceiptVaultScreen({super.key, required this.controller});
  final SessionController controller;
  @override
  State<ReceiptVaultScreen> createState() => _ReceiptVaultScreenState();
}

class _ReceiptVaultScreenState extends State<ReceiptVaultScreen> with SingleTickerProviderStateMixin {
  SessionController get c => widget.controller;
  late final TabController _tabs = TabController(length: 4, vsync: this);
  final _ocr = ReceiptOcrService();
  final _picker = ImagePicker();
  List<VaultEntry> _entries = const [];
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _tabs.dispose();
    _ocr.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final l = await c.db.listVault();
    if (mounted) setState(() => _entries = l);
  }

  /// The id the reminders were armed under: the summons number, or the entry id when none was read.
  static String _summonsKey(VaultEntry e) {
    final t = e.data['ticket'];
    final n = t is Map && t['summonsNumber'] is String ? t['summonsNumber'] as String : null;
    return n == null || n.isEmpty ? e.id : n;
  }

  List<VaultEntry> _of(Set<VaultKind> k) => _entries.where((e) => k.contains(e.kind)).toList();

  Future<void> _scan(ImageSource src) async {
    final x = await _picker.pickImage(source: src, maxWidth: 2400, imageQuality: 90);
    if (x == null) return;
    // The file may carry the camera's own GPS position. The app keeps its own encrypted geotag only when you allow it.
    await ExifStripper.cleanFile(x.path);
    if (mounted) setState(() => _busy = true);
    String? keptPath;
    var entryWritten = false;
    try {
      final r = await _ocr.recognizeFile(x.path);
      final nowWall = NycClock.nowWall();
      final d = DocumentParser.parse(r.text, nowWall);
      if (r.text.trim().isEmpty || d.kind == DocKind.unknown && d.confidence < 0.2) {
        _snack('Could not read that photo. Try better light and fill the frame.');
        return;
      }
      final kind = switch (d.kind) {
        DocKind.parkNyc => VaultKind.parkNycReceipt,
        DocKind.paperSign => VaultKind.paperSign,
        DocKind.summons => VaultKind.summons,
        _ => VaultKind.muniReceipt,
      };
      final data = Map<String, Object?>.from(d.toJson());
      if (kind == VaultKind.paperSign) {
        final seg = c.nearby.isEmpty ? null : c.nearby.first.segment;
        if (seg != null) data['segmentId'] = c.session?.segmentId ?? seg.segmentId;
      }
      // Where the photo was taken (camera only: a gallery photo was not taken here and now). Never blocks saving.
      if (src == ImageSource.camera && c.settings.value.geotagPhotos) {
        final tag = await const PhotoGeotagger().capture(() => photoFix(c));
        if (tag != null) {
          data['geo'] = tag.toJson();
          // A temporary sign belongs to the block the photo was taken on; an accurate geotag beats "nearest to the last fix".
          if (kind == VaultKind.paperSign && tag.segmentId != null) data['segmentId'] = tag.segmentId;
        }
      }
      final id = const Uuid().v4();
      keptPath = await _persistImage(x.path, id);
      final entry = VaultEntry(id: id, kind: kind, capturedAt: DateTime.now().toUtc(), rawText: r.text, data: data, imagePath: keptPath);
      await c.db.putVault(entry);
      entryWritten = true;
      if (d.isReceipt && d.expiresWall != null) await c.armReceipt(d);
      if (kind == VaultKind.summons && data['ticket'] is Map) {
        final tf = TicketFields.fromJson(Map<String, Object?>.from(data['ticket'] as Map));
        // Only a date that was really read on the summons arms deadline reminders (a scan-time placeholder would be wrong).
        if (tf.issuedWall != null && tf.issueDateRead) await c.armTicketReminders(tf.summonsNumber ?? entry.id, tf.issuedWall!);
      }
      if (kind == VaultKind.paperSign) await c.refreshNearby();
      await _reload();
      _snack('Saved ${kind.name} (${(d.confidence * 100).round()}% confidence, ${r.totalMs} ms)');
    } catch (e, st) {
      CrashLog.recordError('vault scan', e, st);
      if (keptPath != null && !entryWritten && keptPath != x.path) await PhotoVault.instance.delete(keptPath); // no orphaned evidence photo
      _snack(e is PhotoStoreException
          ? e.userMessage
          : 'Could not read that photo. Try again with better light, or enter it by hand. Details are in Settings > Diagnostics.');
    } finally {
      // The picker's cache copy is a plain photo of a summons or receipt: drop it unless it is the only copy we could keep.
      if (keptPath != x.path || !entryWritten) await PhotoVault.instance.delete(x.path);
      if (mounted) setState(() => _busy = false);
    }
  }

  void _snack(String s) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  }

  void _addMenu() {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(leading: const Icon(Icons.photo_camera), title: Text(CurbL10n.t.vaultTakePhoto), onTap: () { Navigator.pop(ctx); _scan(ImageSource.camera); }),
          ListTile(leading: const Icon(Icons.photo_library), title: Text(CurbL10n.t.vaultChooseGallery), onTap: () { Navigator.pop(ctx); _scan(ImageSource.gallery); }),
        ]),
      ),
    );
  }

  /// Deletes the parking record, every spot photo of one session (files first), and the session row itself with its exact
  /// position and plate. A session that is still active is not shredded: end it first.
  Future<void> _shredSession(VaultEntry record) async {
    final sid = record.data['sessionId'];
    if (sid is! String) return _delete(record);
    if (c.session?.id == sid) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('This car is still parked. End the session first, then shred it.')));
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Shred this session?'),
        content: const Text('This deletes the parking record, its spot photos, and the saved position and plate for this session from this phone. It cannot be undone.'),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')), FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Shred'))],
      ),
    );
    if (ok != true) return;
    try {
      final all = await c.db.listVault();
      final mine = ParkRecord.forSession(all, sid);
      for (final x in mine) {
        if (x.imagePath != null) await PhotoVault.instance.delete(x.imagePath!);
      }
      for (final x in mine) {
        await c.db.deleteVault(x.id);
      }
      await c.db.deleteSession(sid);
    } catch (e, st) {
      CrashLog.recordError('shred session', e, st);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not shred everything. Try again.')));
    } finally {
      if (mounted) await _reload();
    }
  }

  Future<void> _delete(VaultEntry e) async {
    await c.db.deleteVault(e.id);
    if (e.imagePath != null) await PhotoVault.instance.delete(e.imagePath!); // do not leave an orphaned evidence photo behind
    if (e.kind == VaultKind.summons) await c.cancelTicketReminders(_summonsKey(e)); // a deleted ticket must stop nagging
    await _reload();
    if (e.kind == VaultKind.paperSign) await c.refreshNearby();
  }

  @override
  Widget build(BuildContext context) => SecureScreen(child: _buildSecured(context));

  Widget _buildSecured(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(CurbL10n.t.vaultTitle),
        actions: [
          IconButton(tooltip: CurbL10n.t.vaultTooltipRequests311, icon: const Icon(Icons.support_agent), onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => Sr311TrackerScreen(controller: c)))),
          IconButton(tooltip: CurbL10n.t.vaultTooltipCheckPlate, icon: const Icon(Icons.search), onPressed: _plateLookup),
          IconButton(tooltip: CurbL10n.t.vaultTooltipExportCsv, icon: const Icon(Icons.table_view), onPressed: _entries.isEmpty ? null : () => DisputeExporter.shareCsv(_entries)),
        ],
        bottom: TabBar(controller: _tabs, tabs: [Tab(text: CurbL10n.t.vaultTabReceipts), Tab(text: CurbL10n.t.vaultTabSigns), Tab(text: CurbL10n.t.vaultTabTickets), const Tab(text: 'My spots')]),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _busy ? null : _addMenu,
        icon: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.document_scanner),
        label: Text(_busy ? CurbL10n.t.vaultReading : CurbL10n.t.vaultScan),
      ),
      body: AdaptiveBody(child: TabBarView(controller: _tabs, children: [
        _list(_of({VaultKind.muniReceipt, VaultKind.parkNycReceipt}), 'No receipts yet. Scan a muni-meter or ParkNYC receipt to arm expiry alerts and keep proof of payment.'),
        _list(_of({VaultKind.paperSign}), 'No temporary signs. Scan a paper "No Parking" sign to apply it to your curb verdicts on its dates.'),
        _ticketsTab(),
        _list(_of({VaultKind.spotPhoto, VaultKind.parkRecord}), 'Nothing here yet. Each time you park, a parking record is saved (what the app read about your spot). Add a photo with "Photo of my spot" on the parked card.'),
      ])),
    );
  }

  Widget _empty(String msg) => Center(child: Padding(padding: const EdgeInsets.all(32), child: Text(msg, textAlign: TextAlign.center)));

  Widget _list(List<VaultEntry> l, String emptyMsg) {
    if (l.isEmpty) return _empty(emptyMsg);
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
      itemCount: l.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (_, i) => _entryCard(l[i]),
    );
  }

  Widget _entryCard(VaultEntry e) {
    final d = e.data;
    final exp = d['expiresWall'] as String?;
    final title = switch (e.kind) {
      VaultKind.paperSign => 'Temporary sign',
      VaultKind.parkNycReceipt => 'ParkNYC session',
      VaultKind.summons => 'Summons ${(d['ticket'] as Map?)?['summonsNumber'] ?? ''}',
      VaultKind.muniReceipt => 'Meter receipt',
      VaultKind.spotPhoto => 'Photo of my spot',
      VaultKind.parkRecord => 'Parking record',
    };
    final lines = <String>[
      if (exp != null) 'Expires ${exp.replaceFirst('T', ' ').substring(0, exp.length < 16 ? exp.length : 16)}',
      if (d['meterNumber'] != null) 'Meter ${d['meterNumber']}',
      if (d['plate'] != null) 'Plate ${d['plate']}',
      if (d['amountCents'] != null) '\$${((d['amountCents'] as num) / 100).toStringAsFixed(2)}',
      if (d['tempSign'] is Map) 'Valid ${(((d['tempSign'] as Map)['validFrom'] ?? '?') as String).split('T').first} → ${(((d['tempSign'] as Map)['validTo'] ?? '?') as String).split('T').first}',
    ];
    return Card(
      child: ListTile(
        leading: e.imagePath != null
            ? ClipRRect(borderRadius: BorderRadius.circular(8), child: SecureImage(path: e.imagePath!, width: 48, height: 48, cacheWidth: 96, semanticLabel: 'Photo of $title'))
            : Icon(e.kind == VaultKind.parkRecord ? Icons.fact_check_outlined : Icons.receipt_long),
        title: Text(title),
        subtitle: Text([
          if (e.kind == VaultKind.parkRecord) ParkRecord.summary(e) else
          lines.isEmpty ? 'Captured ${e.capturedAt.toLocal().toString().substring(0, 16)}' : lines.join(' · '),
          if (PhotoGeotag.of(e) != null) PhotoGeotag.of(e)!.label,
        ].join('\n')),
        isThreeLine: PhotoGeotag.of(e) != null,
        trailing: IconButton(tooltip: 'Delete $title', icon: const Icon(Icons.delete_outline), onPressed: () => _delete(e)),
        onTap: () => switch (e.kind) { VaultKind.spotPhoto => _showSpot(e), VaultKind.parkRecord => _showRecord(e), _ => _showRaw(e) },
      ),
    );
  }

  void _showRecord(VaultEntry e) {
    final d = e.data;
    String t(String k) => d[k] == null ? '' : '${d[k]}';
    final rows = <(String, String)>[
      ('Saved', e.capturedAt.toLocal().toString().substring(0, 16)),
      if (t('street').isNotEmpty) ('Where', '${t('street')} (${t('side')} curb)'),
      if (t('verdict').isNotEmpty) ('What the app read', '${t('verdict')}: ${t('headline')}'),
      if (t('moveBy').isNotEmpty) ('Move by', t('moveBy').replaceFirst('T', ' ').substring(0, 16)),
      if (d['accuracyM'] is num) ('Location accuracy', 'about ${(d['accuracyM'] as num).round()} m'),
      if (t('sideNote').isNotEmpty) ('Side chosen', t('sideNote')),
      if (d['ambiguous'] == true) ('Note', 'Two curbs were equally likely when you parked'),
      if (t('uncertainty').isNotEmpty) ('How sure', 'Not sure (${t('uncertainty')})'),
      ('Data version', t('dataRevision')),
    ];
    final findings = d['findings'] is List ? (d['findings'] as List).whereType<Map>().toList() : const <Map>[];
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.65,
        builder: (_, sc) => ListView(controller: sc, padding: const EdgeInsets.all(20), children: [
          Text('Parking record', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          Text(ParkRecord.disclaimer, style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 12),
          for (final r in rows) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text.rich(TextSpan(children: [TextSpan(text: '${r.$1}: ', style: const TextStyle(fontWeight: FontWeight.w700)), TextSpan(text: r.$2)]))),
          if (findings.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Rules in force', style: Theme.of(context).textTheme.titleSmall),
            for (final f in findings) Padding(padding: const EdgeInsets.only(top: 6), child: Text('${f['title']}\n${f['detail']}')),
          ],
          const SizedBox(height: 16),
          Text('The shared copy shows the street, what the app read, and a position rounded to about 100 m. It leaves out the exact spot, the times and any photo.', style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 8),
          Wrap(spacing: 8, children: [
            OutlinedButton.icon(key: const ValueKey('record-share'), icon: const Icon(Icons.ios_share), label: const Text('Share rounded copy'), onPressed: () => Share.share(ParkRecord.shareText(d), subject: 'Parking record')),
            OutlinedButton.icon(key: const ValueKey('record-shred'), icon: const Icon(Icons.delete_forever_outlined), label: const Text('Shred this session'), onPressed: () async { Navigator.pop(context); await _shredSession(e); }),
          ]),
        ]),
      ),
    );
  }

  void _showSpot(VaultEntry e) {
    if (e.imagePath == null) return;
    final tag = PhotoGeotag.of(e);
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        contentPadding: const EdgeInsets.all(12),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          SecureImage(path: e.imagePath!, width: 300, fit: BoxFit.contain, semanticLabel: 'Photo of where you parked'),
          const SizedBox(height: 8),
          Text(['Taken ${e.capturedAt.toLocal().toString().substring(0, 16)}', if (tag != null) tag.label].join('\n')),
        ]),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
      ),
    );
  }

  void _showRaw(VaultEntry e) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        builder: (_, sc) => ListView(controller: sc, padding: const EdgeInsets.all(20), children: [
          Text('Recognized text', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          SelectableText(e.rawText.isEmpty ? '(empty)' : e.rawText, style: const TextStyle(fontFamily: 'monospace', fontSize: 12)),
        ]),
      ),
    );
  }

  // ------------------------------------------------------------------------------------------
  // Tickets: audit + judgment shield
  // ------------------------------------------------------------------------------------------

  Widget _ticketsTab() {
    final tickets = _of({VaultKind.summons});
    final open = <OpenTicket>[];
    for (final e in tickets.where((t) => !t.resolved)) {
      final tj = e.data['ticket'];
      if (tj is! Map) continue;
      final f = TicketFields.fromJson(Map<String, Object?>.from(tj));
      if (f.issuedWall == null || !f.issueDateRead || f.fineCents == null) continue; // a scan-time placeholder would start a made-up clock
      open.add(OpenTicket(summons: f.summonsNumber ?? e.id, issued: NycClock.toInstant(f.issuedWall!), fineCents: f.fineCents!));
    }
    final shield = JudgmentShield.assess(open, DateTime.now().toUtc());
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
      children: [
        _shieldCard(shield),
        const SizedBox(height: 12),
        if (tickets.isEmpty) _empty(CurbL10n.t.vaultEmptyTickets) else for (final t in tickets) ...[_ticketCard(t), const SizedBox(height: 8)],
      ],
    );
  }

  Widget _shieldCard(ShieldReport s) {
    final color = s.bootTowEligibleNow ? CurbColors.forbidden : (s.atRisk ? CurbColors.restricted : CurbColors.allowed);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.shield, color: color),
            const SizedBox(width: 8),
            Text(CurbL10n.t.vaultBootShield, style: Theme.of(context).textTheme.titleMedium),
          ]),
          const SizedBox(height: 8),
          Text('Judgment-stage balance: \$${(s.judgmentSubtotalCents / 100).toStringAsFixed(2)} of \$${(s.thresholdCents / 100).toStringAsFixed(0)} threshold'),
          const SizedBox(height: 6),
          LinearProgressIndicator(value: (s.judgmentSubtotalCents / s.thresholdCents).clamp(0.0, 1.0), color: color, minHeight: 8, borderRadius: BorderRadius.circular(4)),
          const SizedBox(height: 8),
          Text(s.bootTowEligibleNow
              ? CurbL10n.t.vaultOverThreshold
              : s.crossingDate != null
                  ? 'At current pace you reach the threshold on ${s.crossingDate!.toIso8601String().substring(0, 10)} if nothing is paid or disputed.'
                  : CurbL10n.t.vaultNoThreshold),
          const SizedBox(height: 4),
          Text(CurbL10n.t.vaultThresholdNote, style: Theme.of(context).textTheme.bodySmall),
        ]),
      ),
    );
  }

  Future<void> _plateLookup() async {
    if (_busy) return; // a second tap must not start a second request
    final plate = c.profile.licensePlate;
    if (plate.trim().isEmpty) {
      _snack('Set your plate in your vehicle profile first.');
      return;
    }
    if (!c.plateLookupConsent) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(CurbL10n.t.vaultCheckTitle),
          content: Text('Your plate (${c.profile.plateState} ${plate.toUpperCase()}) will be sent over HTTPS to NYC Open Data to look up open and past parking and camera violations. Nothing goes to CurbWatch servers.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(CurbL10n.t.vaultCancel)),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(CurbL10n.t.vaultLookUp)),
          ],
        ),
      );
      if (ok != true || !mounted) return;
      await c.setPlateLookupConsent(true);
    }
    if (!mounted) return;
    setState(() => _busy = true);
    List<OpenSummons> found;
    try {
      found = await c.openData.lookupPlate(plate, c.profile.plateState);
    } catch (e, st) {
      CrashLog.recordError('plate lookup', e, st);
      if (mounted) setState(() => _busy = false);
      _snack(e is ArgumentError ? 'That plate or state does not look valid. Check your vehicle profile (plate letters and digits, 2-letter state).' : NycOpenData.failureMessage(e));
      return;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    final known = {for (final e in _of({VaultKind.summons})) if (e.data['ticket'] is Map) '${(e.data['ticket'] as Map)['summonsNumber']}'};
    final open = found.where((s) => s.isOpen).toList();
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        builder: (ctx, scroll) => ListView(controller: scroll, padding: const EdgeInsets.all(16), children: [
          Text(open.isEmpty ? 'No open tickets found' : '${open.length} open ticket${open.length == 1 ? '' : 's'} · \$${open.fold<double>(0, (a, s) => a + s.amountDue).toStringAsFixed(0)} due',
              style: Theme.of(ctx).textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(
              found.length >= NycOpenData.plateLimit
                  ? 'Showing ${found.length} records for this plate; there may be more. Source: NYC Open Data, may lag recent tickets by a day or more.'
                  : '${found.length} total on record for this plate. Source: NYC Open Data, may lag recent tickets by a day or more.',
              style: Theme.of(ctx).textTheme.bodySmall),
          const SizedBox(height: 10),
          for (final s in open)
            Card(
              child: ListTile(
                title: Text(s.violation.isEmpty ? 'Violation' : s.violation),
                subtitle: Text('Summons ${s.summonsNumber} · ${s.issued == null ? '?' : '${s.issued!.month}/${s.issued!.day}/${s.issued!.year}'} · ${s.status}'),
                trailing: known.contains(s.summonsNumber)
                    ? Icon(Icons.check_circle, color: CurbColors.allowed, semanticLabel: 'Already in your vault')
                    : TextButton(
                        onPressed: () async {
                          Navigator.pop(ctx);
                          await _importSummons(s, plate);
                        },
                        child: Text('\$${s.amountDue.toStringAsFixed(0)} · Add'),
                      ),
              ),
            ),
        ]),
      ),
    );
  }

  Future<void> _importSummons(OpenSummons s, String plate) async {
    final tf = TicketFields(
      summonsNumber: s.summonsNumber,
      plate: plate.toUpperCase(),
      plateState: c.profile.plateState,
      violationDescription: s.violation,
      issuedWall: s.issued,
      // the fine without penalty and interest: the shield adds its own late penalty, amount_due already has one
      fineCents: s.baseFineCents,
      confidence: 1,
      issueDateRead: s.issued != null,
      issueTimeKnown: s.issuedTimeKnown,
    );
    final entry = VaultEntry(
      id: const Uuid().v4(),
      kind: VaultKind.summons,
      capturedAt: DateTime.now().toUtc(),
      rawText: 'Imported from NYC Open Data',
      data: {'ticket': tf.toJson(), 'source': 'nyc_open_data'},
    );
    await c.db.putVault(entry);
    if (s.issued != null) await c.armTicketReminders(s.summonsNumber, s.issued!);
    await _reload();
  }

  /// The picker hands back a cache file Android may purge; copy it into app storage (encrypted at rest, see PhotoVault)
  /// so evidence photos last, then drop the plain cache copy. Throws [PhotoStoreException] (fail closed) rather than keeping a plain photo.
  Future<String> _persistImage(String src, String id) => PhotoVault.instance.store(src, id, deleteSource: true);

  Widget _ticketCard(VaultEntry e) {
    final tj = e.data['ticket'];
    final f = tj is Map ? TicketFields.fromJson(Map<String, Object?>.from(tj)) : null;
    final d = DisputeInfo.fromJson(e.data['dispute']);
    final hearing = d.hearingWall == null ? '' : ' (${d.hearingWall!.month}/${d.hearingWall!.day})';
    return Card(
      child: ListTile(
        leading: Icon(e.resolved ? Icons.task_alt : Icons.gavel, color: e.resolved ? CurbColors.allowed : CurbColors.restricted),
        title: Text('Summons ${f?.summonsNumber ?? '(unread)'}'),
        subtitle: Text(
            '${f?.violationDescription ?? 'Violation ${f?.violationCode ?? '?'}'}${f?.fineCents != null ? ' · \$${(f!.fineCents! / 100).toStringAsFixed(0)}' : ''}\n${d.stage.label}$hearing'),
        isThreeLine: true,
        trailing: IconButton(tooltip: CurbL10n.t.vaultDisputeStatus, icon: const Icon(Icons.flag_outlined), onPressed: () => _disputeSheet(e, f)),
        onTap: f == null ? null : () => _audit(e, f),
      ),
    );
  }

  Future<void> _disputeSheet(VaultEntry e, TicketFields? f) async {
    final before = DisputeInfo.fromJson(e.data['dispute']);
    final result = await showModalBottomSheet<DisputeInfo>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => _DisputeSheet(initial: before),
    );
    if (result == null) return;
    final info = result;
    e.data['dispute'] = info.toJson();
    e.resolved = info.stage.closed;
    await c.db.putVault(e);
    final key = f?.summonsNumber ?? e.id;
    if (info.stage == DisputeStage.hearingScheduled && info.hearingWall != null) {
      await c.armHearingReminders(key, DateTime.utc(info.hearingWall!.year, info.hearingWall!.month, info.hearingWall!.day));
    } else if (before.stage == DisputeStage.hearingScheduled) {
      await c.alarms.cancelForSession('hearing:$key'); // the hearing is no longer scheduled
    }
    if (info.stage.closed) await c.cancelTicketReminders(key); // paid, won or lost: no more deadline reminders
    await _reload();
  }

  Future<void> _audit(VaultEntry e, TicketFields f) async {
    final draft = _AuditDraft(make: f.make ?? '', body: f.bodyType ?? '', myMake: '${e.data['userMake'] ?? ''}', myBody: '${e.data['userBody'] ?? ''}');
    final receipts = <ReceiptCoverage>[
      for (final r in _of({VaultKind.muniReceipt, VaultKind.parkNycReceipt}))
        if (DateTime.tryParse('${r.data['expiresWall']}') != null)
          ReceiptCoverage(
            plate: r.data['plate'] as String?,
            start: DateTime.tryParse('${r.data['startedWall']}'),
            expires: DateTime.parse(r.data['expiresWall'] as String),
            meterNumber: r.data['meterNumber'] as String?,
          ),
    ];
    final supporting = DisputeExporter.supportingFor(f, _of({VaultKind.muniReceipt, VaultKind.parkNycReceipt}));
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => _AuditSheet(
        ticket: f,
        draft: draft,
        context: AuditContext(profile: c.profile, overrides: c.overrides, receiptCoverages: receipts),
        supporting: supporting,
        resolved: e.resolved,
        onToggleResolved: () async {
          e.resolved = !e.resolved;
          await c.db.putVault(e);
          final key = f.summonsNumber ?? e.id;
          if (e.resolved) {
            await c.cancelTicketReminders(key);
          } else if (f.issuedWall != null && f.issueDateRead) {
            await c.armTicketReminders(key, f.issuedWall!);
          }
          if (ctx.mounted) Navigator.pop(ctx);
          unawaited(_reload());
        },
      ),
    );
    // Remember the user's own make and body type for the next audit (they were typed every time before).
    if (draft.myMake.trim() != '${e.data['userMake'] ?? ''}' || draft.myBody.trim() != '${e.data['userBody'] ?? ''}') {
      e.data['userMake'] = draft.myMake.trim();
      e.data['userBody'] = draft.myBody.trim();
      await c.db.putVault(e);
    }
  }
}

/// The text the audit sheet edits; read back after the sheet closes.
class _AuditDraft {
  _AuditDraft({required this.make, required this.body, required this.myMake, required this.myBody});
  String make, body, myMake, myBody;
}

/// Stage / hearing date / notes. Owns its text controller, so it is disposed with the sheet (not while the sheet animates out).
class _DisputeSheet extends StatefulWidget {
  const _DisputeSheet({required this.initial});
  final DisputeInfo initial;
  @override
  State<_DisputeSheet> createState() => _DisputeSheetState();
}

class _DisputeSheetState extends State<_DisputeSheet> {
  late DisputeStage _stage = widget.initial.stage;
  late DateTime? _hearing = widget.initial.hearingWall;
  late final TextEditingController _note = TextEditingController(text: widget.initial.note);

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext ctx) {
    return SingleChildScrollView(
      padding: EdgeInsetsDirectional.fromSTEB(20, 8, 20, MediaQuery.of(ctx).viewInsets.bottom + 20),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(CurbL10n.t.vaultDisputeStatus, style: Theme.of(ctx).textTheme.titleLarge),
        const SizedBox(height: 10),
        DropdownButtonFormField<DisputeStage>(
          isExpanded: true,
          value: _stage,
          decoration: InputDecoration(labelText: CurbL10n.t.vaultStage),
          items: [for (final st in DisputeStage.values) DropdownMenuItem(value: st, child: Text(st.label))],
          onChanged: (v) => setState(() => _stage = v ?? _stage),
        ),
        if (_stage == DisputeStage.hearingScheduled) ...[
          const SizedBox(height: 10),
          OutlinedButton.icon(
            icon: const Icon(Icons.event),
            label: Text(_hearing == null ? CurbL10n.t.vaultPickHearing : CurbL10n.t.vaultHearingDate('${_hearing!.month}/${_hearing!.day}/${_hearing!.year}')),
            onPressed: () async {
              final now = DateTime.now();
              final d = await showDatePicker(context: ctx, firstDate: now.subtract(const Duration(days: 1)), lastDate: now.add(const Duration(days: 730)), initialDate: _hearing != null && _hearing!.isAfter(now) ? _hearing! : now);
              if (d != null && mounted) setState(() => _hearing = DateTime.utc(d.year, d.month, d.day));
            },
          ),
        ],
        const SizedBox(height: 10),
        TextField(controller: _note, decoration: const InputDecoration(labelText: 'Notes (optional)'), maxLines: 2),
        const SizedBox(height: 14),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, DisputeInfo(stage: _stage, hearingWall: _stage == DisputeStage.hearingScheduled ? _hearing : null, note: _note.text.trim())),
          child: Text(CurbL10n.t.vaultSave),
        ),
      ]),
    );
  }
}

/// The 7-point checklist sheet. Owns the four text controllers.
class _AuditSheet extends StatefulWidget {
  const _AuditSheet({required this.ticket, required this.draft, required this.context, required this.supporting, required this.resolved, required this.onToggleResolved});
  final TicketFields ticket;
  final _AuditDraft draft;
  final AuditContext context;
  final List<VaultEntry> supporting;
  final bool resolved;
  final Future<void> Function() onToggleResolved;
  @override
  State<_AuditSheet> createState() => _AuditSheetState();
}

class _AuditSheetState extends State<_AuditSheet> {
  late final _myMake = TextEditingController(text: widget.draft.myMake);
  late final _myBody = TextEditingController(text: widget.draft.myBody);
  late final _make = TextEditingController(text: widget.draft.make);
  late final _body = TextEditingController(text: widget.draft.body);

  @override
  void dispose() {
    _myMake.dispose();
    _myBody.dispose();
    _make.dispose();
    _body.dispose();
    super.dispose();
  }

  void _changed() {
    widget.draft
      ..myMake = _myMake.text
      ..myBody = _myBody.text
      ..make = _make.text
      ..body = _body.text;
    setState(() {});
  }

  @override
  Widget build(BuildContext ctx) {
    final ticket = widget.ticket.copyWith(make: _make.text, bodyType: _body.text);
    final base = widget.context;
    final audit = TicketDefectAuditor.audit(
      ticket,
      AuditContext(profile: base.profile, overrides: base.overrides, userMake: _myMake.text, userBodyType: _myBody.text, receiptCoverages: base.receiptCoverages),
    );
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(20, 0, 20, 20 + MediaQuery.of(ctx).viewInsets.bottom),
      child: ListView(children: [
        Semantics(header: true, child: Text(CurbL10n.t.vaultChecklistTitle, style: Theme.of(ctx).textTheme.titleLarge)),
        const SizedBox(height: 4),
        Text(audit.recommendation),
        const SizedBox(height: 4),
        Text(AuditResult.disclaimer, style: Theme.of(ctx).textTheme.bodySmall),
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
          _field(ctx, _myMake, 'Your vehicle make'),
          _field(ctx, _myBody, 'Your body type'),
          _field(ctx, _make, 'Make on summons'),
          _field(ctx, _body, 'Body on summons'),
        ]),
        const SizedBox(height: 12),
        for (final d in audit.findings)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              switch (d.status) { DefectStatus.found => Icons.flag, DefectStatus.clear => Icons.check_circle_outline, DefectStatus.unknown => Icons.help_outline },
              color: switch (d.status) { DefectStatus.found => CurbColors.allowed, DefectStatus.clear => Theme.of(ctx).colorScheme.onSurfaceVariant, DefectStatus.unknown => CurbColors.restricted },
              semanticLabel: switch (d.status) { DefectStatus.found => CurbL10n.t.vaultFlagged, DefectStatus.clear => CurbL10n.t.vaultNoIssue, DefectStatus.unknown => CurbL10n.t.vaultUnknown },
            ),
            title: Text('${d.point}. ${d.title}'),
            subtitle: Text('${d.detail}\n${d.citation}'),
            isThreeLine: true,
          ),
        const SizedBox(height: 8),
        FilledButton.icon(
          icon: const Icon(Icons.picture_as_pdf),
          label: Text(CurbL10n.t.vaultExportPacket),
          onPressed: () => DisputeExporter.sharePacket(ticket: ticket, audit: audit, supporting: widget.supporting),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          icon: const Icon(Icons.task_alt),
          label: Text(widget.resolved ? CurbL10n.t.vaultReopen : CurbL10n.t.vaultMarkResolved),
          onPressed: widget.onToggleResolved,
        ),
      ]),
    );
  }

  Widget _field(BuildContext ctx, TextEditingController c, String label) {
    final w = (MediaQuery.of(ctx).size.width - 40 - 8) / 2;
    return SizedBox(
      width: w < 140 ? double.infinity : w,
      child: TextField(controller: c, decoration: InputDecoration(labelText: label), onChanged: (_) => _changed()),
    );
  }
}
