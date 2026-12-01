import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';

import '../engine/rule_evaluator.dart';
import '../models/curb_models.dart';
import 'sign_text_parser.dart';
import 'ticket_defect_auditor.dart';

class OcrResult {
  const OcrResult({required this.text, required this.preprocessMs, required this.recognizeMs, required this.binarized, required this.contrast});
  final String text;
  final int preprocessMs;
  final int recognizeMs;
  final bool binarized;
  final double contrast;
  int get totalMs => preprocessMs + recognizeMs;
}

/// Result of [preprocessForOcr] (pure image work, runs in a background isolate).
class PreprocessedImage {
  const PreprocessedImage(this.pngBytes, this.contrast, this.binarized);
  final Uint8List pngBytes;
  final double contrast;
  final bool binarized;
}

/// Down-scales to <= 1600 px, converts to grayscale, measures contrast and, for low-contrast thermal paper,
/// applies adaptive (local-mean) binarisation via an integral image: O(pixels), no per-pixel window loops.
PreprocessedImage preprocessForOcr(Uint8List bytes) {
  var im = img.decodeImage(bytes);
  if (im == null) throw const FormatException('Unsupported image');
  im = img.bakeOrientation(im);
  const maxDim = 1600;
  if (im.width > maxDim || im.height > maxDim) {
    im = im.width >= im.height ? img.copyResize(im, width: maxDim) : img.copyResize(im, height: maxDim);
  }
  final w = im.width, h = im.height;
  final gray = Uint8List(w * h);
  var sum = 0.0, sumSq = 0.0;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final p = im.getPixel(x, y);
      final v = (0.299 * p.r + 0.587 * p.g + 0.114 * p.b).round().clamp(0, 255);
      gray[y * w + x] = v;
      sum += v;
      sumSq += v * v;
    }
  }
  final n = w * h;
  final mean = sum / n;
  final contrast = (sumSq / n - mean * mean).clamp(0, double.infinity).toDouble();
  final sd = contrast <= 0 ? 0.0 : _sqrt(contrast);

  final binarize = sd < 48; // faded thermal receipts have a narrow luminance spread
  final out = img.Image(width: w, height: h);
  if (binarize) {
    final integral = Int64List((w + 1) * (h + 1));
    for (var y = 1; y <= h; y++) {
      var row = 0;
      for (var x = 1; x <= w; x++) {
        row += gray[(y - 1) * w + (x - 1)];
        integral[y * (w + 1) + x] = integral[(y - 1) * (w + 1) + x] + row;
      }
    }
    final r = (w / 24).round().clamp(8, 40);
    for (var y = 0; y < h; y++) {
      final y0 = (y - r).clamp(0, h - 1), y1 = (y + r).clamp(0, h - 1);
      for (var x = 0; x < w; x++) {
        final x0 = (x - r).clamp(0, w - 1), x1 = (x + r).clamp(0, w - 1);
        final area = (x1 - x0 + 1) * (y1 - y0 + 1);
        final s = integral[(y1 + 1) * (w + 1) + (x1 + 1)] - integral[y0 * (w + 1) + (x1 + 1)] - integral[(y1 + 1) * (w + 1) + x0] + integral[y0 * (w + 1) + x0];
        final v = gray[y * w + x] < (s / area) * 0.9 ? 0 : 255;
        out.setPixelRgb(x, y, v, v, v);
      }
    }
  } else {
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final v = gray[y * w + x];
        out.setPixelRgb(x, y, v, v, v);
      }
    }
  }
  return PreprocessedImage(Uint8List.fromList(img.encodePng(out, level: 1)), sd, binarize);
}

double _sqrt(double v) {
  var x = v;
  for (var i = 0; i < 20; i++) {
    x = 0.5 * (x + v / x);
  }
  return x;
}

PreprocessedImage _preprocessEntry(Uint8List b) => preprocessForOcr(b);

/// On-device text extraction (ML Kit, Latin script). Nothing is uploaded.
class ReceiptOcrService {
  ReceiptOcrService() : _recognizer = TextRecognizer(script: TextRecognitionScript.latin);
  final TextRecognizer _recognizer;

  Future<OcrResult> recognizeFile(String path) async {
    final sw = Stopwatch()..start();
    final bytes = await File(path).readAsBytes();
    final pre = await compute(_preprocessEntry, bytes);
    final tmp = File('${(await getTemporaryDirectory()).path}/ocr_${DateTime.now().microsecondsSinceEpoch}.png');
    await tmp.writeAsBytes(pre.pngBytes, flush: true);
    final preMs = sw.elapsedMilliseconds;
    sw.reset();
    var text = (await _recognizer.processImage(InputImage.fromFilePath(tmp.path))).text;
    var used = pre.binarized;
    if (pre.binarized && _digitCount(text) < 6) {
      // binarisation can wreck a decent photo: retry on the original file
      final alt = (await _recognizer.processImage(InputImage.fromFilePath(path))).text;
      if (_digitCount(alt) > _digitCount(text)) {
        text = alt;
        used = false;
      }
    }
    final recMs = sw.elapsedMilliseconds;
    // silent-ok: temp-file cleanup; the OS purges the cache directory anyway.
    unawaited(tmp.delete().catchError((_) => tmp));
    return OcrResult(text: text, preprocessMs: preMs, recognizeMs: recMs, binarized: used, contrast: pre.contrast);
  }

