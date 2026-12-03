import 'dart:async';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import '../diagnostics/crash_log.dart';
import 'parking_detector.dart';

/// Dart side of channel `com.bronxcurbwatch/activity` (Kotlin `ActivityTransitionReceiver` +
/// Google Play services Activity Recognition Transition API).
///
/// Native methods: `start` (-> bool), `stop`, `isSupported` (-> bool), `drainEvents` (-> list of maps).
/// Native -> Dart: `onActivityTransition` with the map parsed by [ActivityTransition.fromMap].
///
/// On-device only: the OS reports "in vehicle / walking / still" transitions to this app; nothing is
/// uploaded and no continuous GPS tracking is started.
class ActivityRecognitionService {
  ActivityRecognitionService({MethodChannel? channel}) : _c = channel ?? const MethodChannel(channelName);

  static const channelName = 'com.bronxcurbwatch/activity';

  final MethodChannel _c;
  final StreamController<ActivityTransition> _events = StreamController.broadcast();
  bool _listening = false;

  Stream<ActivityTransition> get events => _events.stream;

  /// Runtime permission (Android 10+). Returns true when granted. The wording shown to the user is in Settings.
  Future<bool> ensurePermission() async {
    try {
      final s = await Permission.activityRecognition.request();
      return s.isGranted;
    } catch (e, st) {
      unawaited(CrashLog.record('activity recognition', 'permission request failed: $e', st));
      return false;
    }
  }

  Future<bool> hasPermission() async {
    try {
      return await Permission.activityRecognition.isGranted;
    } catch (e, st) {
      unawaited(CrashLog.record('activity recognition', 'permission check failed: $e', st));
      return false;
    }
  }

  Future<bool> isSupported() async {
    try {
      return await _c.invokeMethod<bool>('isSupported') ?? false;
    } on MissingPluginException { /* silent-ok: plugin absent on this platform or in tests; the feature is optional */
      return false;
    } on PlatformException catch (e, st) {
      unawaited(CrashLog.record('activity recognition', 'isSupported failed: $e', st));
      return false;
    }
  }

  /// Register for transitions. False when the permission is missing or Play services are unavailable.
  Future<bool> start() async {
    _listen();
    try {
      return await _c.invokeMethod<bool>('start') ?? false;
    } on MissingPluginException { /* silent-ok: plugin absent on this platform or in tests; the feature is optional */
      return false;
    } on PlatformException catch (e, st) {
      unawaited(CrashLog.record('activity recognition', 'start failed: $e', st));
      return false;
    }
  }

  Future<void> stop() async {
    try {
      await _c.invokeMethod<void>('stop');
    } on MissingPluginException { /* silent-ok: plugin absent on this platform or in tests; the feature is optional */
      // not on Android
    } on PlatformException catch (e, st) {
      unawaited(CrashLog.record('activity recognition', 'stop failed: $e', st));
    }
  }

  /// Subscribe to live events and replay anything the receiver queued while Flutter was not running.
  Future<int> attachAndDrain() async {
    _listen();
    try {
      final queued = await _c.invokeListMethod<Map<Object?, Object?>>('drainEvents') ?? const [];
      var n = 0;
      for (final m in queued) {
        final e = ActivityTransition.fromMap(m);
        if (e != null && !_events.isClosed) {
          _events.add(e);
          n++;
        }
      }
      return n;
    } on MissingPluginException { /* silent-ok: plugin absent on this platform or in tests; the feature is optional */
      return 0;
    } on PlatformException catch (e, st) {
      unawaited(CrashLog.record('activity recognition', 'drain failed: $e', st));
      return 0;
    }
  }

  void _listen() {
    if (_listening) return;
    _listening = true;
    _c.setMethodCallHandler((call) async {
      if (call.method == 'onActivityTransition') {
        final a = call.arguments;
        if (a is Map) {
          final e = ActivityTransition.fromMap(a.cast<Object?, Object?>());
          if (e != null && !_events.isClosed) _events.add(e);
        }
      }
      return null;
    });
  }

  Future<void> dispose() async {
    _c.setMethodCallHandler(null);
    await _events.close();
  }
}
