import 'dart:convert';

import '../models/sr311.dart';
import 'local_curb_db.dart';
import '../diagnostics/crash_log.dart';

/// Saved 311 request numbers live in the existing `settings` table (one JSON list), so no schema migration is needed.
/// The repository only needs a string key/value store, which keeps it unit-testable without SQLite.
class Sr311Repository {
  Sr311Repository({required this.read, required this.write});
  final Future<String?> Function(String key) read;
  final Future<void> Function(String key, String value) write;

  static const key = 'sr311_saved';
  static const maxSaved = 50;

  Future<List<SavedServiceRequest>> all() async {
    final raw = await read(key);
    if (raw == null) return const [];
    try {
      final j = jsonDecode(raw);
      if (j is! List) return const [];
      return j.map(SavedServiceRequest.fromJson).whereType<SavedServiceRequest>().toList();
    } catch (e, st) {
      CrashLog.recordError('311 tracker list decode', e, st);
      return const [];
    }
  }

  /// Adds a request (newest first). Saving the same number again keeps its saved status. Returns false when [input] is not a plausible 311 number.
  Future<bool> save(String input, {String label = '', DateTime? now}) async {
    final n = Sr311Number.normalize(input);
    if (n == null) return false;
    final current = await all();
    final existing = current.where((s) => s.number == n).toList();
    final entry = existing.isEmpty ? SavedServiceRequest(number: n, savedAt: (now ?? DateTime.now()).toUtc(), label: label.trim()) : existing.first;
    await _write([entry, ...current.where((s) => s.number != n)].take(maxSaved).toList());
    return true;
  }

  Future<void> updateStatus(String number, ServiceRequestStatus s, {DateTime? now}) async {
    final current = await all();
    await _write([for (final e in current) e.number == number ? e.withStatus(s, (now ?? DateTime.now()).toUtc()) : e]);
  }

  Future<void> delete(String number) async => _write([for (final e in await all()) if (e.number != number) e]);

  Future<void> _write(List<SavedServiceRequest> l) => write(key, jsonEncode([for (final e in l) e.toJson()]));
}

extension Sr311Store on LocalCurbDb {
  Sr311Repository get sr311 => Sr311Repository(read: getSetting, write: setSetting);
}
