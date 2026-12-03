import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../diagnostics/crash_log.dart';
import 'app_settings.dart';
import 'settings_repository.dart';

/// Result of importing a settings file.
class ImportReport {
  const ImportReport({required this.ok, required this.message, this.applied = 0, this.ignored = const [], this.repaired = const []});
  final bool ok;
  final String message;
  final int applied;
  final List<String> ignored;
  final List<String> repaired;
}

/// Live settings: widgets and services listen, changes apply immediately (no restart) and are persisted in order.
class SettingsController extends ChangeNotifier {
  SettingsController({required SettingsStore store, void Function(String message)? logProblem})
      : _repo = SettingsRepository(store),
        _log = logProblem ?? _crashLog;

  final SettingsRepository _repo;
  final void Function(String) _log;
  AppSettings _value = AppSettings.defaults;
  Future<void> _chain = Future.value();
  bool _disposed = false;

  static void _crashLog(String m) => unawaited(CrashLog.record('settings', m, null));

  AppSettings get value => _value;

  /// Completes when every queued write has finished (tests and "export" use it).
  Future<void> flush() => _chain;

  Future<void> load() async {
    try {
      final r = await _repo.load();
      for (final p in r.parse.problems) {
        _log('repaired stored setting, $p'); // field name and reason only, never the stored value
      }
      _value = r.parse.settings;
      // Never stamp an older version over rows written by a NEWER app (downgrade then upgrade must not skip a migration).
      if (r.migratedVersion < kSettingsSchemaVersion) _enqueue(() => _repo.save(_value)); // stamp / fill in missing rows
    } catch (e) {
      _log('could not load settings, using defaults (${e.runtimeType})');
      _value = AppSettings.defaults;
    }
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void _enqueue(Future<void> Function() job) {
    _chain = _chain.then((_) async {
      try {
        await job();
      } catch (e, st) {
        _log('could not save settings (${e.runtimeType})');
        CrashLog.recordError('settings save', e, st);
      }
    });
  }

  /// Applies [change] to the current value, clamps, notifies listeners now and saves the changed fields.
  Future<void> update(AppSettings Function(AppSettings) change) {
    final before = _value;
    final after = change(before).clamped();
    final changed = after.changedFrom(before);
    if (changed.isEmpty) return flush();
    _value = after;
    _enqueue(() => _repo.save(after, only: changed));
    _notify();
    return flush();
  }

  Future<void> resetSection(SettingsSection s) => update((v) => v.resetFields(AppSettings.fieldsBySection[s] ?? const []));

  Future<void> resetAll() => update((v) => AppSettings.defaults);

  /// After "Delete all my data" the table is already empty: just drop the in-memory copy.
  void resetInMemory() {
    _value = AppSettings.defaults;
    _notify();
  }

  // ---- export / import (settings only: never plates, photos, tickets, locations or secrets) ----
  static const exportApp = 'bronx-curbwatch-settings';

  String exportJson() => const JsonEncoder.withIndent('  ').convert({
        'app': exportApp,
        'version': kSettingsSchemaVersion,
        'settings': _value.toJson(),
      });

  /// Largest settings file accepted (a real export is about 1 KB).
  static const int maxImportChars = 32 * 1024;

  Future<ImportReport> importJson(String text) async {
    if (text.length > maxImportChars) {
      return const ImportReport(ok: false, message: 'That file is far too big to be a settings export. Nothing was changed.');
    }
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException { /* silent-ok: unparseable optional input falls back to the default */
      return const ImportReport(ok: false, message: 'That is not a settings file (could not read it). Nothing was changed.');
    }
    if (decoded is! Map || decoded['app'] != exportApp || decoded['settings'] is! Map) {
      return const ImportReport(ok: false, message: 'That file is not a CurbWatch settings export. Nothing was changed.');
    }
    final v = decoded['version'];
    if (v is! int || v > kSettingsSchemaVersion) {
      return const ImportReport(ok: false, message: 'That file was made by a newer version of the app. Nothing was changed.');
    }
    final raw = <String, Object?>{for (final e in (decoded['settings'] as Map).entries) '${e.key}': e.value};
    // Missing keys keep the CURRENT value, so a partial file only changes what it mentions.
    // Importing may never SILENCE critical alerts: that opt-out must be switched on by hand in Settings.
    final blockedSilence = raw['quietAppliesToCritical'] == true && !_value.quietAppliesToCritical;
    if (blockedSilence) raw['quietAppliesToCritical'] = false;
    final p = AppSettings.parse(raw, base: _value);
    if (blockedSilence) p.problems.add('quietAppliesToCritical: must be switched on by hand, not imported');
    final known = raw.keys.where(AppSettings.allFields.contains).length;
    await update((_) => p.settings);
    for (final x in p.problems) {
      _log('import repaired $x');
    }
    return ImportReport(
      ok: true,
      applied: known,
      ignored: p.ignoredKeys,
      repaired: p.problems,
      message: 'Imported $known setting${known == 1 ? '' : 's'}.'
          '${p.ignoredKeys.isEmpty ? '' : ' Ignored ${p.ignoredKeys.length} unknown.'}'
          '${p.problems.isEmpty ? '' : ' Adjusted ${p.problems.length} invalid value${p.problems.length == 1 ? '' : 's'}.'}',
    );
  }
}