  static int _digitCount(String s) => RegExp(r'\d').allMatches(s).length;

  Future<void> dispose() => _recognizer.close();
}

void unawaited(Future<void> f) {}

// ---------------------------------------------------------------------------------------------
// Parsing
// ---------------------------------------------------------------------------------------------

enum DocKind { muniMeter, parkNyc, paperSign, summons, unknown }

class TempSignOverride {
  const TempSignOverride({required this.sign, required this.validFrom, required this.validTo});
  final ParsedSign sign;
  final DateTime? validFrom; // wall clock
  final DateTime? validTo;
}

class ParsedDocument {
  const ParsedDocument({
    required this.kind,
    required this.rawText,
    this.plate,
    this.plateState,
    this.meterNumber,
    this.zone,
    this.amountCents,
    this.startedWall,
    this.expiresWall,
    this.durationMin,
    this.tempSign,
    this.ticket,
    this.confidence = 0,
  });

  final DocKind kind;
  final String rawText;
  final String? plate;
  final String? plateState;
  final String? meterNumber;
  final String? zone;
  final int? amountCents;
  final DateTime? startedWall;
  final DateTime? expiresWall;
  final int? durationMin;
  final TempSignOverride? tempSign;
  final TicketFields? ticket;
  final double confidence;

  bool get isReceipt => kind == DocKind.muniMeter || kind == DocKind.parkNyc;

  Map<String, Object?> toJson() => {
        'kind': kind.name,
        'plate': plate,
        'plateState': plateState,
        'meterNumber': meterNumber,
        'zone': zone,
        'amountCents': amountCents,
        'startedWall': startedWall?.toIso8601String(),
        'expiresWall': expiresWall?.toIso8601String(),
        'durationMin': durationMin,
        'confidence': confidence,
        if (ticket != null) 'ticket': ticket!.toJson(),
        if (tempSign != null)
          'tempSign': {
            'category': tempSign!.sign.category.dbName,
            'daysMask': tempSign!.sign.daysMask,
            'startMin': tempSign!.sign.startMin,
            'endMin': tempSign!.sign.endMin,
            'validFrom': tempSign!.validFrom?.toIso8601String(),
            'validTo': tempSign!.validTo?.toIso8601String(),
          },
      };
}

class DocumentParser {
  DocumentParser._();

  static final _timeRe = RegExp(r'(\d{1,2})[:.](\d{2})\s*([AP])\.?M?\.?', caseSensitive: false);
  static final _dateRe = RegExp(r'\b(\d{1,2})/(\d{1,2})/(\d{2,4})\b');

  static DocKind classify(String t) {
    final u = t.toUpperCase();
    if (RegExp(r'SUMMONS|NOTICE OF VIOLATION|PARKING VIOLATION|VIOLATION CODE').hasMatch(u)) return DocKind.summons;
    if (u.contains('PARKNYC') || RegExp(r'PARKING SESSION|SESSION (ENDS|ID)').hasMatch(u)) return DocKind.parkNyc;
    if (RegExp(r'NO (PARKING|STANDING|STOPPING)').hasMatch(u) &&
        RegExp(r'TEMPORARY|POLICE|PERMIT|FILM|CONSTRUCTION|\d{1,2}/\d{1,2}|JAN|FEB|MAR|APR|MAY|JUN|JUL|AUG|SEP|OCT|NOV|DEC').hasMatch(u) &&
        !RegExp(r'EXPIRES|RECEIPT').hasMatch(u)) {
      return DocKind.paperSign;
    }
    if (RegExp(r'RECEIPT|METER|EXPIRES|PAY STATION|MUNI').hasMatch(u)) return DocKind.muniMeter;
    return DocKind.unknown;
  }

  static DateTime? _combine(DateTime date, RegExpMatch t) {
    var h = int.parse(t.group(1)!) % 12;
    if (t.group(3)!.toUpperCase() == 'P') h += 12;
    return DateTime.utc(date.year, date.month, date.day, h, int.parse(t.group(2)!));
  }

