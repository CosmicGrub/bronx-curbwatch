import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../../core/diagnostics/crash_log.dart';
import '../../core/fieldtest/field_test_probes.dart';
import '../../core/fieldtest/field_test_store.dart';
import '../../core/nav/live_feeds.dart';
import '../../core/session/session_controller.dart';
import '../../core/storage/device_profile_repository.dart' show KeystoreSecretStore;
import '../../core/storage/local_curb_db.dart';
import '../../core/storage/user_db_crypto.dart';

/// The real app behind the field test: settings-table storage and probes that read the live controller.
class DbFieldKv implements FieldKv {
  DbFieldKv(this.db);
  final LocalCurbDb db;
  @override
  Future<String?> get(String key) => db.getSetting(key);
  @override
  Future<void> set(String key, String value) => db.setSetting(key, value);
}

class LiveProbeEnv {
  LiveProbeEnv._();

  static ProbeEnv build(SessionController c, MediaQueryData media) => ProbeEnv(
        dbMode: () => c.db.userDbMode == UserDbMode.encrypted ? 'encrypted' : c.db.userDbMode.name,
        seedRevision: () => c.db.getSetting('seed_rev'),
        expectedSeedRevision: LocalCurbDb.bundledSeedRevision,
        secretRoundTrip: () async {
          const k = 'curbwatch.fieldtest.probe';
          final s = KeystoreSecretStore();
          final v = 'probe-${DateTime.now().microsecondsSinceEpoch}';
          try {
            await s.write(k, v);
            return await s.read(k) == v;
          } finally {
            await s.delete(k);
          }
        },
        window: () => {
          'widthDp': media.size.width,
          'heightDp': media.size.height,
          'pixelRatio': media.devicePixelRatio,
          'textScale': media.textScaler.scale(1.0),
          'landscape': media.orientation == Orientation.landscape,
          'hingeOrFold': media.displayFeatures.length,
          'twoPaneWidth': media.size.width >= 600,
        },
        notificationsEnabled: () async {
          try {
            return await FlutterLocalNotificationsPlugin().resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()?.areNotificationsEnabled();
          } catch (e, st) {
            CrashLog.recordError('field test notification check', e, st);
            return null;
          }
        },
        weatherName: () async => (await LiveFeeds().weatherOrNull(2))?.name,
        parity: () async {
          final list = c.nearby.take(25).toList();
          if (list.isEmpty) return null;
          var bad = 0;
          for (final n in list) {
            final v = await c.evaluateSegment(n.segment);
            if (v.verdict != n.verdict.verdict) bad++;
          }
          return (checked: list.length, mismatched: bad);
        },
        installIdAgeDays: () async {
          final born = int.tryParse(await c.db.getSetting('install_id_born') ?? '');
          if (born == null) return null;
          return DateTime.now().toUtc().difference(DateTime.fromMillisecondsSinceEpoch(born, isUtc: true)).inDays;
        },
      );

  /// A platform string for the report header, for example "Android 14 (SDK 34)".
  static String osVersion() => Platform.operatingSystemVersion;
}
