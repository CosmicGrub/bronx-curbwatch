import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import '../diagnostics/crash_log.dart';

/// Payload keys are the contract shared with Kotlin (`AutomotiveState.kt`) and Swift (`CarPlaySceneDelegate.swift`).
class CarCurbPayload {
  const CarCurbPayload({
    required this.segmentId,
    required this.oppositeSegmentId,
    required this.title,
    required this.subtitle,
    required this.detail,
    required this.lat,
    required this.lng,
    required this.distanceM,
    required this.verdict,
    required this.sideName,
    required this.oppositeSideName,
  });

  final String segmentId;
  final String? oppositeSegmentId;
  final String title;
  final String subtitle;
  final String detail;
  final double lat;
  final double lng;
  final double distanceM;
  final String verdict; // allowed | restricted | forbidden
  final String sideName;
  final String oppositeSideName;

  Map<String, Object?> toMap() => {
        'segmentId': segmentId,
        if (oppositeSegmentId != null) 'oppositeSegmentId': oppositeSegmentId,
        'title': title,
        'subtitle': subtitle,
        'detail': detail,
        'lat': lat,
        'lng': lng,
        'distanceM': distanceM,
        'verdict': verdict,
        'sideName': sideName,
        'oppositeSideName': oppositeSideName,
      };
}

class CarSessionPayload {
  const CarSessionPayload({
    required this.segmentId,
    required this.title,
    required this.sideName,
    required this.oppositeSideName,
    required this.statusLine,
    required this.lat,
    required this.lng,
    this.expiresAtMs,
  });

  final String segmentId;
  final String title;
  final String sideName;
  final String oppositeSideName;
  final String statusLine;
  final double lat;
  final double lng;
  final int? expiresAtMs;

  Map<String, Object?> toMap() => {
        'active': true,
        'segmentId': segmentId,
        'title': title,
        'sideName': sideName,
        'oppositeSideName': oppositeSideName,
        'statusLine': statusLine,
        'lat': lat,
        'lng': lng,
        if (expiresAtMs != null) 'expiresAtMs': expiresAtMs,
      };
}

typedef SegmentAction = Future<void> Function(String segmentId);
typedef FlipAction = Future<void> Function(String segmentId, String? oppositeSegmentId, String mode);

/// Dart side of channel `com.bronxcurbwatch/automotive` (Android Auto + CarPlay).
class AutomotiveBridge {
  AutomotiveBridge({MethodChannel? channel, bool Function()? hasNativeSide})
      : _c = channel ?? const MethodChannel('com.bronxcurbwatch/automotive'),
        _hasNativeSide = hasNativeSide ?? _platformHasNativeSide;

  /// Android and iOS both ship the native half of this channel; web, desktop and tests do not.
  static bool _platformHasNativeSide() => !kIsWeb && (defaultTargetPlatform == TargetPlatform.android || defaultTargetPlatform == TargetPlatform.iOS);

  static const channelName = 'com.bronxcurbwatch/automotive';

  final MethodChannel _c;
  final bool Function() _hasNativeSide;

  SegmentAction? _onParkHere;
  SegmentAction? _onRouteToCurb;
  SegmentAction? _onDeparture;
  FlipAction? _onFlip;
  void Function(bool connected, String surface)? _onCarConnected;

  bool carConnected = false;
  String carSurface = 'none';

  void attach({
    required SegmentAction onParkHere,
    required SegmentAction onRouteToCurb,
    required FlipAction onFlipSide,
    required SegmentAction onDeparture,
    void Function(bool connected, String surface)? onCarConnected,
  }) {
    _onParkHere = onParkHere;
    _onRouteToCurb = onRouteToCurb;
    _onFlip = onFlipSide;
    _onDeparture = onDeparture;
    _onCarConnected = onCarConnected;
    _c.setMethodCallHandler((call) => _handle(call.method, (call.arguments as Map?)?.cast<Object?, Object?>() ?? const {}));
  }

