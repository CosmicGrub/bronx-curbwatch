import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// Local-only crash log. Nothing is uploaded: the user chooses whether to share the file (Settings).
class CrashLog {
  CrashLog._();
  static const _maxBytes = 200 * 1024;
  static File? _file;

  static Future<File> _f() async {
    final existing = _file;
    if (existing != null) return existing;
    final dir = await getApplicationSupportDirectory();
    return _file = File('${dir.path}/curbwatch_diagnostics.txt');
  }

  /// Route Flutter and platform errors into the log (and still print them).
  static void install() {
    final previous = FlutterError.onError;
    FlutterError.onError = (details) {
      record('FlutterError', details.exceptionAsString(), details.stack);
      previous?.call(details);
    };
    PlatformDispatcher.instance.onError = (error, stack) {
      record('Uncaught', '$error', stack);
      return false;
    };
  }

  static Future<void> record(String kind, String message, StackTrace? stack) async {
    try {
      final f = await _f();
      final entry = '[${DateTime.now().toUtc().toIso8601String()}] $kind: $message\n${stack ?? ''}\n---\n';
      var existing = f.existsSync() ? await f.readAsString() : '';
      existing += entry;
      if (existing.length > _maxBytes) existing = existing.substring(existing.length - _maxBytes);
      await f.writeAsString(existing, flush: true);
    } catch (_) {}
  }

  static Future<String> read() async {
    final f = await _f();
    return f.existsSync() ? f.readAsString() : '';
  }

  static Future<void> clear() async {
    final f = await _f();
    if (f.existsSync()) await f.delete();
  }

  static Future<bool> share() async {
    final f = await _f();
    if (!f.existsSync()) return false;
    await Share.shareXFiles([XFile(f.path, mimeType: 'text/plain')], subject: 'Bronx CurbWatch diagnostics');
    return true;
  }
}
