import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import '../../core/models/curb_models.dart';
import '../../core/ocr/ticket_defect_auditor.dart';

/// Builds a dispute packet (PDF) and a vault CSV, then hands them to the system share sheet.
class DisputeExporter {
  DisputeExporter._();

  static String _csv(String s) => '"${s.replaceAll('"', '""')}"';

  static String vaultCsv(List<VaultEntry> entries) {
    final b = StringBuffer('id,kind,captured_at_utc,plate,meter,expires_wall,amount_cents,resolved\n');
    for (final e in entries) {
      b.writeln([
        _csv(e.id),
        e.kind.name,
        e.capturedAt.toUtc().toIso8601String(),
        _csv('${e.data['plate'] ?? ''}'),
        _csv('${e.data['meterNumber'] ?? ''}'),
        _csv('${e.data['expiresWall'] ?? ''}'),
        '${e.data['amountCents'] ?? ''}',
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
        pw.Text('Generated ${DateTime.now().toIso8601String().substring(0, 10)} by Bronx CurbWatch. Not legal advice.', style: const pw.TextStyle(fontSize: 9)),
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
        pw.Text('Audit findings', style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold)),
        pw.SizedBox(height: 4),
        pw.Text(audit.recommendation, style: const pw.TextStyle(fontSize: 10)),
        pw.SizedBox(height: 6),
        for (final f in audit.findings)
          pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 6),
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              pw.Text('${f.point}. ${f.title}: ${switch (f.status) { DefectStatus.found => 'POTENTIAL DEFENSE', DefectStatus.clear => 'no issue', DefectStatus.unknown => 'unknown' }}',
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
      final bytes = File(path).readAsBytesSync();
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
    final f = File('${dir.path}/dispute_${ticket.summonsNumber ?? DateTime.now().millisecondsSinceEpoch}.pdf');
    await f.writeAsBytes(await doc.save(), flush: true);
    await Share.shareXFiles([XFile(f.path, mimeType: 'application/pdf')], subject: 'Parking summons dispute packet');
  }

  static Future<void> shareCsv(List<VaultEntry> entries) async {
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/curbwatch_vault.csv');
    await f.writeAsString(vaultCsv(entries), flush: true);
    await Share.shareXFiles([XFile(f.path, mimeType: 'text/csv')], subject: 'CurbWatch vault export');
  }
}
