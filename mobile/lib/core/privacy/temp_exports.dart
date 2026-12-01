import 'dart:io';

import '../diagnostics/crash_log.dart';
import 'data_wipe.dart';

/// Plain-text copies the app writes to the cache directory only so the share sheet can read them (dispute PDF, vault CSV,
/// data export zip). They are removed right after the share call returns and swept again on every launch.
class TempExports {
  TempExports._();

  /// Delete [f] if it exists. Never throws.
  static Future<void> deleteAfterShare(File f) async {
    try {
      if (f.existsSync()) await f.delete();
    } catch (e, st) {
      CrashLog.recordError('temp export cleanup', e, st);
    }
  }

  /// Delete leftovers matching the export file names in [dir]. Returns how many were removed. Never throws.
  static Future<int> sweep(Directory dir) async {
    var n = 0;
    try {
      if (!dir.existsSync()) return 0;
      for (final e in dir.listSync()) {
        if (e is File && DataWiper.tempPatterns.any((p) => p.hasMatch(e.uri.pathSegments.last))) {
          e.deleteSync();
          n++;
        }
      }
    } catch (e, st) {
      CrashLog.recordError('temp export sweep', e, st);
    }
    return n;
  }
}
