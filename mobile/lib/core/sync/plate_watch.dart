import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:sqflite/sqflite.dart';
import 'package:workmanager/workmanager.dart';

import '../diagnostics/crash_log.dart';
import '../diagnostics/safe_error.dart';
import '../notifications/prompt_notifier.dart';
import '../storage/device_profile_repository.dart';
import '../storage/sqlcipher_gateway.dart';
import 'nyc_open_data.dart';

/// Opt-in background plate watch (R10).
///
/// About every 12 hours Android WorkManager runs [plateWatchCallbackDispatcher] in a background isolate.
/// It looks up the saved plate on data.cityofnewyork.us (the only host that ever sees the plate), compares
/// open summons numbers with the set already seen, and notifies only about NEW ones.
///
/// Honest limits: WorkManager periodic work is best effort. Doze, App Standby buckets, battery savers and
/// vendor task killers can delay or skip runs; 12 hours is a floor between runs, not a promise. The
/// dataset itself lags the city's ticket system, so a new ticket can appear days after it is issued.

const plateWatchUniqueName = 'curbwatch-plate-watch';
const plateWatchTaskName = 'curbwatch.plateWatch';
const plateWatchSettingKey = 'plate_watch';
const plateLookupConsentKey = 'plate_lookup_ok';
const plateWatchSeenKey = 'plate_watch_seen_json';
const plateWatchLastRunKey = 'plate_watch_last_run';
const plateWatchPeriod = Duration(hours: 12);

/// Result of comparing the latest lookup with what was already seen.
class PlateWatchDiffResult {
  const PlateWatchDiffResult({required this.newOpen, required this.nextSeenJson, required this.baselined});
  final List<OpenSummons> newOpen;
  final String nextSeenJson;

  /// True when this run only recorded a baseline (first run, or the plate changed): never notifies.
  final bool baselined;
}

/// Pure diff logic: which open summonses are new. Unit-tested.
class PlateWatchDiff {
  PlateWatchDiff._();

  static const maxSeen = 500;

  /// [plateKey] identifies the watched plate (`NY:ABC1234`). A missing, corrupt or different stored
  /// state is treated as a first run: everything currently open is recorded silently so the user is not
  /// flooded with old tickets.
  static PlateWatchDiffResult diff({required String plateKey, required String? storedJson, required List<OpenSummons> current}) {
    final open = <String>[];
    final openSet = <String>{};
    for (final s in current) {
      if (s.isOpen && openSet.add(s.summonsNumber)) open.add(s.summonsNumber);
    }
    final stored = _parse(storedJson);
    if (stored == null || stored.plate != plateKey) {
      return PlateWatchDiffResult(newOpen: const [], nextSeenJson: _encode(plateKey, open), baselined: true);
    }
    final seen = stored.seen.toSet();
    final fresh = [for (final s in current) if (s.isOpen && !seen.contains(s.summonsNumber)) s];
    // de-duplicate by number, keep the first occurrence
    final uniq = <String>{};
    final newOpen = [for (final s in fresh) if (uniq.add(s.summonsNumber)) s];
    final merged = [...stored.seen, ...open.where((n) => !seen.contains(n))];
    final capped = merged.length > maxSeen ? merged.sublist(merged.length - maxSeen) : merged;
    return PlateWatchDiffResult(newOpen: newOpen, nextSeenJson: _encode(plateKey, capped), baselined: false);
  }

  static ({String plate, List<String> seen})? _parse(String? json) {
    if (json == null || json.isEmpty) return null;
    try {
      final m = jsonDecode(json);
      if (m is! Map || m['plate'] is! String || m['seen'] is! List) return null;
      return (plate: m['plate'] as String, seen: [for (final x in m['seen'] as List) '$x']);
    } catch (e, st) {
      CrashLog.recordError('plate watch seen list', e, st); // unreadable list: start fresh rather than fail the run
      return null;
    }
  }

  static String _encode(String plate, List<String> seen) => jsonEncode({'plate': plate, 'seen': seen});

  static String plateKey(String plate, String state) => '${state.toUpperCase()}:${NycOpenData.sanitizePlate(plate)}';
}

