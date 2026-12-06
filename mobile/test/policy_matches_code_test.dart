import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The privacy policy is a promise. These checks tie its wording to the code and manifest so they cannot drift apart again.
void main() {
  final policy = File('../docs/PRIVACY_POLICY.md').readAsStringSync().toLowerCase();
  final manifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
  final state = File('android/app/src/main/kotlin/com/bronxcurbwatch/auto/AutomotiveState.kt').readAsStringSync();

  test('every permission the manifest asks for is named in the policy', () {
    // permission -> words the policy must contain for it
    const words = <String, String>{
      'ACCESS_COARSE_LOCATION': 'location',
      'ACCESS_FINE_LOCATION': 'location',
      'ACTIVITY_RECOGNITION': 'activity recognition',
      'com.google.android.gms.permission.ACTIVITY_RECOGNITION': 'activity recognition',
      'BLUETOOTH_CONNECT': 'bluetooth',
      'BLUETOOTH': 'bluetooth',
      'ACCESS_WIFI_STATE': 'wi-fi state',
      'CHANGE_WIFI_STATE': 'change wi-fi state',
      'NEARBY_WIFI_DEVICES': 'nearby wi-fi devices',
      'POST_NOTIFICATIONS': 'notifications',
      'SCHEDULE_EXACT_ALARM': 'exact alarms',
      'USE_EXACT_ALARM': 'exact alarms',
      'VIBRATE': 'vibrate',
      'USE_BIOMETRIC': 'use biometric',
      'WAKE_LOCK': 'wake lock',
      'RECEIVE_BOOT_COMPLETED': 'boot-completed',
      'INTERNET': 'internet',
      'ACCESS_NETWORK_STATE': 'network state',
      'FOREGROUND_SERVICE': 'foreground service',
      'FOREGROUND_SERVICE_LOCATION': 'foreground-service location',
      'FOREGROUND_SERVICE_SHORT_SERVICE': 'foreground service',
      'READ_STEPS': 'read steps',
      'androidx.car.app.MAP_TEMPLATES': 'android auto',
      'androidx.car.app.ACCESS_SURFACE': 'android auto',
    };
    final declared = RegExp(r'<uses-permission[^>]*android:name="(?:android\.permission\.(?:health\.)?|)([\w.]+)"').allMatches(manifest).map((m) => m.group(1)!).toSet();
    expect(declared, isNotEmpty);
    final missing = <String>[];
    for (final p in declared) {
      final w = words[p];
      if (w == null) {
        missing.add('$p (no policy keyword registered: add it to this test AND the policy)');
      } else if (!policy.contains(w)) {
        missing.add('$p (policy lacks "$w")');
      }
    }
    expect(missing, isEmpty);
  });

  test('car hand-off data expires in code exactly as the policy says (2 hours), and the parked spot is not time-limited', () {
    expect(state.contains('MAX_CURB_AGE_MS = 2 * 60 * 60_000L'), isTrue);
    expect(policy.contains('forgotten automatically after 2 hours'), isTrue);
    expect(state.contains('remove(K_CURBS).remove(K_USER).remove(K_AT)'), isTrue, reason: 'stale data must leave the disk, not just memory');
    expect(state.contains('else p.remove(K_USER)'), isTrue, reason: 'a push without a position must not keep the old one');
  });

  test('the queue limit in the policy matches the code (30 minutes)', () {
    expect(state.contains('MAX_PENDING_AGE_MS = 30 * 60_000L'), isTrue);
    expect(policy.contains('at most 30 minutes'), isTrue);
  });

  test('the policy states what the code does about the clipboard and the car-stereo address', () {
    expect(policy.contains('clipboard'), isTrue);
    expect(policy.contains('bluetooth address'), isTrue);
    expect(policy.contains('not in the encrypted database'), isTrue);
  });

  test('address search is described as text-only', () {
    expect(policy.contains('address search sends only the text you type'), isTrue);
  });
}
