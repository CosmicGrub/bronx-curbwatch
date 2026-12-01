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

  /// Tail of the single-flight write queue. Every write is chained behind the previous one, so concurrent callers
  /// (map redraw, API catch blocks, speed feed) can never interleave or drop entries.
  static Future<void> _queue = Future<void>.value();

  /// Longest single entry kept (chars). Longer messages/stacks are cut so one runaway error cannot flush the log.
  static const _maxEntryChars = 8 * 1024;

  static Future<void> record(String kind, String message, StackTrace? stack) {
    // Defence in depth: every message and stack is scrubbed of URLs / query strings (plates travel in query strings).
    var entry = '[${DateTime.now().toUtc().toIso8601String()}] $kind: ${scrubSensitive(message)}\n${scrubSensitive('${stack ?? ''}')}\n';
    if (entry.length > _maxEntryChars) entry = '${_safeCut(entry, _maxEntryChars)}...(cut)\n';
    entry += '---\n';
    final next = _queue.then((_) => _append(entry));
    _queue = next; // _append never throws, so the chain never breaks
    return next;
  }

  /// Cut at [max] chars without splitting a UTF-16 surrogate pair.
  static String _safeCut(String s, int max) {
    var end = max;
    if (end > 0 && end < s.length && (s.codeUnitAt(end - 1) & 0xFC00) == 0xD800) end--;
    return s.substring(0, end);
  }

  static File _rotated(File f) => File('${f.path}.1');

  static Future<void> _append(String entry) async {
    try {
      final f = await _f();
      // Rotate on an entry boundary: once the live file reaches half the cap it becomes ".1" (replacing the older one),
      // so total size stays <= _maxBytes and no entry is ever cut in half.
      if (f.existsSync() && f.lengthSync() >= _maxBytes ~/ 2) {
        final old = _rotated(f);
        if (old.existsSync()) old.deleteSync();
        f.renameSync(old.path);
      }
      await f.writeAsString(entry, mode: FileMode.append, flush: true);
    } catch (_) {
      // silent-ok: the logger cannot report its own failure (disk full, no plugin in a background isolate); the original error still surfaces via debugPrint/FlutterError.
    }
  }

  /// Completes when every write queued so far has finished (tests, [read], [share]).
  static Future<void> flush() => _queue;

  static Future<String> read() async {
    await _queue;
    final f = await _f();
    final old = _rotated(f);
    final head = old.existsSync() ? await old.readAsString() : '';
    final tail = f.existsSync() ? await f.readAsString() : '';
    return head + tail;
  }

  static Future<void> clear() async {
    await _queue;
    final f = await _f();
    if (f.existsSync()) await f.delete();
    final old = _rotated(f);
    if (old.existsSync()) await old.delete();
    final shared = File('${f.path}.share.txt');
    if (shared.existsSync()) await shared.delete();
  }

  static Future<bool> share() async {
    final text = await read();
    if (text.isEmpty) return false;
    final f = await _f();
    final out = File('${f.path}.share.txt');
    await out.writeAsString(text, flush: true);
    await Share.shareXFiles([XFile(out.path, mimeType: 'text/plain')], subject: 'Bronx CurbWatch diagnostics');
    return true;
  }
}