/// Everything the background run touches, injectable for tests.
abstract class PlateWatchEnv {
  Future<String?> getSetting(String key);
  Future<void> setSetting(String key, String value);
  Future<({String plate, String state})?> savedPlate();
  Future<List<OpenSummons>> lookup(String plate, String state);
  Future<void> notify(String title, String body);
  DateTime now();
}

enum PlateWatchOutcome {
  skippedDisabled,
  skippedNoConsent,
  skippedNoPlate,
  baselined,
  noNew,
  notified,

  /// HTTP 429: skip this cycle (the next run is about 12 h away); never retried on the short back-off schedule.
  rateLimited,

  /// Other permanent client errors (4xx except 408): retrying cannot help.
  rejected,

  /// New summonses exist but Android notifications are blocked: nothing is marked as seen, so the user is told once
  /// they allow notifications (instead of the ticket being swallowed). Not retried on the short schedule.
  notificationsBlocked,

  /// Transient failure (offline, timeout, 5xx): WorkManager may retry with back-off.
  failed,
}

/// Classifies a lookup exception. Pure and unit-tested.
PlateWatchOutcome classifyLookupError(Object e) {
  if (e is ArgumentError) return PlateWatchOutcome.skippedNoPlate; // bad plate / state: never retry
  final m = RegExp(r'plate lookup (\d{3})').firstMatch('$e');
  final code = m == null ? null : int.tryParse(m.group(1)!);
  if (code == 429) return PlateWatchOutcome.rateLimited;
  if (code != null && code >= 400 && code < 500 && code != 408) return PlateWatchOutcome.rejected;
  return PlateWatchOutcome.failed;
}

/// Plate letters/digits and a 2-letter state, or null when the saved plate cannot be looked up.
({String plate, String state})? validatedPlate(({String plate, String state})? saved) {
  if (saved == null) return null;
  final plate = NycOpenData.sanitizePlate(saved.plate);
  final state = saved.state.toUpperCase().replaceAll(RegExp(r'[^A-Z]'), '');
  if (plate.isEmpty || state.length != 2) return null;
  return (plate: plate, state: state);
}

class PlateWatchRunner {
  /// [canNotify] returns false when the OS blocks notifications (null = assume allowed).
  PlateWatchRunner(this.env, {this.canNotify});
  final PlateWatchEnv env;
  final Future<bool> Function()? canNotify;

  /// One watch cycle. Never throws. Network / API failures return [PlateWatchOutcome.failed] and leave the
  /// seen set untouched so the same summons is not lost.
  Future<PlateWatchOutcome> run() async {
    try {
      if (await env.getSetting(plateWatchSettingKey) != '1') return PlateWatchOutcome.skippedDisabled;
      if (await env.getSetting(plateLookupConsentKey) != '1') return PlateWatchOutcome.skippedNoConsent;
      final saved = validatedPlate(await env.savedPlate());
      if (saved == null) return PlateWatchOutcome.skippedNoPlate;

      final List<OpenSummons> current;
      try {
        current = await env.lookup(saved.plate, saved.state);
      } catch (e, st) {
        final o = classifyLookupError(e);
        unawaited(CrashLog.record('plate watch', 'lookup ${o.name} (${errorKind(e)})', st)); // never the exception text: it embeds the plate URL
        return o;
      }
      final r = PlateWatchDiff.diff(
        plateKey: PlateWatchDiff.plateKey(saved.plate, saved.state),
        storedJson: await env.getSetting(plateWatchSeenKey),
        current: current,
      );
      if (!r.baselined && r.newOpen.isNotEmpty && canNotify != null && !await canNotify!()) {
        return PlateWatchOutcome.notificationsBlocked; // keep them unseen: they are reported once notifications work again
      }
      // Persist before notifying: a crash after notify must not cause a duplicate on the next run.
      await env.setSetting(plateWatchSeenKey, r.nextSeenJson);
      await env.setSetting(plateWatchLastRunKey, env.now().toUtc().toIso8601String());
      if (r.baselined) return PlateWatchOutcome.baselined;
      if (r.newOpen.isEmpty) return PlateWatchOutcome.noNew;
      final t = PromptText.newSummonses(r.newOpen);
      await env.notify(t.title, t.body);
      return PlateWatchOutcome.notified;
    } catch (e, st) {
      unawaited(CrashLog.record('plate watch', 'run failed (${errorKind(e)})', st));
      return PlateWatchOutcome.failed;
    }
  }
}

