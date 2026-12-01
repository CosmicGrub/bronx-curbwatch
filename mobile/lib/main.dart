// ignore_for_file: deprecated_member_use
import 'dart:async';

import 'package:flutter/material.dart';

import 'core/automotive/automotive_bridge.dart';
import 'core/diagnostics/crash_log.dart';
import 'core/location/bluetooth_auto_pin_service.dart';
import 'core/location/meter_drift_guard.dart';
import 'core/location/positioning_fusion_engine.dart';
import 'core/notifications/alarm_scheduler.dart';
import 'core/session/session_controller.dart';
import 'core/storage/device_profile_repository.dart';
import 'core/storage/local_curb_db.dart';
import 'core/sync/curbwatch_api.dart';
import 'core/theme/app_theme.dart';
import 'features/map/bronx_map_screen.dart';

/// Instant boot: paint a themed shell in the first frame, then open the databases and wire services behind it.
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  CrashLog.install();
  runApp(const CurbWatchApp());
}

class CurbWatchApp extends StatelessWidget {
  const CurbWatchApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Bronx CurbWatch',
        debugShowCheckedModeBanner: false,
        // English only for now; add locales here when localisation begins.
        locale: const Locale('en', 'US'),
        supportedLocales: const [Locale('en', 'US')],
        theme: buildAppTheme(),
        home: const _Bootstrap(),
      );
}

class _Bootstrap extends StatefulWidget {
  const _Bootstrap();
  @override
  State<_Bootstrap> createState() => _BootstrapState();
}

class _BootstrapState extends State<_Bootstrap> {
  late final Future<SessionController> _future = _boot();

  Future<SessionController> _boot() async {
    final db = await LocalCurbDb.open();
    final alarms = AlarmScheduler();
    await alarms.init();
    final controller = SessionController(
      db: db,
      profileRepo: DeviceProfileRepository(secrets: KeystoreSecretStore(), rows: SqfliteProfileRowStore(db.user)),
      fusion: PositioningFusionEngine(db: db),
      alarms: alarms,
      bridge: AutomotiveBridge(),
      api: CurbWatchApi(),
      bluetooth: BluetoothAutoPinService(),
      drift: GeoFencedMeterDriftGuard(notifier: alarms),
    );
    await controller.init();
    unawaited(alarms.requestPermissions());
    return controller;
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<SessionController>(
        future: _future,
        builder: (context, snap) {
          if (snap.hasData) return BronxMapScreen(controller: snap.data!);
          if (snap.hasError) {
            return Scaffold(
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.error_outline, size: 48, color: CurbColors.forbidden),
                    const SizedBox(height: 12),
                    const Text('CurbWatch could not start', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 8),
                    Text('${snap.error}', textAlign: TextAlign.center),
                  ]),
                ),
              ),
            );
          }
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        },
      );
}
