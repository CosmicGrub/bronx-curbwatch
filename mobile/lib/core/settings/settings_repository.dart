import 'dart:convert';

import 'app_settings.dart';

/// Minimal key/value surface of the existing `settings` table (`LocalCurbDb.getSetting` / `setSetting`).
abstract class SettingsStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
}

/// Adapter over closures so this file never imports sqflite (keeps it unit-testable and web-safe).
class FnSettingsStore implements SettingsStore {
  FnSettingsStore({required Future<String?> Function(String) read, required Future<void> Function(String, String) write})
      : _read = read,
        _write = write;
  final Future<String?> Function(String) _read;
  final Future<void> Function(String, String) _write;
  @override
  Future<String?> read(String key) => _read(key);
  @override
  Future<void> write(String key, String value) => _write(key, value);
}

class SettingsLoad {
  const SettingsLoad(this.parse, this.migratedVersion);
  final SettingsParse parse;

  /// The schema version that was stored (0 when nothing was stored yet).
  final int migratedVersion;
}

/// Persists [AppSettings] as namespaced rows `s1.<field>` holding a JSON value each, plus `s1.v` (schema version).
/// Migration-safe by construction: unknown rows are never read, missing rows default, corrupt rows fall back.
class SettingsRepository {
  SettingsRepository(this.store);
  final SettingsStore store;

  static const versionKey = '${kSettingsKeyPrefix}v';

  Future<SettingsLoad> load() async {
    final raw = <String, Object?>{};
    final problems = <String>[];
    var version = 0;
    try {
      version = int.tryParse(await store.read(versionKey) ?? '') ?? 0;
    } catch (e) {
      problems.add('version: unreadable (${e.runtimeType})');
    }
    for (final f in AppSettings.allFields) {
      String? text;
      try {
        text = await store.read('$kSettingsKeyPrefix$f');
      } catch (e) {
        problems.add('$f: unreadable (${e.runtimeType})');
        continue;
      }
      if (text == null) continue; // missing key: default
      try {
        raw[f] = jsonDecode(text);
      } on FormatException { /* silent-ok: unparseable optional input falls back to the default */
        problems.add('$f: stored value is not valid JSON');
      }
    }
    final p = AppSettings.parse(raw);
    return SettingsLoad(SettingsParse(p.settings, [...problems, ...p.problems], p.ignoredKeys), version);
  }

  /// Writes the given fields (all fields when [only] is null) and stamps the schema version.
  Future<void> save(AppSettings s, {Iterable<String>? only}) async {
    final json = s.toJson();
    for (final f in only ?? json.keys) {
      if (!json.containsKey(f)) continue;
      await store.write('$kSettingsKeyPrefix$f', jsonEncode(json[f]));
    }
    await store.write(versionKey, '$kSettingsSchemaVersion');
  }
}
