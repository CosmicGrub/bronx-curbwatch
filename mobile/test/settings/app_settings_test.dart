import 'dart:convert';

import 'package:bronx_curbwatch/core/settings/app_settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('defaults reproduce the behaviour from before settings existed', () {
    test('golden default values', () {
      const d = AppSettings.defaults;
      expect(d.meterWarnLeadMin, 15); // AlarmPlanner meterWarn15
      expect(d.walkSpeed.metersPerMinute, 80); // WalkEstimate.metersPerMinute
      expect(d.defaultArrivalMin, 0); // "Now"
      expect(d.ticketReminders, isTrue);
      expect(d.hearingReminders, isTrue);
      expect(d.quietHoursEnabled, isFalse);
      expect(d.quietAppliesToCritical, isFalse);
      expect(d.vehicleLengthOverrideFt, isNull);
      expect(d.vehicleLabel, '');
      expect([d.layerLikelihood, d.layerZones, d.layerClosures, d.layerMeters, d.layerGarages], everyElement(isFalse));
      expect(d.mapDensity, MapDensity.standard);
      expect(d.mapDensity.dotRadius, 9);
      expect(d.mapDensity.maxDots, 40);
      expect(d.units, UnitSystem.standard);
      expect(d.timeFormat, TimeFormat.h12);
      expect(d.listDensity, ListDensity.comfortable);
      expect(d.themeMode, AppThemeMode.dark); // the app was dark-only
      expect([d.highContrast, d.colorBlindSafe, d.boldText, d.haptics, d.reduceMotion], everyElement(isFalse));
      expect(d.textScale, isNull);
      expect(d.speechRate, 0.5); // VoiceReadout used 0.5
    });

    test('an empty map parses to the defaults with no problems', () {
      final p = AppSettings.parse(const {});
      expect(p.settings, AppSettings.defaults);
      expect(p.problems, isEmpty);
      expect(p.ignoredKeys, isEmpty);
    });

    test('defaults survive a JSON round trip', () {
      final p = AppSettings.parse(jsonDecode(jsonEncode(AppSettings.defaults.toJson())) as Map<String, Object?>);
      expect(p.settings, AppSettings.defaults);
      expect(p.problems, isEmpty);
    });
  });

  group('validation and clamping', () {
    test('numbers clamp into range', () {
      final s = const AppSettings(meterWarnLeadMin: 1, quietStartMin: -5, quietEndMin: 99999, textScale: 9, speechRate: 7, vehicleLengthOverrideFt: 500).clamped();
      expect(s.meterWarnLeadMin, AppSettings.minMeterLead);
      expect(s.quietStartMin, 0);
      expect(s.quietEndMin, 1439);
      expect(s.textScale, AppSettings.maxTextScale);
      expect(s.speechRate, AppSettings.maxSpeechRate);
      expect(s.vehicleLengthOverrideFt, AppSettings.maxVehicleFt);
      expect(const AppSettings(textScale: 0.1, vehicleLengthOverrideFt: 1).clamped().textScale, AppSettings.minTextScale);
      expect(const AppSettings(vehicleLengthOverrideFt: 1).clamped().vehicleLengthOverrideFt, AppSettings.minVehicleFt);
    });

    test('clamped is idempotent', () {
      final once = const AppSettings(meterWarnLeadMin: 1000, textScale: 5).clamped();
      expect(once.clamped(), once);
    });

    test('NaN and infinity never get through', () {
      final s = AppSettings(textScale: double.nan, vehicleLengthOverrideFt: double.infinity, speechRate: double.nan).clamped();
      expect(s.textScale, isNull);
      expect(s.vehicleLengthOverrideFt, isNull);
      expect(s.speechRate, 0.5);
    });

    test('arrival default must be one of the three chips', () {
      expect(const AppSettings(defaultArrivalMin: 45).clamped().defaultArrivalMin, 0);
      expect(const AppSettings(defaultArrivalMin: 30).clamped().defaultArrivalMin, 30);
    });

    test('label is sanitised and capped', () {
      expect(AppSettings.sanitizeLabel('  Blue   Civic <script>  '), 'Blue Civic script');
      expect(AppSettings.sanitizeLabel('x' * 100).length, AppSettings.maxLabelLength);
      expect(AppSettings.sanitizeLabel("Mom's #2 car."), "Mom's #2 car.");
    });
  });

  group('migration safety', () {
    test('unknown keys are ignored and reported', () {
      final p = AppSettings.parse({'walkSpeed': 'fast', 'futureThing': 1, 'plate': 'ABC123'});
      expect(p.settings.walkSpeed, WalkSpeed.fast);
      expect(p.ignoredKeys, unorderedEquals(['futureThing', 'plate']));
    });

    test('missing keys default; present keys apply', () {
      final p = AppSettings.parse({'highContrast': true});
      expect(p.settings.highContrast, isTrue);
      expect(p.settings.walkSpeed, WalkSpeed.normal);
    });

    test('wrong types and bad enum names fall back and are reported without the raw value', () {
      final p = AppSettings.parse({'walkSpeed': 'warp', 'highContrast': 'yes', 'meterWarnLeadMin': 'abc', 'textScale': 'big', 'secretish': 'x'});
      expect(p.settings.walkSpeed, WalkSpeed.normal);
      expect(p.settings.highContrast, isFalse);
      expect(p.settings.meterWarnLeadMin, 15);
      expect(p.settings.textScale, isNull);
      expect(p.problems.length, 4);
      expect(p.problems.join(' '), isNot(contains('warp')));
      expect(p.problems.join(' '), isNot(contains('abc')));
    });

    test('out-of-range values are clamped and reported', () {
      final p = AppSettings.parse({'textScale': 3.0, 'meterWarnLeadMin': 1});
      expect(p.settings.textScale, AppSettings.maxTextScale);
      expect(p.settings.meterWarnLeadMin, AppSettings.minMeterLead);
      expect(p.problems.where((x) => x.contains('out of range')).length, 2);
    });

    test('explicit null clears the optional fields', () {
      final base = const AppSettings(textScale: 1.2, vehicleLengthOverrideFt: 20);
      final p = AppSettings.parse({'textScale': null, 'vehicleLengthOverrideFt': null}, base: base);
      expect(p.settings.textScale, isNull);
      expect(p.settings.vehicleLengthOverrideFt, isNull);
    });
  });

  group('copyWith / reset helpers', () {
    test('copyWith clamps', () {
      expect(AppSettings.defaults.copyWith(textScale: 4).textScale, AppSettings.maxTextScale);
    });

    test('resetFields only touches the named fields', () {
      final s = AppSettings.defaults.copyWith(highContrast: true, walkSpeed: WalkSpeed.fast, layerMeters: true);
      final r = s.resetFields(AppSettings.fieldsBySection[SettingsSection.accessibility]!);
      expect(r.highContrast, isFalse);
      expect(r.walkSpeed, WalkSpeed.fast);
      expect(r.layerMeters, isTrue);
    });

    test('every section field is serialised and unique', () {
      final keys = AppSettings.defaults.toJson().keys.toSet();
      expect(AppSettings.allFields.toSet(), keys);
      expect(AppSettings.allFields.length, keys.length);
    });

    test('changedFrom lists differing fields', () {
      final a = AppSettings.defaults;
      expect(a.copyWith(haptics: true).changedFrom(a), {'haptics'});
    });
  });
}