/// Production environment: opens only the small user database (not the 34 MB seed pack) inside the
/// WorkManager isolate and reads the locked profile from the Keystore-backed store.
class _BackgroundEnv implements PlateWatchEnv {
  _BackgroundEnv(this._db, this._open, this._notifier);
  final Database _db;
  final NycOpenData _open;
  final PromptNotifier _notifier;

  static Future<_BackgroundEnv> create() async {
    final dir = await getDatabasesPath();
    final db = await openExistingUserDb(dir, KeystoreSecretStore()); // own connection (closing it must not close the app's); key from the Keystore, plaintext only if the app has not migrated yet
    var ok = false;
    try {
      final n = PromptNotifier();
      await n.initForBackground();
      final env = _BackgroundEnv(db, NycOpenData(), n);
      ok = true;
      return env;
    } finally {
      if (!ok) await db.close(); // do not leak the connection when notification setup fails; WorkManager retries the job
    }
  }

  @override
  Future<String?> getSetting(String key) async {
    final r = await _db.query('settings', where: 'k = ?', whereArgs: [key], limit: 1);
    return r.isEmpty ? null : r.first['v'] as String?;
  }

  @override
  Future<void> setSetting(String key, String value) =>
      _db.insert('settings', {'k': key, 'v': value}, conflictAlgorithm: ConflictAlgorithm.replace);

  @override
  Future<({String plate, String state})?> savedPlate() async {
    final repo = DeviceProfileRepository(secrets: KeystoreSecretStore(), rows: SqfliteProfileRowStore(_db));
    final prof = await repo.load();
    return prof.hasPlate ? (plate: prof.licensePlate, state: prof.plateState) : null;
  }

  @override
  Future<List<OpenSummons>> lookup(String plate, String state) => _open.lookupPlate(plate, state);

  @override
  Future<void> notify(String title, String body) => _notifier.showPlateWatch(title: title, body: body);

  @override
  DateTime now() => DateTime.now();
}

/// WorkManager entrypoint. Must be top-level and annotated so release builds keep it.
@pragma('vm:entry-point')
void plateWatchCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    if (task != plateWatchTaskName) return true;
    WidgetsFlutterBinding.ensureInitialized();
    final env = await _BackgroundEnv.create();
    try {
      final outcome = await PlateWatchRunner(env, canNotify: env._notifier.notificationsAllowed).run();
      // Retry (with WorkManager back-off) only for transient failures.
      return outcome != PlateWatchOutcome.failed;
    } finally {
      await env._db.close();
    }
  });
}

/// Registers / cancels the periodic job. Call from the Settings switch and once at app start when enabled.
class PlateWatchScheduler {
  PlateWatchScheduler({Workmanager? manager}) : _m = manager ?? Workmanager();
  final Workmanager _m;
  bool _initialised = false;

  Future<void> _init() async {
    if (_initialised) return;
    await _m.initialize(plateWatchCallbackDispatcher);
    _initialised = true;
  }

  /// Returns false when scheduling failed (for example on a platform without WorkManager).
  Future<bool> enable() async {
    try {
      await _init();
      await _m.registerPeriodicTask(
        plateWatchUniqueName,
        plateWatchTaskName,
        frequency: plateWatchPeriod,
        initialDelay: const Duration(hours: 1),
        constraints: Constraints(networkType: NetworkType.connected, requiresBatteryNotLow: true),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
        backoffPolicy: BackoffPolicy.exponential,
        backoffPolicyDelay: const Duration(minutes: 30),
      );
      return true;
    } catch (e, st) {
      unawaited(CrashLog.record('plate watch', 'enable failed (${errorKind(e)})', st));
      return false;
    }
  }

  Future<void> disable() async {
    try {
      await _init();
      await _m.cancelByUniqueName(plateWatchUniqueName);
    } catch (e, st) {
      unawaited(CrashLog.record('plate watch', 'disable failed (${errorKind(e)})', st));
    }
  }
}