  Future<Object?> _handle(String method, Map<Object?, Object?> a) async {
    final id = a['segmentId'] as String?;
    switch (method) {
      case 'onParkHere':
        if (id != null) await _onParkHere?.call(id);
      case 'onRouteToCurb':
        if (id != null) await _onRouteToCurb?.call(id);
      case 'onDeparture':
        if (id != null) await _onDeparture?.call(id);
      case 'onFlipSide':
        if (id != null) await _onFlip?.call(id, a['oppositeSegmentId'] as String?, (a['mode'] as String?) ?? 'preview');
      case 'onCarConnected':
        carConnected = (a['connected'] as bool?) ?? false;
        carSurface = (a['surface'] as String?) ?? 'none';
        _onCarConnected?.call(carConnected, carSurface);
      default:
        throw MissingPluginException('Unknown automotive callback $method');
    }
    return null;
  }

  Future<bool> ping() async {
    try {
      return await _c.invokeMethod<String>('ping') == 'ok';
    } on MissingPluginException { /* silent-ok: plugin absent on this platform or in tests; the feature is optional */
      return false;
    } on PlatformException catch (e, st) { CrashLog.recordError('automotive bridge', e, st);
      return false;
    }
  }

  Future<void> pushCurbs(List<CarCurbPayload> curbs, {double? userLat, double? userLng}) async {
    try {
      await _c.invokeMethod<void>('updateNearbyCurbs', {
        'curbs': [for (final c in curbs.take(12)) c.toMap()],
        if (userLat != null) 'userLat': userLat,
        if (userLng != null) 'userLng': userLng,
      });
    } on MissingPluginException { /* silent-ok: plugin absent on this platform or in tests; the feature is optional */
      // platform without a car surface (tests, desktop)
    } on PlatformException catch (e, st) { CrashLog.recordError('automotive bridge', e, st);
      // the car UI is best-effort
    }
  }

  Future<void> pushSession(CarSessionPayload? s) async {
    try {
      await _c.invokeMethod<void>('updateSession', s?.toMap() ?? {'active': false});
    } on MissingPluginException { /* silent-ok: plugin absent on this platform or in tests; the feature is optional */
      // ignore
    } on PlatformException catch (e, st) { CrashLog.recordError('automotive bridge', e, st);
      // ignore
    }
  }

  /// "Delete all my data": clears what the native side keeps on its own (last map position, nearby curbs, parked session,
  /// queued car/Bluetooth/motion events, the chosen car stereo). Never throws.
  ///
  /// Returns true ONLY when the native side confirmed that every store is empty (Android: synchronous commit plus a re-read
  /// of each preferences file; iOS: all four `cw.*` keys gone). An error, a native "false", or a missing handler on a platform
  /// that has native data (Android or iOS) is false, so the wipe cannot claim success while location queues remain. A
  /// missing handler on web, desktop and in tests is true: there is no native storage there.
  Future<bool> wipeNativeData() async {
    try {
      return await _c.invokeMethod<bool>('wipeLocalData') == true;
    } on MissingPluginException { /* silent-ok: plugin absent on this platform or in tests; the feature is optional */
      return !_hasNativeSide();
    } on PlatformException catch (e, st) { CrashLog.recordError('automotive bridge', e, st);
      return false;
    }
  }

  /// Run actions the car UI queued while Flutter was not running.
  Future<int> drainPending() async {
    try {
      final r = await _c.invokeListMethod<Map<Object?, Object?>>('drainPendingActions') ?? const [];
      for (final item in r) {
        final method = item['method'] as String?;
        final args = (item['args'] as Map?)?.cast<Object?, Object?>() ?? const {};
        if (method != null) await _handle(method, args);
      }
      return r.length;
    } on MissingPluginException { /* silent-ok: plugin absent on this platform or in tests; the feature is optional */
      return 0;
    } on PlatformException catch (e, st) { CrashLog.recordError('automotive bridge', e, st);
      return 0;
    }
  }
}
