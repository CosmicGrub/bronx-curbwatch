// ignore_for_file: deprecated_member_use
import 'dart:io';
import 'dart:math' as math;

import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/notifications/alarm_scheduler.dart';
import 'package:bronx_curbwatch/core/session/map_extras.dart';
import 'package:bronx_curbwatch/core/settings/app_settings.dart';
import 'package:bronx_curbwatch/core/settings/appearance.dart';
import 'package:bronx_curbwatch/core/settings/quiet_hours.dart';
import 'package:bronx_curbwatch/core/settings/storage_usage.dart';
import 'package:bronx_curbwatch/core/sync/nyc_open_data.dart';
import 'package:bronx_curbwatch/core/theme/app_theme.dart';
import 'package:bronx_curbwatch/features/settings/settings_registry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers.dart';

double _lum(Color c) {
  double ch(double v) => v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
}

double _contrast(Color a, Color b) {
  final l1 = _lum(a), l2 = _lum(b);
  return (math.max(l1, l2) + 0.05) / (math.min(l1, l2) + 0.05);
}

PlannedAlarm _alarm(AlarmKind k, DateTime when, {bool urgent = true}) => PlannedAlarm(kind: k, whenWall: when, title: 't', body: 'b', urgent: urgent);

void main() {
  group('quiet hours', () {
    const q = QuietHours(enabled: true, startMin: 22 * 60, endMin: 7 * 60);

    test('window crossing midnight', () {
      expect(q.isQuiet(wed(23)), isTrue);
      expect(q.isQuiet(wed(3)), isTrue);
      expect(q.isQuiet(wed(7)), isFalse);
      expect(q.isQuiet(wed(21, 59)), isFalse);
      expect(q.isQuiet(wed(22)), isTrue);
    });

    test('same-day window and degenerate window', () {
      const day = QuietHours(enabled: true, startMin: 13 * 60, endMin: 15 * 60);
      expect(day.isQuiet(wed(14)), isTrue);
      expect(day.isQuiet(wed(15)), isFalse);
      expect(const QuietHours(enabled: true, startMin: 600, endMin: 600).isQuiet(wed(10)), isFalse);
      expect(QuietHours.off.isQuiet(wed(23)), isFalse);
    });

    test('non-critical alarms move to the end of the window; critical ones stay', () {
      final plan = [
        _alarm(AlarmKind.moveEveningBefore, wed(23), urgent: false),
        _alarm(AlarmKind.moveNow, DateTime.utc(2026, 12, 3, 12)),
        _alarm(AlarmKind.abandonedDay6, wed(12), urgent: false),
      ];
      final out = q.apply(plan);
      final eve = out.firstWhere((a) => a.kind == AlarmKind.moveEveningBefore);
      expect(eve.whenWall, DateTime.utc(2026, 12, 3, 7));
      expect(q.apply([_alarm(AlarmKind.moveWarn60, wed(23, 30))]).single.whenWall, wed(23, 30), reason: 'critical alerts stay by default');
      expect(out.firstWhere((a) => a.kind == AlarmKind.abandonedDay6).whenWall, wed(12));
    });

    test('after midnight a non-critical alarm moves to the same morning', () {
      final out = q.apply([_alarm(AlarmKind.abandonedDay6, wed(3), urgent: false)]);
      expect(out.single.whenWall, wed(7));
    });

    test('critical alerts are dropped only when the user explicitly opts in', () {
      const strict = QuietHours(enabled: true, startMin: 22 * 60, endMin: 7 * 60, appliesToCritical: true);
      final out = strict.apply([_alarm(AlarmKind.moveWarn60, wed(23)), _alarm(AlarmKind.moveWarn15, wed(12))]);
      expect(out.map((a) => a.kind), [AlarmKind.moveWarn15]);
    });

    test('disabled quiet hours return the plan untouched', () {
      final plan = [_alarm(AlarmKind.moveEveningBefore, wed(23), urgent: false)];
      expect(QuietHours.off.apply(plan), same(plan));
    });
  });

  group('palettes', () {
    final all = <String, CurbPalette>{
      'dark': CurbPalette.dark,
      'light': CurbPalette.light,
      'dark high contrast': CurbPalette.dark.highContrast(),
      'light high contrast': CurbPalette.light.highContrast(),
      'dark colour-blind': CurbPalette.dark.colorBlindSafe(),
      'light colour-blind': CurbPalette.light.colorBlindSafe(),
      'dark colour-blind high contrast': CurbPalette.dark.colorBlindSafe().highContrast(),
    };
    for (final e in all.entries) {
      test('${e.key}: verdict text >= 4.5:1 on surface and ink; shapes >= 3:1', () {
        final p = e.value;
        for (final t in [p.allowedText, p.restrictedText, p.forbiddenText]) {
          expect(_contrast(t, p.surface), greaterThanOrEqualTo(4.5), reason: '$t on surface');
          expect(_contrast(t, p.ink), greaterThanOrEqualTo(4.5), reason: '$t on ink');
        }
        expect(_contrast(p.onSurface, p.surface), greaterThanOrEqualTo(7), reason: 'body text');
        expect(_contrast(p.accent, p.surface), greaterThanOrEqualTo(3), reason: 'accent');
      });
    }

    test('colour-blind palette separates the three verdicts by lightness, not only hue', () {
      final p = CurbPalette.dark.colorBlindSafe();
      final l = [_lum(p.allowed), _lum(p.restricted), _lum(p.forbidden)]..sort();
      expect(l[1] - l[0], greaterThan(0.05));
      expect(l[2] - l[1], greaterThan(0.05));
      expect({p.allowed, p.restricted, p.forbidden}.length, 3);
    });

    test('verdicts keep an icon and a word whatever the palette (never colour-only)', () {
      for (final v in Verdict.values) {
        expect(CurbColors.iconForVerdict(v), isA<IconData>());
        expect(CurbColors.labelForVerdict(v), isNotEmpty);
      }
      expect({for (final v in Verdict.values) CurbColors.iconForVerdict(v)}.length, 3);
    });

    test('paletteFor resolves theme mode, contrast and colour-blind flags', () {
      expect(paletteFor(AppSettings.defaults, Brightness.light).brightness, Brightness.dark, reason: 'default is dark even on a light phone');
      expect(paletteFor(const AppSettings(themeMode: AppThemeMode.system), Brightness.light).brightness, Brightness.light);
      expect(paletteFor(const AppSettings(themeMode: AppThemeMode.light), Brightness.dark).brightness, Brightness.light);
      expect(paletteFor(const AppSettings(colorBlindSafe: true), Brightness.dark).allowed, const Color(0xFF0072B2));
      expect(paletteFor(const AppSettings(highContrast: true), Brightness.dark).ink, const Color(0xFF000000));
    });

    test('accessibility overrides: text scale, bold and reduce motion', () {
      const base = MediaQueryData(textScaler: TextScaler.linear(1.1));
      expect(applyAccessibility(base, AppSettings.defaults).textScaler.scale(10), closeTo(11, 1e-9), reason: 'defaults keep the phone value');
      expect(applyAccessibility(base, const AppSettings(textScale: 1.6, boldText: true, reduceMotion: true)).textScaler.scale(10), closeTo(16, 1e-9));
      final m = applyAccessibility(base, const AppSettings(boldText: true, reduceMotion: true));
      expect(m.boldText, isTrue);
      expect(m.disableAnimations, isTrue);
    });

    test('buildAppTheme uses the palette and compact density', () {
      final t = buildAppTheme(palette: CurbPalette.light, compact: true);
      expect(t.brightness, Brightness.light);
      expect(t.visualDensity, VisualDensity.compact);
      expect(buildAppTheme().scaffoldBackgroundColor, const Color(0xFF10151C));
    });
  });

  group('map extra layers', () {
    final closure = NycClosure(street: 'A', fromStreet: 'B', toStreet: 'C', start: wed(8), end: wed(20), purpose: 'ROADWAY', lat: 40.85, lng: -73.88);
    final expired = NycClosure(street: 'A', fromStreet: 'B', toStreet: 'C', start: wed(1), end: wed(2), purpose: 'ROADWAY', lat: 40.86, lng: -73.88);
    final extras = MapExtras(
      closures: () => [closure, expired],
      metersNear: (a, b) async => const [MeterZone(zoneId: 'z', segmentId: null, lat: 40.1, lng: -73.1, rateCentsPerHour: 100, maxMinutes: 60)],
      garagesNear: (a, b) async => [const Garage(garageId: 'g', name: 'G', address: 'x', lat: 40.2, lng: -73.2, maxHeightFt: 7, suvSurcharge: false, capacity: 10)],
    );

    test('defaults draw nothing', () async {
      expect(await extras.load(AppSettings.defaults, 40, -73), isEmpty);
    });

    test('each layer adds only its own kind, closures that are over are skipped', () async {
      final c = await extras.load(const AppSettings(layerClosures: true), 40, -73, wallNow: wed(12));
      expect(c.map((x) => x.kind), [ExtraKind.closure]);
      expect((await extras.load(const AppSettings(layerMeters: true), 40, -73)).map((x) => x.kind), [ExtraKind.meter]);
      expect((await extras.load(const AppSettings(layerGarages: true), 40, -73)).map((x) => x.kind), [ExtraKind.garage]);
      expect((await extras.load(const AppSettings(layerClosures: true, layerMeters: true, layerGarages: true), 40, -73, wallNow: wed(12))).length, 3);
    });

    test('every extra marker has a letter so it is not colour-only', () {
      expect({for (final k in ExtraKind.values) k.glyph}.length, ExtraKind.values.length);
    });

    test('map density limits dots, never rules', () {
      expect(MapDensity.minimal.maxDots, lessThan(MapDensity.standard.maxDots));
      expect(MapDensity.minimal.dotRadius, lessThan(MapDensity.standard.dotRadius));
      expect(MapDensity.detailed.dotRadius, greaterThan(MapDensity.standard.dotRadius));
    });
  });

  group('storage', () {
    test('directorySize counts files and clearDirectory frees them but keeps the folder', () async {
      final d = await Directory.systemTemp.createTemp('cw_storage');
      addTearDown(() => d.delete(recursive: true));
      File('${d.path}/a.bin').writeAsBytesSync(List.filled(1000, 1));
      Directory('${d.path}/sub').createSync();
      File('${d.path}/sub/b.bin').writeAsBytesSync(List.filled(500, 1));
      expect(await directorySize(d), 1500);
      expect(await clearDirectory(d), 1500);
      expect(d.existsSync(), isTrue);
      expect(await directorySize(d), 0);
    });

    test('missing directory is zero, human sizes', () async {
      expect(await directorySize(Directory('/definitely/not/here')), 0);
      expect(StorageReport.human(512), '512 B');
      expect(StorageReport.human(2048), '2.0 KB');
      expect(StorageReport.human(5 * 1024 * 1024), '5.0 MB');
    });
  });

  test('About version matches pubspec.yaml', () {
    final line = File('pubspec.yaml').readAsLinesSync().firstWhere((l) => l.startsWith('version:'));
    expect(line.split(':')[1].trim(), '$kAppVersionName+$kAppBuildNumber');
  });
}
