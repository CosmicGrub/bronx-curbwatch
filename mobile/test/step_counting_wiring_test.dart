import 'dart:io';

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

  test('the watch option is off by default and round-trips', () {
    expect(const AppSettings().stepsFromWatch, isFalse);
    expect(AppSettings.parse(const {}).settings.stepsFromWatch, isFalse);
    expect(AppSettings.parse(const AppSettings(stepsFromWatch: true).toJson()).settings.stepsFromWatch, isTrue);
  });

  test('a watch merge raises a day but never lowers it (real SQLite, same statement the app uses)', () async {
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath, options: OpenDatabaseOptions(singleInstance: false));
    for (final q in userDbUpgradeSql(1, 2)) {
      await db.execute(q);
    }
    const up = 'INSERT INTO act_steps_day(day, steps) VALUES(?, ?) ON CONFLICT(day) DO UPDATE SET steps = MAX(steps, excluded.steps)';
    await db.rawInsert(up, ['2026-12-03', 3000]);
    await db.rawInsert(up, ['2026-12-03', 5200]);
    await db.rawInsert(up, ['2026-12-03', 4100]);
    final rows = {for (final r in await db.query('act_steps_day')) r['day'] as String: r['steps'] as int};
    expect(rows, {'2026-12-03': 5200});
    await db.close();
    expect(File('lib/core/storage/local_curb_db.dart').readAsStringSync().contains('MAX(steps, excluded.steps)'), isTrue,
        reason: 'the app statement must match the one tested here');
  });

  test('the manifest asks for read-only steps in Health Connect and nothing else from it', () {
    final m = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(m.contains('android.permission.health.READ_STEPS'), isTrue);
    expect(RegExp(r'android\.permission\.health\.(?!READ_STEPS)\w+').hasMatch(m), isFalse, reason: 'only steps, read only');
    expect(m.contains('androidx.health.ACTION_SHOW_PERMISSIONS_RATIONALE'), isTrue);
    expect(m.contains('VIEW_PERMISSION_USAGE'), isTrue);
    expect(m.contains('com.google.android.apps.healthdata'), isTrue);
  });
}
