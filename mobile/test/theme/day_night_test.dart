import 'dart:ui' show Brightness;

import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/core/settings/app_settings.dart';
import 'package:bronx_curbwatch/core/settings/appearance.dart';
import 'package:bronx_curbwatch/core/theme/sun.dart';
import 'package:bronx_curbwatch/features/map/experience/map_basemap.dart';

void main() {
  group('SunClock (Bronx)', () {
    test('December: midday is day, evening and small hours are night', () {
      expect(SunClock.isNight(DateTime.utc(2026, 12, 1, 17)), isFalse); // 12:00 EST
      expect(SunClock.isNight(DateTime.utc(2026, 12, 2, 3)), isTrue); // 22:00 EST
      expect(SunClock.isNight(DateTime.utc(2026, 12, 1, 11)), isTrue); // 06:00 EST, before sunrise (~07:00)
      expect(SunClock.isNight(DateTime.utc(2026, 12, 1, 12, 30)), isFalse); // 07:30 EST
    });
    test('June: still light at 8pm EDT, dark at 9:30pm EDT', () {
      expect(SunClock.isNight(DateTime.utc(2026, 6, 22, 0)), isFalse);
      expect(SunClock.isNight(DateTime.utc(2026, 6, 22, 1, 30)), isTrue);
    });
    test('next change from December midday is sunset, about 21:30Z', () {
      final n = SunClock.nextChange(DateTime.utc(2026, 12, 1, 17))!;
      expect(n.isAfter(DateTime.utc(2026, 12, 1, 21, 0)), isTrue);
      expect(n.isBefore(DateTime.utc(2026, 12, 1, 22, 0)), isTrue);
      expect(SunClock.isNight(n.add(const Duration(minutes: 2))), isTrue);
      expect(SunClock.isNight(n.subtract(const Duration(minutes: 2))), isFalse);
    });
    test('next change from the night is a sunrise, flipping to day', () {
      final n = SunClock.nextChange(DateTime.utc(2026, 12, 2, 3))!;
      expect(SunClock.isNight(n.add(const Duration(minutes: 2))), isFalse);
    });
  });

  group('paletteFor', () {
    const auto = AppSettings(themeMode: AppThemeMode.auto);
    test('auto follows the sun, ignoring the phone setting', () {
      expect(paletteFor(auto, Brightness.dark, now: DateTime.utc(2026, 12, 1, 17)).brightness, Brightness.light);
      expect(paletteFor(auto, Brightness.light, now: DateTime.utc(2026, 12, 2, 3)).brightness, Brightness.dark);
    });
    test('explicit modes ignore the sun', () {
      final noon = DateTime.utc(2026, 12, 1, 17);
      expect(paletteFor(const AppSettings(themeMode: AppThemeMode.dark), Brightness.light, now: noon).brightness, Brightness.dark);
      expect(paletteFor(const AppSettings(themeMode: AppThemeMode.light), Brightness.dark, now: noon).brightness, Brightness.light);
      expect(paletteFor(const AppSettings(themeMode: AppThemeMode.system), Brightness.dark, now: noon).brightness, Brightness.dark);
    });
  });

  test('basemap follows brightness', () {
    expect(MapBasemap.styleFor(Brightness.light), MapBasemap.day);
    expect(MapBasemap.styleFor(Brightness.dark), MapBasemap.night);
    expect(MapBasemap.day, isNot(MapBasemap.night));
  });
}
