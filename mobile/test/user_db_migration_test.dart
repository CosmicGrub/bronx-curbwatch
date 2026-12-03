import 'package:bronx_curbwatch/core/storage/user_db_schema.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  test('the shipped migration table has a step for every version above 1', () {
    expect(() => userDbUpgradeSql(1, userDbVersion), returnsNormally);
    for (var v = 2; v <= userDbVersion; v++) {
      expect(userDbMigrations.containsKey(v), isTrue, reason: 'missing step to version $v');
    }
  });

  test('a missing step fails loudly instead of silently skipping a schema change', () {
    expect(() => userDbUpgradeSql(1, 3, steps: const {2: ['SELECT 1']}), throwsStateError);
  });

  test('upgrading a real v1 database keeps its rows and adds the new tables, step by step', () async {
    const steps = {
      2: ['CREATE TABLE act_trip(id TEXT PRIMARY KEY, started_at INTEGER NOT NULL)'],
      3: ['ALTER TABLE act_trip ADD COLUMN distance_m REAL'],
    };
    final path = inMemoryDatabasePath;
    var db = await databaseFactoryFfi.openDatabase(path, options: OpenDatabaseOptions(version: 1, singleInstance: false, onCreate: (d, _) async {
      await d.execute('CREATE TABLE sessions(id TEXT PRIMARY KEY, segment_id TEXT NOT NULL)');
      await d.insert('sessions', {'id': 'a', 'segment_id': 's1'});
    }));
    // reopen is not possible for an in-memory db, so run the upgrade statements the way onUpgrade does
    for (final q in userDbUpgradeSql(1, 3, steps: steps)) {
      await db.execute(q);
    }
    await db.insert('act_trip', {'id': 't1', 'started_at': 1, 'distance_m': 1200.0});
    expect((await db.query('sessions')).single['segment_id'], 's1');
    expect((await db.query('act_trip')).single['distance_m'], 1200.0);
    await db.close();
  });
}
