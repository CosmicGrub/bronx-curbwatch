import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart' show ZipFileEncoder;

import '../diagnostics/crash_log.dart';
import 'photo_vault.dart';
import 'privacy_source.dart';

/// Builds the "Export my data" file: one JSON document plus the (decrypted) photos, zipped.
///
/// The export is plain on purpose: it is the user's copy, handed to a share target they choose. Secrets are excluded:
/// the profile lock MAC and keystore secret are never read, the anonymous report token (`install_id`) is dropped, and
/// cached public data (overrides, closures, pack revision) is omitted because it is not the user's.
class DataExporter {
  DataExporter({required this.source, required this.photos, DateTime Function()? now}) : _now = now ?? DateTime.now;
  final PrivacySource source;
  final PhotoVault photos;
  final DateTime Function() _now;

  static const formatName = 'curbwatch-export';
  static const formatVersion = 1;
  static const jsonName = 'curbwatch_export.json';

  /// Exact setting keys that never leave the phone in an export.
  static const excludedSettingKeys = {'install_id', 'install_id_born', 'fieldtest_results_v1', 'fieldtest_device_v1', 'fieldtest_note_v1', 'vault_lock_enabled', 'seed_rev', 'overrides_json', 'closures_json', 'closures_at'};

  static final _secretLike = RegExp(r'(secret|token|password|passwd|mac|private|credential|api_?key)', caseSensitive: false);

  static bool isExportableSetting(String key) => !excludedSettingKeys.contains(key) && !_secretLike.hasMatch(key) && key != 'sr311_saved';

  static String _ext(Uint8List b) {
    if (b.length > 3 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E) return 'png';
    return 'jpg';
  }

  /// The export contents: the JSON map and the photos keyed by their zip path.
  Future<({Map<String, Object?> json, Map<String, Uint8List> photos})> build() async {
    final photoFiles = <String, Uint8List>{};
    final json = await _build((name, bytes) => photoFiles[name] = bytes);
    return (json: json, photos: photoFiles);
  }

  /// Zip-entry file name for a vault entry id: letters, digits, `-` and `_` only, so an odd id can never become a path
  /// (`../x`) inside the archive, and unique even when two ids sanitise to the same text.
  static String photoEntryName(String id, String ext, Set<String> used) {
    final base = id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    var name = 'photos/${base.isEmpty ? 'photo' : base}.$ext';
    for (var i = 2; used.contains(name); i++) {
      name = 'photos/${base.isEmpty ? 'photo' : base}_$i.$ext';
    }
    used.add(name);
    return name;
  }

  /// Collects the JSON and hands each photo to [onPhoto] as soon as it is decrypted, so the caller can write it out and let
  /// it go (a vault with hundreds of photos must not be held in memory all at once).
  Future<Map<String, Object?>> _build(void Function(String name, Uint8List bytes) onPhoto) async {
    final entries = await source.vault();
    final sessions = await source.sessions();
    final settings = await source.settings();
    final profile = await source.vehicleProfile();
    final steps = await source.stepsByDay();

    final usedNames = <String>{};
    final vault = <Map<String, Object?>>[];
    final disputes = <Map<String, Object?>>[];
    for (final e in entries) {
      String? photoName;
      final p = e.imagePath;
      if (p != null) {
        final bytes = await photos.read(p);
        if (bytes != null) {
          photoName = photoEntryName(e.id, _ext(bytes), usedNames);
          onPhoto(photoName, bytes);
        }
      }
      vault.add({
        'id': e.id,
        'kind': e.kind.name,
        'capturedAt': e.capturedAt.toUtc().toIso8601String(),
        'rawText': e.rawText,
        'data': e.data,
        'resolved': e.resolved,
        'photo': photoName,
      });
      final d = e.data['dispute'];
      if (d != null) {
        final t = e.data['ticket'];
        disputes.add({'vaultId': e.id, 'summonsNumber': t is Map ? t['summonsNumber'] : null, 'dispute': d});
      }
    }

    Object? sr311;
    final rawSr = settings[ 'sr311_saved'];
    if (rawSr != null) {
      try {
        sr311 = jsonDecode(rawSr);
      } on FormatException { /* silent-ok: unparseable optional input falls back to the default */
        sr311 = rawSr; // keep the raw text rather than lose the user's saved request numbers
      }
    }

    final json = <String, Object?>{
      'format': formatName,
      'version': formatVersion,
      'exportedAt': _now().toUtc().toIso8601String(),
      'notes': [
        'This file is your own copy of what Bronx CurbWatch stores on your phone.',
        'It contains license plates, locations and photos. Share it only with people you trust.',
        'Secrets (profile lock, anonymous report token) and cached public data are not included.',
      ],
      'vehicleProfile': profile,
      'stepsPerDay': steps,
      'vault': vault,
      'disputes': disputes,
      'serviceRequests311': sr311 ?? const <Object>[],
      'parkingHistory': [
        for (final s in sessions)
          {
            'id': s.id,
            'segmentId': s.segmentId,
            'lat': s.lat,
            'lng': s.lng,
            'startedAt': s.startedAt.toUtc().toIso8601String(),
            'endedAt': s.endedAt?.toUtc().toIso8601String(),
            'source': s.source.name,
            'plate': s.plate,
            'paidUntil': s.paidUntil?.toUtc().toIso8601String(),
          },
      ],
      'settings': {for (final k in (settings.keys.where(isExportableSetting).toList()..sort())) k: settings[k]},
    };
    return json;
  }

  /// Zip bytes of [build].
  Future<List<int>> zipBytes() async {
    final b = await build();
    final zip = Archive();
    final jsonBytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(b.json));
    zip.addFile(ArchiveFile(jsonName, jsonBytes.length, jsonBytes));
    for (final e in b.photos.entries) {
      zip.addFile(ArchiveFile(e.key, e.value.length, e.value));
    }
    return ZipEncoder().encode(zip);
  }

  /// Writes `curbwatch_export_<utc timestamp>.zip` into [dir] and returns it.
  Future<File> writeZip(Directory dir) async {
    final stamp = _now().toUtc().toIso8601String().replaceAll(RegExp(r'[^0-9]'), '').substring(0, 14);
    final f = File('${dir.path}/curbwatch_export_$stamp.zip');
    // Streamed: each photo is written to the file as it is decrypted. On any failure the partial zip is removed.
    final enc = ZipFileEncoder();
    enc.create(f.path);
    try {
      final json = await _build((name, bytes) => enc.addArchiveFile(ArchiveFile.noCompress(name, bytes.length, bytes)));
      final jsonBytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(json));
      enc.addArchiveFile(ArchiveFile(jsonName, jsonBytes.length, jsonBytes));
      await enc.close();
    } catch (_) {
      try {
        await enc.close();
      } catch (e, st) {
        CrashLog.recordError('export zip close', e, st);
      }
      try {
        if (f.existsSync()) f.deleteSync();
      } catch (e, st) {
        CrashLog.recordError('export zip cleanup', e, st);
      }
      rethrow;
    }
    return f;
  }
}
