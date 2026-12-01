import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import '../../core/models/curb_models.dart';
import '../../core/ocr/ticket_defect_auditor.dart';
import '../../core/privacy/photo_vault.dart';
import '../../core/privacy/temp_exports.dart';

/// Builds a dispute packet (PDF) and a vault CSV, then hands them to the system share sheet.
class DisputeExporter {
  DisputeExporter._();

  /// Quoted CSV field. A value that starts with `= + - @` (or a tab / CR) is prefixed with `'` so a spreadsheet never runs it as a formula.
  static String _csv(String s) {
    final safe = s.isNotEmpty && '=+-@\t\r'.contains(s[0]) ? "'$s" : s;
    return '"${safe.replaceAll('"', '""')}"';
  }

  /// A file-name-safe form of a summons number or id: letters, digits, `-` and `_` only (an Open Data row could hold `../`).
  static String safeFileId(String s) {
    final t = s.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '');
    return t.isEmpty ? DateTime.now().millisecondsSinceEpoch.toString() : (t.length > 40 ? t.substring(0, 40) : t);
  }

  /// Receipts worth attaching to this ticket: plate matches (or is unknown) and the receipt is from the day of the ticket or the
  /// day either side. The rest of the vault (other days, other places) is not put in a file the user will hand to someone else.
  static List<VaultEntry> supportingFor(TicketFields t, Iterable<VaultEntry> receipts) {
    final issued = t.issueDateRead ? t.issuedWall : null;
    if (issued == null) return const [];
    final day = DateTime.utc(issued.year, issued.month, issued.day);
    String n(String? x) => (x ?? '').toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    final tp = n(t.plate);
    bool near(Object? raw) {
      final d = DateTime.tryParse('$raw');
      if (d == null) return false;
      return d.difference(day).abs() <= const Duration(days: 1, hours: 23, minutes: 59);
    }
    return [
      for (final e in receipts)
        if ((n('${e.data['plate'] ?? ''}').isEmpty || tp.isEmpty || n('${e.data['plate']}') == tp) && (near(e.data['expiresWall']) || near(e.data['startedWall']))) e
    ];
  }

  static String vaultCsv(List<VaultEntry> entries) {
    final b = StringBuffer('id,kind,captured_at_utc,plate,meter,expires_wall,amount_cents,resolved\n');
    for (final e in entries) {
      // Summonses keep their fields under `ticket`; receipts keep them at the top level. Both must show up in the export.
      final t = e.data['ticket'] is Map ? e.data['ticket'] as Map : const {};
      Object? pick(String top, [String? inTicket]) => e.data[top] ?? (inTicket == null ? null : t[inTicket]);
      b.writeln([
        _csv(e.id),
        e.kind.name,
        e.capturedAt.toUtc().toIso8601String(),
        _csv('${pick('plate', 'plate') ?? ''}'),
        _csv('${pick('meterNumber', 'meterNumber') ?? ''}'),
        _csv('${e.data['expiresWall'] ?? ''}'),
        _csv('${pick('amountCents', 'fineCents') ?? ''}'),
        e.resolved ? 1 : 0,
      ].join(','));
    }
    return b.toString();
  }

  static Future<pw.Document> buildPacket({
    required TicketFields ticket,
    required AuditResult audit,
    required List<VaultEntry> supporting,
  }) async {
    final doc = pw.Document(title: 'Parking summons dispute packet');
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.letter,
      margin: const pw.EdgeInsets.all(40),
      build: (ctx) => [
        pw.Text('Parking Summons Dispute Packet', style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 4),
        pw.Text('Generated ${DateTime.now().toIso8601String().substring(0, 10)} by Bronx CurbWatch.', style: const pw.TextStyle(fontSize: 9)),
        pw.Text(AuditResult.disclaimer, style: const pw.TextStyle(fontSize: 9)),
        pw.SizedBox(height: 14),
        pw.Text('Summons', style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
        pw.TableHelper.fromTextArray(
          data: [
            ['Summons no.', ticket.summonsNumber ?? ''],
            ['Plate / state', '${ticket.plate ?? ''} ${ticket.plateState ?? ''}'],
            ['Vehicle', '${ticket.make ?? ''} ${ticket.bodyType ?? ''}'],
            ['Violation', '${ticket.violationCode ?? ''} ${ticket.violationDescription ?? ''}'],
            ['Issued', ticket.issuedWall?.toIso8601String().replaceFirst('T', ' ').substring(0, 16) ?? ''],
            ['Time first observed', ticket.timeFirstObserved ?? ''],
            ['Meter', ticket.meterNumber ?? ''],
            ['Location', ticket.location ?? ''],
            ['Fine', ticket.fineCents == null ? '' : '\$${(ticket.fineCents! / 100).toStringAsFixed(2)}'],
          ],
          cellStyle: const pw.TextStyle(fontSize: 10),
          headers: null,
        ),
        pw.SizedBox(height: 14),
        pw.Text('Checklist results', style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 4),
        pw.Text(audit.recommendation, style: const pw.TextStyle(fontSize: 10)),
        pw.SizedBox(height: 6),
        for (final f in audit.findings)
          pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 6),
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Text('${f.point}. ${f.title}: ${switch (f.status) { DefectStatus.found => 'FLAGGED: worth a closer look', DefectStatus.clear => 'no issue found', DefectStatus.unknown => 'could not be checked' }}',
                  style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
              pw.Text(f.detail, style: const pw.TextStyle(fontSize: 9)),
              pw.Text(f.citation, style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700)),
            ]),
          ),
        if (supporting.isNotEmpty) ...[
          pw.SizedBox(height: 10),
          pw.Text('Supporting receipts', style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
          for (final e in supporting)
            pw.Text('• ${e.kind.name} captured ${e.capturedAt.toUtc().toIso8601String().substring(0, 16)}Z, expires ${e.data['expiresWall'] ?? 'n/a'}, meter ${e.data['meterNumber'] ?? 'n/a'}',
                style: const pw.TextStyle(fontSize: 9)),
        ],
      ],
    ));
    for (final e in supporting) {
      final path = e.imagePath;
      if (path == null || !File(path).existsSync()) continue;
      final bytes = await PhotoVault.instance.read(path); // photos are encrypted at rest; the exported PDF is plain by design
      if (bytes == null) continue;
      doc.addPage(pw.Page(
        pageFormat: PdfPageFormat.letter,
        build: (_) => pw.Column(children: [
          pw.Text('Receipt photo: ${e.id}', style: const pw.TextStyle(fontSize: 10)),
          pw.SizedBox(height: 8),
          pw.Expanded(child: pw.Center(child: pw.Image(pw.MemoryImage(bytes), fit: pw.BoxFit.contain))),
        ]),
      ));
    }
    return doc;
  }

  static Future<void> sharePacket({required TicketFields ticket, required AuditResult audit, required List<VaultEntry> supporting}) async {
    final dir = await getTemporaryDirectory();
    final doc = await buildPacket(ticket: ticket, audit: audit, supporting: supporting);
    final f = File('${dir.path}/dispute_${safeFileId(ticket.summonsNumber ?? '')}.pdf');
    await f.writeAsBytes(await doc.save(), flush: true);
    try {
      await Share.shareXFiles([XFile(f.path, mimeType: 'application/pdf')], subject: 'Parking summons dispute packet');
    } finally {
      await TempExports.deleteAfterShare(f); // plain copy of plates and photos: do not leave it in the cache
    }
  }

  static Future<void> shareCsv(List<VaultEntry> entries) async {
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/curbwatch_vault.csv');
    await f.writeAsString(vaultCsv(entries), flush: true);
    try {
      await Share.shareXFiles([XFile(f.path, mimeType: 'text/csv')], subject: 'CurbWatch vault export');
    } finally {
      await TempExports.deleteAfterShare(f);
    }
  }
}
