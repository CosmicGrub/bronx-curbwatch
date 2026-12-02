import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show Color;
import 'package:geolocator/geolocator.dart';

import 'nav_strings.dart';

/// Keeps turn-by-turn guidance receiving GPS fixes with the screen off or the app in the background (Android only).
///
/// There is no second tracker and no custom channel: geolocator's own `GeolocatorLocationService` (declared with
/// `foregroundServiceType="location"`) is promoted to a foreground service when a position stream is opened with a
/// `ForegroundNotificationConfig`. The service therefore lives exactly as long as the guidance stream subscription,
/// which `NavController` opens when guiding starts and cancels on end, arrival and dispose. Geolocator reference
/// counts listeners natively, so overlapping streams are safe. Positions never leave the phone: this only keeps the
/// existing on-device stream alive and posts a local ongoing notification.
class ForegroundLocation {
  ForegroundLocation({bool Function()? supported}) : _supported = supported ?? (() => !kIsWeb && defaultTargetPlatform == TargetPlatform.android);

  static final ForegroundLocation instance = ForegroundLocation();
  final bool Function() _supported;

  /// English defaults (the words themselves live in the ARB files as navNotif*); pass [NavStrings] to localise.
  static String get title => NavStrings.english.notificationTitle;
  static String get text => NavStrings.english.notificationText;
  static String get channelName => NavStrings.english.notificationChannel;
  static const notificationColor = Color(0xFF2E5E8C); // calm slate blue, deliberately not white

  /// Location settings for the guidance stream. Off Android this is the plain [LocationSettings].
  LocationSettings guidanceSettings({LocationAccuracy accuracy = LocationAccuracy.bestForNavigation, int distanceFilter = 3, NavStrings? strings}) {
    final st = strings ?? NavStrings.english;
    if (!_supported()) return LocationSettings(accuracy: accuracy, distanceFilter: distanceFilter);
    return AndroidSettings(
      accuracy: accuracy,
      distanceFilter: distanceFilter,
      foregroundNotificationConfig: ForegroundNotificationConfig(
        notificationTitle: st.notificationTitle,
        notificationText: st.notificationText,
        notificationChannelName: st.notificationChannel,
        notificationIcon: const AndroidResource(name: 'ic_stat_parking', defType: 'drawable'),
        setOngoing: true,
        color: notificationColor,
      ),
    );
  }
}
