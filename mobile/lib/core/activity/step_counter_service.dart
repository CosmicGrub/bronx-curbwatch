import 'dart:async';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import '../diagnostics/crash_log.dart';

/// Reads the phone's step sensor (Kotlin `StepCounterBridge`, channel `com.bronxcurbwatch/steps`). Foreground only: it is read
/// when the app opens or is resumed, never from the background. Off until the person turns "Count my steps" on.
class StepCounterService {
  StepCounterService({MethodChannel? channel}) : _c = channel ?? const MethodChannel(channelName);
  static const channelName = 'com.bronxcurbwatch/steps';
  final MethodChannel _c;

  Future<bool> isSupported() async {
    try {
      return await _c.invokeMethod<bool>('isSupported') ?? false;
    } on MissingPluginException { /* silent-ok: plugin absent on this platform or in tests; the feature is optional */
      return false;
    } on PlatformException catch (e, st) {
      CrashLog.recordError('step counter supported', e, st);
      return false;
    }
  }

  /// Asks for the activity-recognition permission (Android 10+). True when granted.
  Future<bool> ensurePermission() async {
    try {
      return (await Permission.activityRecognition.request()).isGranted;
    } catch (e, st) {
      CrashLog.recordError('step counter permission', e, st);
      return false;
    }
  }

  Future<bool> hasPermission() async {
    try {
      return await Permission.activityRecognition.isGranted;
    } catch (e, st) {
      CrashLog.recordError('step counter permission check', e, st);
      return false;
    }
  }

  /// Steps since the phone last restarted, or null when unavailable.
  Future<int?> readTotal() async {
    try {
      return await _c.invokeMethod<int>('readTotal');
    } on MissingPluginException { /* silent-ok: plugin absent on this platform or in tests; the feature is optional */
      return null;
    } on PlatformException catch (e, st) {
      CrashLog.recordError('step counter read', e, st);
      return null;
    }
  }
}
