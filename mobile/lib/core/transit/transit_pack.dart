import 'dart:io';

import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../diagnostics/crash_log.dart';
import 'transit_models.dart';

/// Read-only access to the bundled transit pack. Separate from the parking-rules pack on purpose: a transit problem can never
/// change a parking verdict, and the file can be replaced by a signed update on its own schedule later.
/// Every method is bounded by a bounding box, so nothing loads the whole file onto the map at once.
class TransitPack {
  TransitPack._(this._db, this.rev);

  /// A rebuilt pack of the same size must still replace the copy on disk.
  static bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
  final Database _db;
  final String rev;

  static const asset = 'assets/db/bronx_transit.db';
  static const fileName = 'bronx_transit.db';

  /// Opens (copying from the bundled asset when missing or different in size). Null if anything fails: transit features
  /// then simply stay off and nothing else is affected.
  static Future<TransitPack?> open({String? directory}) async {
    try {
      final dir = directory ?? await getDatabasesPath();
      await Directory(dir).create(recursive: true);
      final path = p.join(dir, fileName);
      final data = await rootBundle.load(asset);
      final f = File(path);
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      if (!f.existsSync() || !_sameBytes(f.readAsBytesSync(), bytes)) {
        await f.writeAsBytes(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            flush: true);
      }
      final db =
          await openDatabase(path, readOnly: true, singleInstance: false);
      final r = await db.query('meta', where: 'key = ?', whereArgs: ['rev']);
      return TransitPack._(db, r.isEmpty ? 'unknown' : '${r.first['value']}');
    } catch (e, st) {
      CrashLog.recordError('transit pack open', e, st);
      return null;
    }
  }

  Future<void> close() => _db.close();

  static const _box = 'lat BETWEEN ? AND ? AND lng BETWEEN ? AND ?';
  List<Object> _args(double lat, double lng, double radiusM) {
    final dLat = radiusM / 111320.0;
    final dLng = radiusM / (111320.0 * 0.757); // cos(40.85 deg)
    return [lat - dLat, lat + dLat, lng - dLng, lng + dLng];
  }

  Future<List<TransitStation>> stationsNear(
          double lat, double lng, double radiusM) async =>
      [
        for (final r in await _db.query('stations',
            where: _box, whereArgs: _args(lat, lng, radiusM)))
          TransitStation.fromRow(r)
      ];

  Future<List<TransitEntrance>> entrancesNear(
          double lat, double lng, double radiusM) async =>
      [
        for (final r in await _db.query('entrances',
            where: _box, whereArgs: _args(lat, lng, radiusM)))
          TransitEntrance.fromRow(r)
      ];

  Future<List<BusStop>> busStopsNear(
          double lat, double lng, double radiusM) async =>
      [
        for (final r in await _db.query('bus_stops',
            where: _box, whereArgs: _args(lat, lng, radiusM)))
          BusStop.fromRow(r)
      ];

  Future<List<BusLane>> busLanesNear(
          double lat, double lng, double radiusM) async =>
      [
        for (final r in await _db.query('bus_lanes',
            where: _box, whereArgs: _args(lat, lng, radiusM)))
          BusLane.fromRow(r)
      ];

  /// All lines (a few hundred shapes, a few hundred KB). Loaded once and cached by the caller.
  Future<List<TransitLine>> allLines() async =>
      [for (final r in await _db.query('lines')) TransitLine.fromRow(r)];

  Future<List<AceRoute>> aceRoutes() async =>
      [for (final r in await _db.query('ace_routes')) AceRoute.fromRow(r)];
}
