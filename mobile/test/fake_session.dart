import 'package:bronx_curbwatch/core/automotive/automotive_bridge.dart';
import 'package:bronx_curbwatch/core/location/bluetooth_auto_pin_service.dart';
import 'package:bronx_curbwatch/core/location/meter_drift_guard.dart';
import 'package:bronx_curbwatch/core/location/positioning_fusion_engine.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/street_risk.dart';
import 'package:bronx_curbwatch/core/notifications/alarm_scheduler.dart';
import 'package:bronx_curbwatch/core/session/session_controller.dart';
import 'package:bronx_curbwatch/core/storage/device_profile_repository.dart';
import 'package:bronx_curbwatch/core/storage/local_curb_db.dart';
import 'package:bronx_curbwatch/core/sync/curbwatch_api.dart';

/// Counting fake of the SQLite layer: only the calls a curb evaluation makes are implemented.
class CountingDb implements LocalCurbDb {
  int vaultReads = 0;
  int ruleReads = 0;

  @override
  int vaultRevision = 0;

  @override
  Future<List<VaultEntry>> listVault({Set<VaultKind>? kinds}) async {
    vaultReads++;
    return const [];
  }

  @override
  Future<List<SignRule>> rulesFor(String segmentId) async {
    ruleReads++;
    return const [];
  }

  @override
  Future<String?> followLocation(double lat, double lng, {double radiusM = 400}) async => null;

  final Map<String, String> settings = {};

  @override
  Future<String?> getSetting(String k) async => settings[k];

  @override
  Future<void> setSetting(String k, String v) async => settings[k] = v;

  @override
  Future<MeterZone?> meterForSegment(String segmentId) async => null;

  @override
  Future<Map<String, MeterZone>> metersForSegments(Iterable<String> ids) async => const {};

  @override
  Future<List<ConstructionPermit>> permitsFor(String segmentId, {DateTime? endingAfter}) async => const [];

  @override
  Future<Map<String, int>> unreadableSignsForSegments(Iterable<String> ids) async => const {};

  @override
  Future<StreetRisk?> streetRisk(String street) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('CountingDb.${invocation.memberName}');
}

class _Fake {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('fake.${invocation.memberName}');
}

class _Profile extends _Fake implements DeviceProfileRepository {}

class _Fusion extends _Fake implements PositioningFusionEngine {
  _Fusion(this._gps);
  final GpsSource _gps;
  @override
  GpsSource get gps => _gps;
}

class NoGps implements GpsSource {
  @override
  Future<({double lat, double lng, double accuracyM})?> currentFix() async => null;
}

class _Alarms extends _Fake implements AlarmScheduler {}

class _Bridge extends _Fake implements AutomotiveBridge {
  @override
  Future<void> pushCurbs(List<CarCurbPayload> curbs, {double? userLat, double? userLng}) async {}
}

class _Api extends _Fake implements CurbWatchApi {}

class _Bt extends _Fake implements BluetoothAutoPinService {}

class _Drift extends _Fake implements GeoFencedMeterDriftGuard {}

/// A SessionController whose collaborators are inert fakes (the constructor only stores them).
SessionController fakeSession({CountingDb? db, GpsSource? gps, CurbWatchApi? api, AlarmScheduler? alarms}) => SessionController(
      db: db ?? CountingDb(),
      profileRepo: _Profile(),
      fusion: _Fusion(gps ?? NoGps()),
      alarms: alarms ?? _Alarms(),
      bridge: _Bridge(),
      api: api ?? _Api(),
      bluetooth: _Bt(),
      drift: _Drift(),
    );
