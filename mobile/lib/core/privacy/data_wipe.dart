import 'network_ledger.dart';
import 'dart:io';

import '../diagnostics/crash_log.dart';
import '../diagnostics/safe_error.dart';
import 'photo_vault.dart';
import 'privacy_source.dart';

/// Side effects "Delete all my data" has to undo that live outside the database. The Settings section wires these to the
/// real services; tests pass fakes.
class WipeHooks {
  const WipeHooks({
    required this.stopBackgroundWork,
    required this.cancelAlarms,
    required this.endSession,
    required this.clearSecrets,
    required this.clearCrashLog,
    required this.resetInMemory,
    required this.wipeNativeData,
  });

  /// Turn off motion detection and cancel the WorkManager plate-watch task.
  final Future<void> Function() stopBackgroundWork;

  /// Cancel every scheduled notification and the ongoing "parked" notification.
  final Future<void> Function() cancelAlarms;

  /// End the active parking session without sending the departure pulse.
  final Future<void> Function() endSession;

  /// Forget keystore secrets (the profile lock secret).
  final Future<void> Function() clearSecrets;
  final Future<void> Function() clearCrashLog;

  /// Reset in-memory state (profile, settings flags, session) and redraw.
  final Future<void> Function() resetInMemory;

  /// Erase what the native side keeps by itself (Android: car, Bluetooth and motion queues; iOS: the four `cw.*` CarPlay keys).
  /// Must return true ONLY when the native side confirmed that nothing is left; false (or a throw) fails the step.
  /// Runs after [resetInMemory] because redrawing the map pushes nearby curbs to the car UI again.
  final Future<bool> Function() wipeNativeData;
}

/// The wipe finished its steps but data is still there (rows left in the database, or the native side could not confirm).
class WipeResidueException implements Exception {
  WipeResidueException(this.what);
  final String what;
  @override
  String toString() => 'WipeResidueException: $what';
}

class WipeReport {
  WipeReport({required this.done, required this.failed, required this.photosDeleted});
  final List<String> done;
  final Map<String, String> failed;
  final int photosDeleted;
  bool get ok => failed.isEmpty;
}

/// Wipes everything the user created. Every step runs even if an earlier one fails, so a single broken plugin cannot
/// leave the vault behind; failures are reported and logged (the crash log itself is cleared last).
class DataWiper {
  DataWiper({required this.source, required this.photos, required this.hooks, Future<Directory> Function()? tempDir}) : _tempDir = tempDir;
  final PrivacySource source;
  final PhotoVault photos;
  final WipeHooks hooks;
  final Future<Directory> Function()? _tempDir;

  /// Plain copies the app (or its camera/gallery picker and OCR step) leaves in the cache directory: dispute packets, CSV and
  /// data exports, the picker's copy of a photographed summons or receipt, and the OCR step's pre-processed image.
  static final tempPatterns = [
    RegExp(r'^dispute_.*\.pdf$'),
    RegExp(r'^curbwatch_vault\.csv$'),
    RegExp(r'^curbwatch_export_.*\.zip$'),
    RegExp(r'^curbwatch_fieldtest_.*\.json$'),
    RegExp(r'^ocr_\d+\.png$'),
    RegExp(r'^(image_picker|scaled)_.*\.(jpe?g|png|webp|heic)$', caseSensitive: false),
  ];

  Future<WipeReport> wipeAll() async {
    final done = <String>[];
    final failed = <String, String>{};
    var photoCount = 0;
    Future<void> step(String name, Future<void> Function() fn) async {
      try {
        await fn();
        done.add(name);
      } catch (e, st) {
        failed[name] = errorKind(e); // type only: never raw text, which can carry plates or URLs
        CrashLog.recordError('wipe: $name', e, st);
      }
    }

    await step('background work', hooks.stopBackgroundWork);
    await step('alarms and notifications', hooks.cancelAlarms);
    await step('parking session', hooks.endSession);
    await step('vault, history, profile and settings', () async {
      await source.wipeUserData();
      final left = await source.remainingUserRows(); // verify, do not assume
      if (left != 0) throw WipeResidueException('$left database rows remain');
    });
    await step('photos and photo key', () async => photoCount = await photos.deleteAll());
    await step('stored secrets', hooks.clearSecrets);
    await step('temporary exports', _deleteTempFiles);
    await step('app state', () async {
      await hooks.resetInMemory();
      NetworkLedger.instance.clear();
    });
    await step('native location queues', () async {
      if (!await hooks.wipeNativeData()) throw WipeResidueException('native data could not be confirmed empty');
    });
    await step('diagnostic log', hooks.clearCrashLog);
    return WipeReport(done: done, failed: failed, photosDeleted: photoCount);
  }

  Future<void> _deleteTempFiles() async {
    final fn = _tempDir;
    if (fn == null) return;
    final d = await fn();
    if (!d.existsSync()) return;
    Object? firstError;
    for (final e in d.listSync()) {
      if (e is! File) continue;
      final name = e.uri.pathSegments.last;
      if (!tempPatterns.any((p) => p.hasMatch(name))) continue;
      try {
        e.deleteSync();
      } catch (err) {
        firstError ??= err; // keep deleting the rest; report once at the end
      }
    }
    if (firstError != null) throw firstError;
  }
}
