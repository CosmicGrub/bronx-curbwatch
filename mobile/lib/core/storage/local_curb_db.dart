import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_sqlcipher/sqflite.dart' as sc;

import '../location/geo_utils.dart';
import '../models/curb_models.dart';
import '../models/street_risk.dart';
import '../models/override_state.dart';
import 'device_profile_repository.dart';
import 'pack_installer.dart';
import 'pack_registry.dart';
import 'sqlcipher_gateway.dart';
import 'user_db_crypto.dart';
import '../diagnostics/crash_log.dart';
import '../activity/step_ledger.dart';
import 'user_db_schema.dart';

/// Offline curb store.
///   * `seed`  : read-mostly borough pack (`bronx_curbs_seed.db`), replaced by pack downloads, patched by deltas.
///   * `user`  : parking sessions, the receipt/ticket vault, the hardware-locked profile row, settings.
class LocalCurbDb {
  LocalCurbDb._(this._seed, this.user, this._seedPath, this.userDbDir, this.userDbMode, this.userDbNotice);

  static const seedAsset = 'assets/db/bronx_curbs_seed.db';
  static const seedFileName = 'bronx_curbs_seed.db';
  static const expectedSchemaVersion = 3;

  /// Bump when the bundled seed asset is replaced so existing installs pick up the new data.
  static const bundledSeedRevision = '8-flood-flags-2026-12-03';

  Database _seed;
  Database get seed => _seed;
  final Database user;
  String _seedPath;
  String _activePack = PackRegistry.bronx;

  /// Letter of the borough pack that is open now (`B` the Bronx until another installed pack is switched to).
  String get activePack => _activePack;

  /// Pack files installed next to the user database.
  PackRegistry get packs => PackRegistry(userDbDir);

  /// Folder of the user database (and of the migration's backup/temp files, which "Delete all my data" also removes).
  final String userDbDir;

  /// How the user database was opened this launch (see [UserDbMode]). Anything but `encrypted` is retried at the next launch.
  final UserDbMode userDbMode;

  /// Plain-language notice when saved data was reset or is locked, else null. Shown once by the controller.
  final String? userDbNotice;

