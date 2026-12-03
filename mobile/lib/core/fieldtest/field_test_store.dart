import 'dart:convert';

import '../diagnostics/crash_log.dart';
import 'field_test_model.dart';

/// Where results live: the app's own settings table (wiped by "Delete all my data", excluded from the data export).
abstract class FieldKv {
  Future<String?> get(String key);
  Future<void> set(String key, String value);
}

class FieldTestStore {
  FieldTestStore(this._kv, {DateTime Function()? now}) : _now = now ?? DateTime.now;
  final FieldKv _kv;
  final DateTime Function() _now;

  static const resultsKey = 'fieldtest_results_v1';
  static const deviceKey = 'fieldtest_device_v1';
  static const noteKey = 'fieldtest_note_v1';

  Future<Map<String, FieldResult>> load() async {
    try {
      final raw = await _kv.get(resultsKey);
      if (raw == null || raw.isEmpty) return {};
      final j = jsonDecode(raw);
      if (j is! Map) return {};
      final out = <String, FieldResult>{};
      for (final e in j.entries) {
        final r = FieldResult.fromJson(e.value);
        if (r != null) out['${e.key}'] = r;
      }
      return out;
    } catch (e, st) {
      CrashLog.recordError('field test load', e, st); // damaged results are dropped, never fatal
      return {};
    }
  }

  Future<void> _save(Map<String, FieldResult> all) => _kv.set(resultsKey, jsonEncode({for (final e in all.entries) e.key: e.value.toJson()}));

  Future<Map<String, FieldResult>> put(String id, CheckStatus status, {String note = '', Map<String, Object?> data = const {}}) async {
    final all = await load();
    all[id] = FieldResult(status: status, note: FieldResult.cleanNote(note), data: data, at: _now().toUtc());
    await _save(all);
    return all;
  }

  Future<void> clear() async {
    await _kv.set(resultsKey, '{}');
  }

  Future<String> device() async => await _kv.get(deviceKey) ?? '';
  Future<void> setDevice(String s) => _kv.set(deviceKey, FieldResult.cleanNote(s));
  Future<String> testerNote() async => await _kv.get(noteKey) ?? '';
  Future<void> setTesterNote(String s) => _kv.set(noteKey, FieldResult.cleanNote(s));
}
