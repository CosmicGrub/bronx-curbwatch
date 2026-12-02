import 'dart:async';

import 'package:path_provider/path_provider.dart';

import 'automotive/automotive_bridge.dart';
import 'diagnostics/crash_log.dart';
import 'location/bluetooth_auto_pin_service.dart';
import 'location/meter_drift_guard.dart';
import 'location/positioning_fusion_engine.dart';
import 'notifications/alarm_scheduler.dart';
import 'notifications/prompt_notifier.dart';
import 'session/automation_service.dart' show PromptRouter;
import 'session/session_controller.dart';
import 'storage/device_profile_repository.dart';
import 'storage/local_curb_db.dart';
import 'sync/curbwatch_api.dart';
import 'sync/freshness_guard.dart';
import 'privacy/temp_exports.dart';
import 'transit/transit_pack.dart';

/// Opens the databases, wires the services and starts the [SessionController] (phone app only; uses native plugins).
/// Moved out of `main.dart` unchanged so the order of start-up steps is exactly what it was.
Future<SessionController> bootSessionController() async {
  unawaited(getTemporaryDirectory().then(TempExports.sweep).then((_) {},
      onError: (Object e, StackTrace st) => CrashLog.recordError(
          'temp export sweep', e, st))); // leftovers of an interrupted share
  final db = await LocalCurbDb.open();
  final alarms = AlarmScheduler();
  await alarms.init(
      onResponse: PromptRouter.onResponse,
      onBackgroundResponse: curbNotificationBackgroundHandler);
  final controller = SessionController(
    db: db,
    profileRepo: DeviceProfileRepository(
        secrets: KeystoreSecretStore(), rows: SqfliteProfileRowStore(db.user)),
    fusion: PositioningFusionEngine(db: db),
    alarms: alarms,
    bridge: AutomotiveBridge(),
    api: CurbWatchApi(
        capStore: PrefsDailyCapStore(), serialStore: PrefsSerialStore()),
    bluetooth: BluetoothAutoPinService(),
    drift: GeoFencedMeterDriftGuard(notifier: alarms),
  );
  controller.transitPack = await TransitPack.open();
  await controller.init();
  // Saved data that could not be unlocked (lost key) or is locked (keystore down) is announced once, in plain words.
  final dbNotice = db.userDbNotice;
  if (dbNotice != null) controller.statusMessage = dbNotice;
  // The exact-alarm request opens a system settings page, so do it once per install; Settings > Alerts can ask again.
  unawaited(_askPermissionsOnce(db, alarms));
  return controller;
}

const _exactAskedKey = 'exact_alarm_asked';

Future<void> _askPermissionsOnce(LocalCurbDb db, AlarmScheduler alarms) async {
  try {
    final asked = await db.getSetting(_exactAskedKey) == '1';
    await alarms.requestPermissions(askExact: !asked);
    if (!asked) await db.setSetting(_exactAskedKey, '1');
  } catch (e, st) {
    CrashLog.recordError('start-up permissions', e,
        st); // alerts still work as inexact alarms; Settings can retry
  }
}