  static Future<LocalCurbDb> open({String? directory, UserDbMigrator? migrator}) async {
    final dir = directory ?? await getDatabasesPath();
    await Directory(dir).create(recursive: true);
    final seedPath = p.join(dir, seedFileName);

    var needCopy = !File(seedPath).existsSync();
    if (!needCopy) {
      try {
        final probe = await openDatabase(seedPath, readOnly: true, singleInstance: false);
        final r = await probe.rawQuery("SELECT value FROM meta WHERE key='schema_version'");
        await probe.close();
        final v = r.isEmpty ? 0 : int.tryParse(r.first['value'] as String? ?? '') ?? 0;
        needCopy = v < expectedSchemaVersion;
      } catch (e, st) {
        CrashLog.recordError('seed pack probe', e, st); // unreadable seed: it is re-copied from the bundled asset
        needCopy = true;
      }
    }
    final copiedNow = needCopy; // a fresh install copies the 33 MB seed once, not twice (the revision check below skips a second copy)
    if (needCopy) {
      final data = await rootBundle.load(seedAsset);
      await File(seedPath).writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
    }
    final seed = await openDatabase(seedPath, singleInstance: false);
    // Encrypt-at-rest (finding 2): the migrator decides, with row-count verification and rollback, whether the user database is
    // opened with the Keystore/Keychain key, stays plaintext for this launch, or (keystore down) lives in memory only.
    final plan = await (migrator ?? UserDbMigrator(store: KeystoreSecretStore(), gateway: const SqlCipherGateway())).prepare(dir);
    Future<void> onCreate(Database db, int _) async {
      await db.execute('''CREATE TABLE sessions(
          id TEXT PRIMARY KEY, segment_id TEXT NOT NULL, lat REAL NOT NULL, lng REAL NOT NULL,
          started_at INTEGER NOT NULL, source TEXT NOT NULL, paid_until INTEGER, paid_zone_lat REAL, paid_zone_lng REAL,
          plate TEXT, ended_at INTEGER, side_flipped INTEGER NOT NULL DEFAULT 0)''');
      await db.execute('CREATE INDEX idx_sessions_active ON sessions(ended_at)');
      await db.execute('''CREATE TABLE vault(
          id TEXT PRIMARY KEY, kind TEXT NOT NULL, captured_at INTEGER NOT NULL, raw_text TEXT NOT NULL,
          data_json TEXT NOT NULL, image_path TEXT, resolved INTEGER NOT NULL DEFAULT 0)''');
      await db.execute('CREATE INDEX idx_vault_kind ON vault(kind, captured_at)');
      await db.execute('CREATE TABLE settings(k TEXT PRIMARY KEY, v TEXT NOT NULL)');
      await db.execute(SqfliteProfileRowStore.createSql);
      for (final q in userDbUpgradeSql(1, userDbVersion)) {
        await db.execute(q); // a fresh install gets every later table too
      }
    }

    Future<void> onUpgrade(dynamic db, int from, int to) async {
      for (final q in userDbUpgradeSql(from, to)) {
        await db.execute(q);
      }
    }

    final user = switch (plan.mode) {
      UserDbMode.encrypted => await sc.openDatabase(plan.path, version: userDbVersion, onCreate: onCreate, onUpgrade: onUpgrade, password: plan.key),
      UserDbMode.plaintextFallback => await sc.openDatabase(plan.path, version: userDbVersion, onCreate: onCreate, onUpgrade: onUpgrade),
      UserDbMode.memoryOnly => await sc.openDatabase(sc.inMemoryDatabasePath, version: userDbVersion, onCreate: onCreate, onUpgrade: onUpgrade, singleInstance: false),
    };
    var seedDb = seed;
    final rev = await user.query('settings', where: 'k = ?', whereArgs: ['seed_rev']);
    if (rev.isEmpty || rev.first['v'] != bundledSeedRevision) {
      if (!copiedNow) {
        await seedDb.close();
        final data = await rootBundle.load(seedAsset);
        await File(seedPath).writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
        seedDb = await openDatabase(seedPath, singleInstance: false);
      }
      await user.insert('settings', {'k': 'seed_rev', 'v': bundledSeedRevision}, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    return LocalCurbDb._(seedDb, user, seedPath, dir, plan.mode, plan.resetNotice);
  }

  /// Open another borough's installed pack as the seed. Does nothing when it is already open or not installed (the app keeps
  /// working on the current pack). Returns true only when the open pack changed.
  Future<bool> switchPack(String letter) async {
    if (letter == _activePack || !packs.isInstalled(letter)) return false;
    final path = packs.pathFor(letter);
    final next = await openDatabase(path, singleInstance: false);
    try {
      await next.rawQuery('SELECT 1 FROM curb_segments LIMIT 1');
      await next.rawQuery('SELECT 1 FROM sign_rules LIMIT 1');
    } catch (e, st) {
      CrashLog.recordError('pack switch $letter', e, st); // unreadable pack: the current one stays open
      await next.close();
      return false;
    }
    await _seed.close();
    _seed = next;
    _seedPath = path;
    _activePack = letter;
    return true;
  }

  /// Keep the open pack matched to where the phone is. Stays put while the open pack has curb data within [radiusM];
  /// otherwise opens the first other installed pack that does. Returns the letter switched to, or null when nothing changed.
  Future<String?> followLocation(double lat, double lng, {double radiusM = 400}) async {
    if (packs.installed().length < 2) return null; // only the Bronx pack is on the phone
    final b = bboxAround(lat, lng, radiusM);
    Future<bool> hasData(Database db) async {
      final r = await db.rawQuery('SELECT 1 FROM curb_segments WHERE lat BETWEEN ? AND ? AND lng BETWEEN ? AND ? LIMIT 1',
          [b.minLat, b.maxLat, b.minLng, b.maxLng]);
      return r.isNotEmpty;
    }

    if (await hasData(_seed)) return null;
    for (final l in packs.installed()) {
      if (l == _activePack) continue;
      final db = await openDatabase(packs.pathFor(l), readOnly: true, singleInstance: false);
      bool hit;
      try {
        hit = await hasData(db);
      } catch (e, st) {
        CrashLog.recordError('pack probe $l', e, st); // unreadable pack: skipped
        hit = false;
      } finally {
        await db.close();
      }
      if (hit && await switchPack(l)) return l;
    }
    return null;
  }

  /// Validate a downloaded or side-loaded pack and place it as [letter]'s pack file. It becomes the open seed only through [switchPack].
  /// Throws [PackInstallException] when the file is not a usable pack.
  Future<void> importPack(String letter, File downloaded) async {
    if (!PackRegistry.fileNames.containsKey(letter)) throw PackInstallException('unknown borough pack $letter');
    final report = await inspectPack(downloaded.path);
    if (!report.integrityOk || report.schemaVersion < expectedSchemaVersion || report.segmentCount < 100 ||
        !report.tables.containsAll(const {'curb_segments', 'sign_rules'})) {
      throw PackInstallException('pack for $letter failed validation');
    }
    final dest = packs.pathFor(letter);
    final tmp = File('$dest.tmp');
    await downloaded.copy(tmp.path);
    await tmp.rename(dest);
    if (letter == _activePack) {
      final fresh = await openDatabase(dest, singleInstance: false);
      await _seed.close();
      _seed = fresh;
    }
  }

  Future<void> close() async {
    await _seed.close();
    await user.close();
  }

  // ---- pack metadata / sync ---------------------------------------------------------------------

  Future<Map<String, String>> packMeta() async {
    final r = await _seed.query('meta');
    return {for (final row in r) row['key'] as String: row['value'] as String};
  }

  /// Replace the seed pack with a verified download. Validates first (integrity_check, schema version, required tables,
  /// non-trivial row count), swaps through a temp file + rename, keeps the old pack as `<seed>.bak` and restores it if the
  /// new one will not open. Throws [PackInstallException]; the app always keeps a working seed database.
  Future<void> installPack(File downloaded) async {
    // The download is the Bronx pack. Never lay it over Manhattan, Brooklyn, Queens or Staten Island.
    if (_activePack != PackRegistry.bronx && !await switchPack(PackRegistry.bronx)) {
      throw PackInstallException('Bronx pack is not available to update while another borough is open');
    }
    int? current;
    try {
      current = Sqflite.firstIntValue(await _seed.rawQuery('SELECT COUNT(*) FROM curb_segments'));
    } catch (e, st) {
      CrashLog.recordError('pack current count', e, st); // unknown current size: only the absolute floor applies
    }
    final installer = PackInstaller(
      livePath: _seedPath,
      expectedSchemaVersion: expectedSchemaVersion,
      inspect: inspectPack,
      closeLive: () => _seed.close(),
      openLive: () async {
        final db = await openDatabase(_seedPath, singleInstance: false);
        try {
          await db.rawQuery('SELECT 1 FROM curb_segments LIMIT 1');
          await db.rawQuery('SELECT 1 FROM sign_rules LIMIT 1');
        } catch (_) {
          await db.close();
          rethrow;
        }
        _seed = db;
      },
      restoreBundled: () async {
        final data = await rootBundle.load(seedAsset);
        await File(_seedPath).writeAsBytes(data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes), flush: true);
        _seed = await openDatabase(_seedPath, singleInstance: false);
      },
    );
    await installer.install(downloaded, currentSegments: current); // PackInstallException is logged by PackSyncService
  }

  /// Opens [path] read-only and reads what [PackInstaller] needs. Throws for a file that is not SQLite.
  static Future<PackReport> inspectPack(String path) async {
    final db = await openDatabase(path, readOnly: true, singleInstance: false);
    try {
      final ic = await db.rawQuery('PRAGMA integrity_check');
      final ok = ic.length == 1 && '${ic.first.values.first}'.toLowerCase() == 'ok';
      if (!ok) return const PackReport(integrityOk: false, schemaVersion: 0, tables: {}, segmentCount: 0);
      final tables = {for (final r in await db.rawQuery("SELECT name FROM sqlite_master WHERE type='table'")) r['name'] as String};
      var version = 0;
      var segments = 0;
      if (tables.contains('meta')) {
        final r = await db.rawQuery("SELECT value FROM meta WHERE key='schema_version'");
        version = r.isEmpty ? 0 : int.tryParse('${r.first['value']}') ?? 0;
      }
      if (tables.contains('curb_segments')) segments = Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM curb_segments')) ?? 0;
      return PackReport(integrityOk: true, schemaVersion: version, tables: tables, segmentCount: segments);
    } finally {
      await db.close();
    }
  }

  static const _deltaKeys = {
    'curb_segments': 'segment_id',
    'sign_rules': 'rule_id',
    'meter_zones': 'zone_id',
    'construction_permits': 'permit_id',
    'linknyc_anchors': 'anchor_id',
    'garages': 'garage_id',
  };

  /// Apply a `/v1/curbs/delta` response. Table and column names are validated against the local schema.
  Future<int> applyDelta(Map<String, Object?> delta) async {
    var n = 0;
    final upserts = (delta['upserts'] as Map?)?.cast<String, Object?>() ?? const {};
    final deletes = (delta['deletes'] as List?) ?? const [];
    await _seed.transaction((txn) async {
      for (final e in upserts.entries) {
        if (!_deltaKeys.containsKey(e.key)) continue;
        final cols = (await txn.rawQuery('PRAGMA table_info(${e.key})')).map((r) => r['name'] as String).toSet();
        for (final row in (e.value as List)) {
          final m = (row as Map).cast<String, Object?>()..removeWhere((k, _) => !cols.contains(k));
          if (m.isEmpty) continue;
          await txn.insert(e.key, m, conflictAlgorithm: ConflictAlgorithm.replace);
          n++;
        }
      }
      for (final d in deletes) {
        final m = (d as Map).cast<String, Object?>();
        final table = m['table_name'] as String?;
        final key = _deltaKeys[table];
        if (key == null) continue;
        n += await txn.delete(table!, where: '$key = ?', whereArgs: [m['row_id']]);
      }
    });
    return n;
  }

  // ---- queries -----------------------------------------------------------------------------------

  /// Curb segments within [radiusM] of a point, ranked by distance to the block-face line.
  Future<List<({CurbSegment segment, double distanceM})>> segmentsNear(double lat, double lng, {double radiusM = 250, int limit = 40}) async {
    final b = bboxAround(lat, lng, radiusM + 40);
    final rows = await _seed.query('curb_segments',
        where: 'lat BETWEEN ? AND ? AND lng BETWEEN ? AND ?', whereArgs: [b.minLat, b.maxLat, b.minLng, b.maxLng]);
    final out = <({CurbSegment segment, double distanceM})>[];
    for (final r in rows) {
      final s = CurbSegment.fromRow(r);
      final d = lineDistanceM(s, lat, lng);
      if (d <= radiusM) out.add((segment: s, distanceM: d));
    }
    out.sort((a, b) => a.distanceM.compareTo(b.distanceM));
    return out.length > limit ? out.sublist(0, limit) : out;
  }

  /// Distance from a point to a segment's block-face line (centre ± half length, along the street).
  static double lineDistanceM(CurbSegment s, double lat, double lng) {
    final bearing = s.bearingDeg;
    if (bearing == null) return haversineM(lat, lng, s.lat, s.lng);
    return distanceToLineSegmentM(
      lat: lat,
      lng: lng,
      cLat: s.lat,
      cLng: s.lng,
      alongBearingDeg: (bearing + 90) % 360,
      halfLengthM: s.lengthFt * metersPerFoot / 2,
    );
  }

  Future<CurbSegment?> segment(String id) async {
    final r = await _seed.query('curb_segments', where: 'segment_id = ?', whereArgs: [id], limit: 1);
    return r.isEmpty ? null : CurbSegment.fromRow(r.first);
  }

  Future<Map<String, List<SignRule>>> rulesForSegments(Iterable<String> ids) async {
    final list = ids.toSet().toList();
    final out = <String, List<SignRule>>{for (final id in list) id: []};
    for (var i = 0; i < list.length; i += 400) {
      final chunk = list.sublist(i, i + 400 > list.length ? list.length : i + 400);
      final rows = await _seed.query('sign_rules',
          where: 'segment_id IN (${List.filled(chunk.length, '?').join(',')})', whereArgs: chunk, orderBy: 'priority');
      for (final r in rows) {
        final rule = SignRule.fromRow(r);
        out[rule.segmentId]!.add(rule);
      }
    }
    return out;
  }

  /// Count of posted signs per segment that the data pipeline could not turn into a rule (table absent in older packs: none).
  Future<Map<String, int>> unreadableSignsForSegments(Iterable<String> ids) async {
    final list = ids.toSet().toList();
    final out = <String, int>{};
    try {
      for (var i = 0; i < list.length; i += 400) {
        final chunk = list.sublist(i, i + 400 > list.length ? list.length : i + 400);
        final rows = await _seed.query('sign_notices',
            where: "kind = 'verify_on_sign' AND segment_id IN (${List.filled(chunk.length, '?').join(',')})", whereArgs: chunk);
        for (final r in rows) {
          out[r['segment_id'] as String] = (r['n'] as num).toInt();
        }
      }
    } catch (e, st) {
      // An older pack has no sign_notices table: that means "no extra information", not an error.
      CrashLog.recordError('sign_notices read', e, st);
    }
    return out;
  }

  Future<List<SignRule>> rulesFor(String segmentId) async => (await rulesForSegments([segmentId]))[segmentId] ?? [];

  /// Nearest hydrant to a point, in feet (null if none within [radiusM]).
  Future<double?> nearestHydrantFt(double lat, double lng, {double radiusM = 40}) async {
    final b = bboxAround(lat, lng, radiusM);
    final rows = await _seed.query('hydrants',
        columns: ['lat', 'lng'], where: 'lat BETWEEN ? AND ? AND lng BETWEEN ? AND ?', whereArgs: [b.minLat, b.maxLat, b.minLng, b.maxLng]);
    double? best;
    for (final r in rows) {
      final d = haversineM(lat, lng, (r['lat'] as num).toDouble(), (r['lng'] as num).toDouble());
      if (best == null || d < best) best = d;
    }
    return best == null ? null : best * feetPerMeter;
  }

  Future<MeterZone?> meterForSegment(String segmentId) async {
    final r = await _seed.query('meter_zones', where: 'segment_id = ?', whereArgs: [segmentId], limit: 1);
    return r.isEmpty ? null : MeterZone.fromRow(r.first);
  }

  /// Meter zones for many segments in one query (the map list uses this so it sees the same meters as the park-time verdict).
  Future<Map<String, MeterZone>> metersForSegments(Iterable<String> ids) async {
    final list = ids.toSet().toList();
    final out = <String, MeterZone>{};
    for (var i = 0; i < list.length; i += 400) {
      final chunk = list.sublist(i, i + 400 > list.length ? list.length : i + 400);
      final rows = await _seed.query('meter_zones', where: 'segment_id IN (${List.filled(chunk.length, '?').join(',')})', whereArgs: chunk);
      for (final r in rows) {
        out.putIfAbsent(r['segment_id'] as String, () => MeterZone.fromRow(r));
      }
    }
    return out;
  }

  /// Paid-meter zones near a point (used by the optional "meters" map layer).
  Future<List<MeterZone>> metersNear(double lat, double lng, {double radiusM = 400, int limit = 60}) async {
    final b = bboxAround(lat, lng, radiusM);
    final rows = await _seed.query('meter_zones',
        where: 'lat BETWEEN ? AND ? AND lng BETWEEN ? AND ?', whereArgs: [b.minLat, b.maxLat, b.minLng, b.maxLng], limit: limit);
    return [for (final r in rows) MeterZone.fromRow(r)];
  }

  Future<List<ConstructionPermit>> permitsFor(String segmentId, {DateTime? endingAfter}) async {
    final r = await _seed.query('construction_permits', where: 'segment_id = ?', whereArgs: [segmentId]);
    final all = [for (final row in r) ConstructionPermit.fromRow(row, NycClock.toWall)];
    return endingAfter == null ? all : all.where((x) => x.end.isAfter(endingAfter)).toList();
  }

  Future<Map<String, List<ConstructionPermit>>> permitsForSegments(Iterable<String> ids, DateTime wallNow) async {
    final list = ids.toSet().toList();
    final out = <String, List<ConstructionPermit>>{for (final id in list) id: []};
    for (var i = 0; i < list.length; i += 400) {
      final chunk = list.sublist(i, i + 400 > list.length ? list.length : i + 400);
      final rows = await _seed.query('construction_permits',
          where: 'segment_id IN (${List.filled(chunk.length, '?').join(',')})', whereArgs: chunk);
      for (final r in rows) {
        final pm = ConstructionPermit.fromRow(r, NycClock.toWall);
        if (pm.end.isAfter(wallNow)) out[pm.segmentId]!.add(pm);
      }
    }
    return out;
  }

  Future<List<LinkAnchor>> anchorsNear(double lat, double lng, {double radiusM = 120}) async {
    final b = bboxAround(lat, lng, radiusM);
    final rows = await _seed.query('linknyc_anchors',
        where: 'lat BETWEEN ? AND ? AND lng BETWEEN ? AND ?', whereArgs: [b.minLat, b.maxLat, b.minLng, b.maxLng]);
    return [for (final r in rows) LinkAnchor.fromRow(r)];
  }

  /// Ticket statistics for a street, or null when the pack has none (older packs, unmatched streets).
  Future<StreetRisk?> streetRisk(String street) async {
    try {
      final head = await _seed.query('street_risk', where: 'street = ?', whereArgs: [street], limit: 1);
      if (head.isEmpty) return null;
      final codes = await _seed.rawQuery(
          'SELECT code, SUM(n) AS n FROM ticket_risk WHERE street = ? GROUP BY code ORDER BY n DESC LIMIT 3', [street]);
      final hours = await _seed.rawQuery(
          'SELECT hour, SUM(n) AS n FROM ticket_risk WHERE street = ? GROUP BY hour ORDER BY n DESC LIMIT 3', [street]);
      final h = head.first;
      return StreetRisk(
        level: h['level'] as String,
        total: (h['total'] as num).toInt(),
        perSegment: (h['per_segment'] as num).toDouble(),
        topCodes: [for (final r in codes) ((r['code'] as num).toInt(), (r['n'] as num).toInt())],
        peakHours: [for (final r in hours) (r['hour'] as num).toInt()]..sort(),
      );
    } catch (_) {
      // silent-ok: packs built before 0.5.0 have no ticket_stats tables; null is the documented "no statistics" answer.
      return null;
    }
  }

  Future<List<Garage>> garagesNear(double lat, double lng, {double radiusM = 1500, int limit = 12}) async {
    final b = bboxAround(lat, lng, radiusM);
    final rows = await _seed.query('garages',
        where: 'lat BETWEEN ? AND ? AND lng BETWEEN ? AND ?', whereArgs: [b.minLat, b.maxLat, b.minLng, b.maxLng]);
    final g = [for (final r in rows) Garage.fromRow(r)]..sort((a, c) => haversineM(lat, lng, a.lat, a.lng).compareTo(haversineM(lat, lng, c.lat, c.lng)));
    return g.length > limit ? g.sublist(0, limit) : g;
  }

  Future<List<OverlayZone>> overlaysAt(double lat, double lng) async {
    final rows = await _seed.query('overlays',
        where: 'min_lat <= ? AND max_lat >= ? AND min_lng <= ? AND max_lng >= ?', whereArgs: [lat, lat, lng, lng]);
    return [for (final r in rows) OverlayZone.fromRow(r)].where((o) => o.contains(lat, lng)).toList();
  }

  Future<List<OverlayZone>> allOverlays() async => [for (final r in await _seed.query('overlays')) OverlayZone.fromRow(r)];

  Future<List<TransitStop>> transitStops() async => [for (final r in await _seed.query('transit_stops')) TransitStop.fromRow(r)];

  // ---- steps (activity tracking stage 1; counts only) ----------------------------------------------

  Future<StepSnapshot?> lastStepSnapshot() async {
    final r = await user.query('act_step_state', where: 'id = 1');
    if (r.isEmpty) return null;
    return StepSnapshot(r.first['last_total'] as int, DateTime.fromMillisecondsSinceEpoch(r.first['last_at'] as int));
  }

  /// Stores the new baseline and adds [credit] (when any) to its day, in one transaction. Also trims days older than 400.
  Future<void> saveStepReading(StepSnapshot now, StepCredit? credit) => user.transaction((txn) async {
        await txn.insert('act_step_state', {'id': 1, 'last_total': now.total, 'last_at': now.at.millisecondsSinceEpoch},
            conflictAlgorithm: ConflictAlgorithm.replace);
        if (credit != null) {
          await txn.rawInsert(
              'INSERT INTO act_steps_day(day, steps) VALUES(?, ?) ON CONFLICT(day) DO UPDATE SET steps = steps + excluded.steps',
              [credit.day, credit.steps]);
        }
        final cutoff = StepLedger.dayKey(now.at.toLocal().subtract(const Duration(days: 400)));
        await txn.delete('act_steps_day', where: 'day < ?', whereArgs: [cutoff]);
      });

  /// Health Connect (watch) day totals: they replace a day's sensor count only when larger, so a late watch sync can raise a
  /// day but never lower it.
  Future<void> mergeWatchStepDays(Map<String, int> days) => user.transaction((txn) async {
        for (final e in days.entries) {
          await txn.rawInsert(
              'INSERT INTO act_steps_day(day, steps) VALUES(?, ?) ON CONFLICT(day) DO UPDATE SET steps = MAX(steps, excluded.steps)',
              [e.key, e.value]);
        }
      });

  Future<Map<String, int>> stepsByDay() async =>
      {for (final r in await user.query('act_steps_day', orderBy: 'day')) r['day'] as String: r['steps'] as int};

  // ---- sessions ------------------------------------------------------------------------------------

  Future<void> saveSession(ParkingSession s) => user.insert('sessions', s.toRow(), conflictAlgorithm: ConflictAlgorithm.replace);

  Future<ParkingSession?> activeSession() async {
    final r = await user.query('sessions', where: 'ended_at IS NULL', orderBy: 'started_at DESC', limit: 1);
    return r.isEmpty ? null : ParkingSession.fromRow(r.first);
  }

  Future<List<ParkingSession>> sessionHistory({int limit = 50}) async =>
      [for (final r in await user.query('sessions', orderBy: 'started_at DESC', limit: limit)) ParkingSession.fromRow(r)];

  // ---- vault -----------------------------------------------------------------------------------------

  /// Bumped on every vault write or delete; lets callers cache anything derived from the vault (paper-sign rules) safely.
  int vaultRevision = 0;

  Future<void> putVault(VaultEntry e) async {
    await user.insert('vault', e.toRow(), conflictAlgorithm: ConflictAlgorithm.replace);
    vaultRevision++;
  }

  /// WHERE clause for a vault kind filter (null = everything), so SQLite does the filtering with its (kind, captured_at) index
  /// instead of loading every photo path, raw text and JSON blob just to throw most of them away.
  @visibleForTesting
  static (String?, List<Object?>) vaultKindFilter(Set<VaultKind>? kinds) => kinds == null || kinds.isEmpty
      ? (null, const [])
      : ('kind IN (${List.filled(kinds.length, '?').join(',')})', [for (final k in kinds) k.name]);

  Future<List<VaultEntry>> listVault({Set<VaultKind>? kinds}) async {
    final f = vaultKindFilter(kinds);
    final rows = await user.query('vault', where: f.$1, whereArgs: f.$1 == null ? null : f.$2, orderBy: 'captured_at DESC');
    return [for (final r in rows) VaultEntry.fromRow(r)];
  }

  /// Removes one parking session row (its exact position and plate) from the phone.
  Future<void> deleteSession(String id) => user.delete('sessions', where: 'id = ?', whereArgs: [id]);

  Future<void> deleteVault(String id) async {
    await user.delete('vault', where: 'id = ?', whereArgs: [id]);
    vaultRevision++;
  }

  // ---- settings --------------------------------------------------------------------------------------

  Future<String?> getSetting(String k) async {
    final r = await user.query('settings', where: 'k = ?', whereArgs: [k], limit: 1);
    return r.isEmpty ? null : r.first['v'] as String;
  }

  Future<void> setSetting(String k, String v) => user.insert('settings', {'k': k, 'v': v}, conflictAlgorithm: ConflictAlgorithm.replace);

  Future<void> setJson(String k, Object v) => setSetting(k, jsonEncode(v));
}
