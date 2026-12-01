import 'package:flutter/services.dart';

import 'app_settings.dart';

/// Presentation helpers for units and clock format. Static because they are read from many widgets and from
/// notification text; [SettingsController] updates them on every change. Defaults reproduce the original output.
class DisplayFormat {
  DisplayFormat._();
  static UnitSystem units = UnitSystem.standard;
  static TimeFormat timeFormat = TimeFormat.h12;

  static void configure(AppSettings s) {
    units = s.units;
    timeFormat = s.timeFormat;
  }

  static void reset() => configure(AppSettings.defaults);

  static const double _ftPerM = 3.28084;

  /// A curb or vehicle length given in feet: "21 ft" or "6 m".
  static String length(double feet, {int decimals = 0}) =>
      units == UnitSystem.metric ? '${(feet / _ftPerM).toStringAsFixed(decimals)} m' : '${feet.toStringAsFixed(decimals)} ft';

  /// A distance given in metres: "120 m" (standard and metric) or, in imperial, "394 ft" (and "0.3 mi" from a quarter mile up).
  static String distance(double meters) {
    if (units != UnitSystem.imperial) return '${meters.round()} m';
    final ft = meters * _ftPerM;
    return ft >= 1320 ? '${(ft / 5280).toStringAsFixed(1)} mi' : '${ft.round()} ft';
  }

  /// Spoken form for screen readers ("120 meters", "394 feet").
  static String distanceSpoken(double meters) {
    if (units != UnitSystem.imperial) return '${meters.round()} meters';
    final ft = meters * _ftPerM;
    return ft >= 1320 ? '${(ft / 5280).toStringAsFixed(1)} miles' : '${ft.round()} feet';
  }

  /// Clock time: "5:05 PM" (12-hour, as before) or "17:05".
  static String clock(DateTime t) {
    final mm = t.minute.toString().padLeft(2, '0');
    if (timeFormat == TimeFormat.h24) return '${t.hour.toString().padLeft(2, '0')}:$mm';
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return '$h:$mm ${t.hour >= 12 ? 'PM' : 'AM'}';
  }
}

/// Parses what the user typed into the vehicle-length box (feet, or metres when [metric]) into feet, rounded to 0.1 ft so
/// the value shown is the value used. Returns null for anything that is not a finite number in the allowed range.
/// A value that is only out of range because the box shows one decimal of a metric limit (22.9 m for 75 ft) is accepted
/// and clamped, so the app never rejects a number it displayed itself.
double? parseVehicleLengthFt(String text, {required bool metric}) {
  final n = double.tryParse(text.trim().replaceAll(',', '.'));
  if (n == null || !n.isFinite) return null;
  final ft = metric ? n * 3.28084 : n;
  const slack = 0.2; // feet: half of the 0.1 m display step, rounded up
  if (ft < AppSettings.minVehicleFt - slack || ft > AppSettings.maxVehicleFt + slack) return null;
  return ((ft.clamp(AppSettings.minVehicleFt, AppSettings.maxVehicleFt)) * 10).round() / 10;
}

/// Lower-case and strip common Latin accents so "Café", "cafe" and "CAFÉ" match each other in the settings search.
String foldForSearch(String s) {
  const from = 'àáâãäåāçćčèéêëēėęìíîïīłñńòóôõöøōšśùúûüūýÿžźż';
  const to = 'aaaaaaaccceeeeeeeiiiiilnnoooooooossuuuuuyyzzz';
  final b = StringBuffer();
  for (final r in s.toLowerCase().runes) {
    final ch = String.fromCharCode(r);
    final i = from.indexOf(ch);
    b.write(i < 0 ? ch : to[i]);
  }
  return b.toString();
}

/// Haptic feedback gated by the user's setting (off by default, so the app behaves as before).
class AppHaptics {
  AppHaptics._();
  static bool enabled = false;
  static void configure(AppSettings s) => enabled = s.haptics;
  static void tap() {
    if (enabled) HapticFeedback.selectionClick();
  }

  static void confirm() {
    if (enabled) HapticFeedback.mediumImpact();
  }
}