  static ParsedDocument parse(String text, DateTime capturedWall) {
    final u = text.toUpperCase().replaceAll('\r', '');
    final kind = classify(u);
    if (kind == DocKind.summons) {
      final t = TicketParser.parse(text, capturedWall);
      return ParsedDocument(kind: kind, rawText: text, plate: t.plate, plateState: t.plateState, ticket: t, confidence: t.confidence);
    }
    if (kind == DocKind.paperSign) {
      final s = SignTextParser.parse(u, capturedWall);
      TempSignOverride? o;
      if (s != null) {
        final from = s.dates.isEmpty ? null : s.dates.reduce((a, b) => a.isBefore(b) ? a : b).add(Duration(minutes: s.startMin));
        final toDay = s.dates.isEmpty ? null : s.dates.reduce((a, b) => a.isAfter(b) ? a : b);
        final to = toDay?.add(Duration(minutes: s.endMin));
        o = TempSignOverride(sign: s, validFrom: from, validTo: to);
      }
      return ParsedDocument(kind: kind, rawText: text, tempSign: o, confidence: o == null ? 0.2 : (o.validFrom != null ? 0.85 : 0.6));
    }

    final plate = RegExp(r'PLATE\s*(?:NO\.?|NUMBER|#)?[:\s#-]*([A-Z0-9]{2,8})\b').firstMatch(u)?.group(1);
    final state = RegExp(r'\b(?:STATE|ST)[:\s]+([A-Z]{2})\b').firstMatch(u)?.group(1);
    final meter = RegExp(r'(?:METER|PAY\s*STATION|STATION|POLE|SPACE)\s*(?:NO\.?|NUMBER|ID|#)?[:\s#-]*([0-9][0-9A-Z-]{2,9})').firstMatch(u)?.group(1);
    final zone = RegExp(r'ZONE\s*(?:NO\.?|#)?\s*[:\s]*(\d{3,6})').firstMatch(u)?.group(1);
    final amt = RegExp(r'(?:AMOUNT|TOTAL|PAID|FEE|CHARGE)[^\d$\n]{0,14}\$?\s*(\d{1,3}\.\d{2})').firstMatch(u)?.group(1) ??
        RegExp(r'\$\s*(\d{1,3}\.\d{2})').firstMatch(u)?.group(1);
    final cents = amt == null ? null : (double.parse(amt) * 100).round();

    var date = capturedWall;
    final d = _dateRe.firstMatch(u);
    if (d != null) {
      var y = int.parse(d.group(3)!);
      if (y < 100) y += 2000;
      final mo = int.parse(d.group(1)!), dd = int.parse(d.group(2)!);
      if (mo >= 1 && mo <= 12 && dd >= 1 && dd <= 31) date = DateTime.utc(y, mo, dd);
    }

    DateTime? expires;
    final ex = RegExp(r'(?:EXPIRES?|EXPIRATION|VALID\s*(?:UNTIL|THRU)|ENDS?|END\s*TIME|GOOD\s*(?:UNTIL|THRU))[^\d\n]{0,12}(\d{1,2}[:.]\d{2}\s*[AP]\.?M?\.?)', caseSensitive: false).firstMatch(u);
    if (ex != null) {
      final tm = _timeRe.firstMatch(ex.group(1)!);
      if (tm != null) expires = _combine(date, tm);
    }
    DateTime? started;
    final st = RegExp(r'(?:PURCHASED?|ISSUED?|START(?:ED|S)?|TIME|PAID\s*AT)[^\d\n]{0,12}(\d{1,2}[:.]\d{2}\s*[AP]\.?M?\.?)', caseSensitive: false).firstMatch(u);
    if (st != null) {
      final tm = _timeRe.firstMatch(st.group(1)!);
      if (tm != null) started = _combine(date, tm);
    }
    if (started != null && expires != null && !expires.isAfter(started)) expires = expires.add(const Duration(days: 1));
    int? dur;
    final dm = RegExp(r'(\d{1,3})\s*(MIN(?:UTE)?S?|H(?:OU)?RS?)\b').firstMatch(u);
    if (dm != null) dur = int.parse(dm.group(1)!) * (dm.group(2)!.startsWith('H') ? 60 : 1);
    if (dur == null && started != null && expires != null) dur = expires.difference(started).inMinutes;

    var score = 0.0;
    if (expires != null) score += 0.4;
    if (plate != null || meter != null || zone != null) score += 0.25;
    if (cents != null) score += 0.15;
    if (started != null) score += 0.1;
    if (kind != DocKind.unknown) score += 0.1;
    return ParsedDocument(
      kind: kind == DocKind.unknown && expires != null ? DocKind.muniMeter : kind,
      rawText: text,
      plate: plate,
      plateState: state,
      meterNumber: meter,
      zone: zone,
      amountCents: cents,
      startedWall: started,
      expiresWall: expires,
      durationMin: dur,
      confidence: score.clamp(0.0, 1.0),
    );
  }

  /// Convenience for the vault: turn a parsed temporary sign into engine rules for a segment.
  static List<SignRule> signToRules(ParsedDocument d, String segmentId) {
    final s = d.tempSign?.sign;
    if (s == null) return const [];
    return [
      SignRule(
        ruleId: 'tmp-${DateTime.now().microsecondsSinceEpoch}',
        segmentId: segmentId,
        category: s.category,
        daysMask: s.daysMask,
        startMin: s.startMin,
        endMin: s.endMin,
        maxStayMin: s.maxStayMin,
        isPaid: false,
        schoolDaysOnly: false,
        permitExempt: const {},
        rawText: '${Citations.tempSign}: ${d.rawText.replaceAll('\n', ' ')}',
      ),
    ];
  }
}
