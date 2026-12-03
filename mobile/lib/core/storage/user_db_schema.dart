/// Schema version of the on-phone user database and the steps between versions.
///
/// The database was created at version 1 with no upgrade path, so adding any table (activity tracking needs several) would have
/// meant wiping people's parking history. From now on a schema change is: bump [userDbVersion], add the statements for the new
/// version to [userDbMigrations], and make `onCreate` produce the same final schema. Each step runs once, in order, inside the
/// database's own upgrade transaction.
const int userDbVersion = 2;

/// Statements that take the database from version N-1 to N, keyed by N (N >= 2).
const Map<int, List<String>> userDbMigrations = {
  // 2: activity tracking, stage 1 (steps). Counts only: no coordinates, no times of day.
  2: [
    'CREATE TABLE act_steps_day(day TEXT PRIMARY KEY, steps INTEGER NOT NULL)',
    'CREATE TABLE act_step_state(id INTEGER PRIMARY KEY CHECK (id = 1), last_total INTEGER NOT NULL, last_at INTEGER NOT NULL)',
  ],
};

/// The statements to run when opening a database that is at [from] and the app expects [to].
List<String> userDbUpgradeSql(int from, int to, {Map<int, List<String>> steps = userDbMigrations}) {
  final out = <String>[];
  for (var v = from + 1; v <= to; v++) {
    final step = steps[v];
    if (step == null) throw StateError('no user database migration to version $v');
    out.addAll(step);
  }
  return out;
}
