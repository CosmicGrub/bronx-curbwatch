import 'dart:ui' show Color;
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';

import 'package:bronx_curbwatch/core/nav/foreground_location.dart';

void main() {
  test('Android: guidance stream carries a calm, silent-channel, ongoing foreground notification', () {
    final s = ForegroundLocation(supported: () => true).guidanceSettings();
    expect(s, isA<AndroidSettings>());
    final a = s as AndroidSettings;
    expect(a.accuracy, LocationAccuracy.bestForNavigation);
    expect(a.distanceFilter, 3);
    final n = a.foregroundNotificationConfig!;
    expect(n.notificationTitle, ForegroundLocation.title);
    expect(n.notificationText, ForegroundLocation.text);
    expect(n.setOngoing, isTrue);
    expect(n.enableWakeLock, isFalse);
    expect(n.color, isNot(const Color(0xFFFFFFFF)));
    expect(n.notificationIcon.defType, 'drawable');
  });

  test('other platforms: plain settings, no foreground service', () {
    final s = ForegroundLocation(supported: () => false).guidanceSettings(distanceFilter: 5);
    expect(s, isNot(isA<AndroidSettings>()));
    expect(s.distanceFilter, 5);
  });
}
