import '../diagnostics/safe_error.dart';

/// Field Test suite: guided on-device checks for everything the unit tests cannot prove. Results stay on the phone until
/// the tester chooses to share the report file. Nothing here is uploaded.
enum CheckKind { auto, manual }

enum CheckStatus { pending, pass, fail, skip, info }

/// One thing to verify on a real device. [steps] is what the tester does, [expect] what they should see. An `auto` check
/// has a probe (see field_test_probes.dart) that measures the answer itself.
class FieldCheck {
  const FieldCheck({
    required this.id,
    required this.group,
    required this.title,
    required this.kind,
    this.steps = const [],
    this.expect = '',
    this.needs,
    this.safety,
    this.addedIn = '0.11.0',
  });
  final String id;
  final String group;
  final String title;
  final CheckKind kind;
  final List<String> steps;
  final String expect;

  /// Hardware or state the check needs (for example "Fold 5 inner screen").
  final String? needs;

  /// A safety rule shown in bold on the card (Android Auto: parked or with a passenger only).
  final String? safety;
  final String addedIn;
}

/// Probe output keys that must never appear in a report: they identify a person, a car or a place.
const Set<String> kForbiddenReportKeys = {
  'lat', 'lng', 'latitude', 'longitude', 'plate', 'address', 'street', 'install_id', 'installid', 'token', 'key', 'secret',
  'password', 'phone', 'email', 'name', 'segment_id', 'segmentid', 'position', 'location', 'vin',
};

class FieldResult {
  FieldResult({required this.status, this.note = '', Map<String, Object?> data = const {}, required this.at}) : data = FieldData.sanitize(data);
  final CheckStatus status;
  final String note;
  final Map<String, Object?> data;
  final DateTime at;

  static const maxNote = 300;

  /// Free text from the tester: URLs and query strings scrubbed, cut to [maxNote].
  static String cleanNote(String s) {
    final t = scrubSensitive(s.trim());
    return t.length <= maxNote ? t : t.substring(0, maxNote);
  }

  Map<String, Object?> toJson() => {'status': status.name, if (note.isNotEmpty) 'note': note, if (data.isNotEmpty) 'data': data, 'at': at.toUtc().toIso8601String()};

  static FieldResult? fromJson(Object? j) {
    if (j is! Map) return null;
    final s = CheckStatus.values.where((e) => e.name == j['status']).firstOrNull;
    final at = DateTime.tryParse('${j['at']}');
    if (s == null || at == null) return null;
    final d = j['data'];
    return FieldResult(status: s, note: cleanNote('${j['note'] ?? ''}'), data: d is Map ? {for (final e in d.entries) '${e.key}': e.value as Object?} : const {}, at: at.toUtc());
  }
}

/// Allow-list for probe data: numbers, booleans and short scrubbed strings only, under keys that name no person or place.
class FieldData {
  FieldData._();
  static const maxString = 80;
  static const maxKeys = 24;

  static Map<String, Object?> sanitize(Map<String, Object?> raw) {
    final out = <String, Object?>{};
    for (final e in raw.entries) {
      if (out.length >= maxKeys) break;
      final k = e.key.toLowerCase();
      if (kForbiddenReportKeys.contains(k) || kForbiddenReportKeys.any((f) => k.contains(f) && f.length > 4)) continue;
      final v = e.value;
      if (v == null || v is bool) {
        out[e.key] = v;
      } else if (v is num) {
        if (v.isFinite) out[e.key] = v is double ? double.parse(v.toStringAsFixed(2)) : v;
      } else if (v is String) {
        final t = scrubSensitive(v);
        out[e.key] = t.length <= maxString ? t : t.substring(0, maxString);
      }
    }
    return out;
  }
}

class FieldReport {
  FieldReport._();
  static const schema = 'curbwatch.fieldtest.v1';

  /// The shareable report. [device] is the label the tester chose; [osVersion] comes from the platform. No coordinates,
  /// plates, addresses, ids or tokens (the data allow-list enforces this).
  static Map<String, Object?> build({
    required String appVersion,
    required String appBuild,
    required String device,
    required String osVersion,
    required List<FieldCheck> checks,
    required Map<String, FieldResult> results,
    required DateTime now,
    String testerNote = '',
  }) {
    final counts = {for (final s in CheckStatus.values) s.name: 0};
    final rows = <Map<String, Object?>>[];
    for (final c in checks) {
      final r = results[c.id];
      final s = r?.status ?? CheckStatus.pending;
      counts[s.name] = counts[s.name]! + 1;
      rows.add({'id': c.id, 'title': c.title, 'kind': c.kind.name, 'status': s.name, if (r != null) ...r.toJson()..remove('status')});
    }
    final t = DateTime.utc(now.year, now.month, now.day, now.hour, now.minute);
    return {
      'schema': schema,
      'generatedAt': t.toIso8601String(),
      'app': {'version': appVersion, 'build': appBuild},
      'device': {'label': FieldResult.cleanNote(device), 'os': FieldData.sanitize({'os': osVersion})['os']},
      if (testerNote.trim().isNotEmpty) 'testerNote': FieldResult.cleanNote(testerNote),
      'summary': counts,
      'results': rows,
    };
  }
}
