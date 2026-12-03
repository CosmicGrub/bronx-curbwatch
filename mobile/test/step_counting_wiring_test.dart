import 'package:bronx_curbwatch/core/privacy/privacy_source.dart';
import 'package:bronx_curbwatch/core/settings/app_settings.dart';
import 'package:bronx_curbwatch/core/storage/user_db_schema.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  test('step counting is off by default and survives a settings round trip', () {
    expect(const AppSettings().countSteps, isFalse);
    expect(AppSettings.parse(const {}).settings.countSteps, isFalse);
    expect(AppSettings.parse(const AppSettings(countSteps: true).toJson()).settings.countSteps, isTrue);
  });

  test('"Delete all my data" covers the step tables', () {
    expect(DbPrivacySource.userTables, containsAll(['act_steps_day', 'act_step_state']));
  });

  test('every table the migrations create for steps is wiped (nothing left behind)', () {
    final created = <String>{
      for (final q in userDbMigrations.values.expand((x) => x))
        for (final m in RegExp(r'CREATE TABLE (\w+)').allMatches(q)) m.group(1)!,
    };
    expect(DbPrivacySource.userTables, containsAll(created), reason: 'a table created by a migration is not in the wipe list');
  });

  test('the step upsert adds to an existing day in real SQLite', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath, options: OpenDatabaseOptions(singleInstance: false));
    for (final q in userDbUpgradeSql(1, 2)) {
      await db.execute(q);
    }
    const up = 'INSERT INTO act_steps_day(day, steps) VALUES(?, ?) ON CONFLICT(day) DO UPDATE SET steps = steps + excluded.steps';
    await db.rawInsert(up, ['2026-12-03', 500]);
    await db.rawInsert(up, ['2026-12-03', 250]);
    await db.rawInsert(up, ['2026-12-04', 10]);
    final rows = {for (final r in await db.query('act_steps_day')) r['day'] as String: r['steps'] as int};
    expect(rows, {'2026-12-03': 750, '2026-12-04': 10});
    await db.close();
  });
}
