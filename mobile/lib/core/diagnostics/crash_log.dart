import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'safe_error.dart';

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

  /// Test hook: write the log to [f] instead of the app-support directory.
  @visibleForTesting
  static void useFileForTesting(File? f) => _file = f;

  /// True for plain connectivity failures (offline, DNS, timeout). Those are expected on a phone and are not bugs,
  /// so [recordError] keeps them out of the log instead of filling it every time the user is in a tunnel.
  static bool isOfflineError(Object e) =>
      e is SocketException || e is TimeoutException || e.runtimeType.toString() == 'ClientException' || e.runtimeType.toString() == '_ClientSocketException';

  /// Fire-and-forget form of [record] for catch blocks: `CrashLog.recordError('311 lookup', e, st)`.
  /// Never throws, never awaits, skips plain connectivity failures.
  static void recordError(String kind, Object error, StackTrace? stack) {
    if (isOfflineError(error)) return;
    unawaited(record(kind, safeErrorText(error), stack));
  }

  static Future<void> record(String kind, String message, StackTrace? stack) async {
    try {
      final f = await _f();
      // Defence in depth: every message and stack is scrubbed of URLs / query strings (plates travel in query strings).
      final entry = '[${DateTime.now().toUtc().toIso8601String()}] $kind: ${scrubSensitive(message)}\n${scrubSensitive('${stack ?? ''}')}\n---\n';
      var existing = f.existsSync() ? await f.readAsString() : '';
      existing += entry;
      if (existing.length > _maxBytes) existing = existing.substring(existing.length - _maxBytes);
      await f.writeAsString(existing, flush: true);
    } catch (_) {
      // silent-ok: the logger cannot report its own failure (disk full, no plugin in a background isolate); the original error still surfaces via debugPrint/FlutterError.
    }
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
