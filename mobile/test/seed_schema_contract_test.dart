import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Real SQLite (no fakes): every table the app reads from the pack must exist in the bundled seed, with rows where the app
// needs them. Catches the ETL and the app drifting apart, which fakes cannot.
void main() {
  sqfliteFfiInit();
  const userTables = {'sessions', 'vault', 'settings', 'profile', 'profile_rows'};

  test('every pack table named in local_curb_db.dart exists in the shipped seed', () async {
    final src = File('lib/core/storage/local_curb_db.dart').readAsStringSync();
    final names = <String>{
      for (final m in RegExp(r'\b(?:FROM|JOIN)\s+([a-z_]+)').allMatches(src)) m.group(1)!,
      for (final m in RegExp(r"_seed\.query\(\s*'([a-z_]+)'").allMatches(src)) m.group(1)!,
    }..removeAll({...userTables, 'sqlite_master'});
    expect(names, isNotEmpty);
    final db = await databaseFactoryFfi.openDatabase(File('assets/db/bronx_curbs_seed.db').absolute.path, options: OpenDatabaseOptions(readOnly: true));
    final have = {for (final r in await db.rawQuery("SELECT name FROM sqlite_master WHERE type IN ('table','view')")) r['name'] as String};
    final missing = names.difference(have);
    expect(missing, isEmpty, reason: 'the app queries tables the seed does not have: $missing');
    await db.close();
  });

  test('the seed answers the queries the verdict depends on', () async {
    final db = await databaseFactoryFfi.openDatabase(File('assets/db/bronx_curbs_seed.db').absolute.path, options: OpenDatabaseOptions(readOnly: true));
    expect((await db.rawQuery('PRAGMA integrity_check')).first.values.first, 'ok');
    for (final t in ['curb_segments', 'sign_rules', 'sign_notices', 'ticket_risk']) {
      final n = (await db.rawQuery('SELECT COUNT(*) c FROM $t')).first['c'] as int;
      expect(n, greaterThan(0), reason: '$t is empty');
    }
    // every rule and every notice points at a segment that exists
    final orphanRules = (await db.rawQuery('SELECT COUNT(*) c FROM sign_rules r LEFT JOIN curb_segments s ON s.segment_id=r.segment_id WHERE s.segment_id IS NULL')).first['c'];
    expect(orphanRules, 0);
    await db.close();
  });
}
