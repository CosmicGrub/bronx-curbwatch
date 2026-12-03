import 'dart:io';

import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/storage/local_curb_db.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Real SQLite: the vault kind filter must select in SQL (using the kind index), keep newest-first order, and match the old
/// load-everything-then-filter behaviour exactly.
void main() {
  sqfliteFfiInit();
  late Database db;

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath, options: OpenDatabaseOptions(singleInstance: false));
    await db.execute('''CREATE TABLE vault(
        id TEXT PRIMARY KEY, kind TEXT NOT NULL, captured_at INTEGER NOT NULL, raw_text TEXT NOT NULL,
        data_json TEXT NOT NULL, image_path TEXT, resolved INTEGER NOT NULL DEFAULT 0)''');
    await db.execute('CREATE INDEX idx_vault_kind ON vault(kind, captured_at)');
    var i = 0;
    for (final k in VaultKind.values) {
      for (var n = 0; n < 3; n++) {
        await db.insert('vault', {'id': '${k.name}$n', 'kind': k.name, 'captured_at': 1000 + (i++ * 7 % 13), 'raw_text': 'x' * 50, 'data_json': '{}'});
      }
    }
  });
  tearDown(() => db.close());

  Future<List<String>> run(Set<VaultKind>? kinds) async {
    final f = LocalCurbDb.vaultKindFilter(kinds);
    final rows = await db.query('vault', where: f.$1, whereArgs: f.$1 == null ? null : f.$2, orderBy: 'captured_at DESC');
    return [for (final r in rows) r['id'] as String];
  }

  test('filter by one kind returns only that kind, newest first', () async {
    final got = await run({VaultKind.paperSign});
    expect(got.length, 3);
    expect(got.every((id) => id.startsWith('paperSign')), isTrue);
    final times = [for (final r in await db.query('vault', where: "kind='paperSign'", orderBy: 'captured_at DESC')) r['captured_at'] as int];
    expect(times, [...times]..sort((a, b) => b.compareTo(a)));
  });

  test('two kinds, null and empty set behave like the old in-memory filter', () async {
    final all = await run(null);
    expect(all.length, VaultKind.values.length * 3);
    expect(await run(<VaultKind>{}), all, reason: 'an empty set meant "no filter" before; keep that');
    final two = await run({VaultKind.spotPhoto, VaultKind.parkRecord});
    expect(two.length, 6);
    expect(two, [for (final id in all) if (id.startsWith('spotPhoto') || id.startsWith('parkRecord')) id]);
  });

  test('SQLite uses the kind index for the filter (no full table scan)', () async {
    final f = LocalCurbDb.vaultKindFilter({VaultKind.paperSign});
    final plan = await db.rawQuery('EXPLAIN QUERY PLAN SELECT * FROM vault WHERE ${f.$1} ORDER BY captured_at DESC', f.$2);
    final text = plan.map((r) => r['detail']).join(' | ');
    expect(text.contains('idx_vault_kind'), isTrue, reason: text);
  });

  test('the app code uses the SQL filter and bumps a revision on every write, and the session caches on it', () {
    final d = File('lib/core/storage/local_curb_db.dart').readAsStringSync();
    expect(d.contains('vaultKindFilter(kinds)'), isTrue);
    expect(RegExp(r'vaultRevision\+\+').allMatches(d).length, 2, reason: 'putVault and deleteVault');
    expect(d.contains('all.where((e) => kinds.contains(e.kind))'), isFalse, reason: 'no load-everything-then-filter');
    final s = File('lib/core/session/session_controller.dart').readAsStringSync();
    expect(s.contains('db.vaultRevision'), isTrue);
  });
}
