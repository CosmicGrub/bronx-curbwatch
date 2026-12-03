import 'dart:async';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import '../diagnostics/crash_log.dart';

class BtDevice {
  const BtDevice({required this.name, required this.address, required this.isCarAudio});
  final String name;
  final String address;
  final bool isCarAudio;
}

enum BtEventType { connected, disconnected }

class BtEvent {
  const BtEvent({required this.type, required this.address, required this.at, this.lat, this.lng, this.accuracyM});
  final BtEventType type;
  final String address;
  final DateTime at; // real instant
  final double? lat;
  final double? lng;
  final double? accuracyM;

  static BtEvent? fromMap(Map<Object?, Object?> m) {
    final t = m['type'] as String?;
    final addr = m['address'] as String?;
    if (t == null || addr == null) return null;
    return BtEvent(
      type: t == 'disconnected' ? BtEventType.disconnected : BtEventType.connected,
      address: addr,
      at: DateTime.fromMillisecondsSinceEpoch((m['timestampMs'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch, isUtc: true),
      lat: (m['lat'] as num?)?.toDouble(),
      lng: (m['lng'] as num?)?.toDouble(),
      accuracyM: (m['accuracyM'] as num?)?.toDouble(),
    );
  }
}

/// Car-stereo auto-pin. The native `BluetoothAclReceiver` captures ACL connect/disconnect for the chosen
/// device even when the app is not running and queues the event (time and device only: it holds no background
/// location permission and reads no position); this class subscribes to live events and drains anything queued
/// while Dart was away.
///   disconnect  => "I just parked": the position is read in the FOREGROUND (SessionController.resolvePendingCarStop),
///                  pinned at once when fresh (3 min), otherwise offered as "Park here?"
///   reconnect   => departure pulse: end the session / notify the community counter
class BluetoothAutoPinService {
  BluetoothAutoPinService({MethodChannel? channel}) : _c = channel ?? const MethodChannel('com.bronxcurbwatch/bluetooth');

  final MethodChannel _c;
  final StreamController<BtEvent> _events = StreamController.broadcast();
  bool _started = false;

  Stream<BtEvent> get events => _events.stream;

  Future<bool> ensurePermission() async {
    final s = await Permission.bluetoothConnect.request();
    return s.isGranted;
  }

  Future<List<BtDevice>> bondedDevices() async {
    try {
      final r = await _c.invokeListMethod<Map<Object?, Object?>>('listBondedDevices') ?? const [];
      return [
        for (final m in r)
          BtDevice(name: m['name'] as String? ?? 'Unknown', address: m['address'] as String, isCarAudio: (m['isCarAudio'] as bool?) ?? false),
      ];
    } on MissingPluginException { /* silent-ok: plugin absent on this platform or in tests; the feature is optional */
      return const [];
    } on PlatformException catch (e, st) { CrashLog.recordError('bluetooth auto pin service', e, st);
      return const [];
    }
  }

  Future<void> setTarget(String? address) async {
    try {
      await _c.invokeMethod<void>('setTargetDevice', {'address': address});
    } on MissingPluginException { /* silent-ok: plugin absent on this platform or in tests; the feature is optional */
      // not on Android
    }
  }

  Future<String?> target() async {
    try {
      return await _c.invokeMethod<String>('getTargetDevice');
    } on MissingPluginException { /* silent-ok: plugin absent on this platform or in tests; the feature is optional */
      return null;
    }
  }

  Future<void> start() async {
    if (_started) return;
    _started = true;
    _c.setMethodCallHandler((call) async {
      if (call.method == 'onBluetoothEvent') {
        final e = BtEvent.fromMap((call.arguments as Map).cast<Object?, Object?>());
        if (e != null) _events.add(e);
      }
      return null;
    });
    try {
      final queued = await _c.invokeListMethod<Map<Object?, Object?>>('drainEvents') ?? const [];
      for (final m in queued) {
        final e = BtEvent.fromMap(m);
        if (e != null) _events.add(e);
      }
    } on MissingPluginException { /* silent-ok: plugin absent on this platform or in tests; the feature is optional */
      // not on Android
    }
  }

  Future<void> dispose() async {
    _c.setMethodCallHandler(null);
    await _events.close();
  }
}
