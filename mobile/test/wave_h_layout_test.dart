// ignore_for_file: deprecated_member_use
import 'dart:io';

import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:bronx_curbwatch/core/settings/app_settings.dart';
import 'package:bronx_curbwatch/core/theme/app_theme.dart';
import 'package:bronx_curbwatch/features/map/map_overlay_layout.dart';
import 'package:bronx_curbwatch/features/map/verdict_hero.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

/// Recent Android phones, logical dp: small 320x568, Pixel/Galaxy S 360x800 and 412x915, Fold 5 cover 344x882,
/// Fold 5 open 690x840, Flip cover 260x300 is not supported (no app UI there), Tab S9 FE 800x1280, landscape phone 915x412.
const _sizes = <String, Size>{
  'small 320x568': Size(320, 568),
  'regular 360x800': Size(360, 800),
  'large 412x915': Size(412, 915),
  'Fold cover 344x882': Size(344, 882),
  'Fold open 690x840': Size(690, 840),
  'Tab 800x1280': Size(800, 1280),
  'landscape 915x412': Size(915, 412),
};

Widget _host(Widget w, Size size, double scale) => MediaQuery(
      data: MediaQueryData(size: size, textScaler: TextScaler.linear(scale)),
      child: MaterialApp(theme: buildAppTheme(), home: Scaffold(body: w)),
    );

CurbVerdict eval(List<SignRule> rules) {
  final n = wed(12);
  return RuleEvaluator.evaluate(EvalInput(
    segment: seg(),
    rules: rules,
    profile: VehicleProfile.civilianDefault,
    mission: Mission.parkUnattended,
    now: n,
    overrides: quiet(n),
    overlays: const [],
    permits: const [],
  ));
}

void main() {
  group('settings', () {
    test('defaults, round trip and junk repair', () {
      const d = AppSettings.defaults;
      expect(d.answerPill, isTrue);
      expect(d.answerSize, AnswerSize.standard);
      expect(d.actionSide, ActionSide.right);
      expect(d.driveInCar, isTrue);
      final s = d.copyWith(driveInCar: false, answerPill: false, answerSize: AnswerSize.huge, actionSide: ActionSide.left);
      final back = AppSettings.parse(s.toJson()).settings;
      expect(back.answerPill, isFalse);
      expect(back.answerSize, AnswerSize.huge);
      expect(back.actionSide, ActionSide.left);
      expect(back.driveInCar, isFalse);
      final bad = AppSettings.parse({...s.toJson(), 'answerSize': 'enormous', 'actionSide': 7}).settings;
      expect(bad.answerSize, AnswerSize.standard);
      expect(bad.actionSide, ActionSide.right);
    });

    test('answer sizes grow', () {
      expect(AnswerSize.standard.heroSp, lessThan(AnswerSize.large.heroSp));
      expect(AnswerSize.large.heroSp, lessThan(AnswerSize.huge.heroSp));
    });
  });

  group('car lists stay glanceable', () {
    test('Android Auto lists at most 3 rows and CarPlay at most 5', () {
      final kt = File('android/app/src/main/kotlin/com/bronxcurbwatch/auto/NearbyCurbsMapScreen.kt').readAsStringSync();
      expect(kt, contains('const val MAX_ROWS = 3'));
      expect(kt, contains('minOf(placeListLimit(), MAX_ROWS)'));
      final sw = File('ios/Runner/CarPlay/CarPlaySceneDelegate.swift').readAsStringSync();
      expect(sw, contains('maxRows = 5'));
      expect(sw, isNot(contains('prefix(12)')));
    });
  });

  group('first-run tour', () {
    test('is marked seen only after it was shown, and offered at most twice', () {
      final src = File('lib/features/map/bronx_map_screen.dart').readAsStringSync();
      final i = src.indexOf('Future<void> _maybeShowGuide()');
      final body = src.substring(i, src.indexOf('void _onMapCreated', i));
      expect(body.indexOf('await showMapGuide(context, short: true)'), lessThan(body.lastIndexOf("setSetting('guide_seen', '1')")));
      expect(body, contains('starts >= 2'));
    });
  });

  group('verdict hero across phone sizes', () {
    for (final e in _sizes.entries) {
      for (final scale in [1.0, 1.6]) {
        for (final sz in AnswerSize.values) {
          testWidgets('${e.key} at ${scale}x, ${sz.name}: no overflow', (t) async {
            t.view.physicalSize = e.value;
            t.view.devicePixelRatio = 1.0;
            addTearDown(t.view.reset);
            await t.pumpWidget(_host(SingleChildScrollView(child: VerdictHero(verdict: eval([rule(RuleCategory.noParking, start: 16 * 60, end: 18 * 60)]), nowWall: wed(12), answerSp: sz.heroSp)), e.value, scale));
            expect(t.takeException(), isNull);
          });
        }
      }
    }
  });

  group('map overlay layout across phone sizes', () {
    for (final e in _sizes.entries) {
      for (final left in [false, true]) {
        testWidgets('${e.key}, buttons ${left ? 'left' : 'right'}: regions inside the screen and not overlapping', (t) async {
          t.view.physicalSize = e.value;
          t.view.devicePixelRatio = 1.0;
          addTearDown(t.view.reset);
          await t.pumpWidget(_host(
              MapOverlayLayout(
                actionsOnLeft: left,
                hud: const SizedBox(height: 120, width: 300),
                panel: const SizedBox(height: 160, width: 300),
                actions: Column(mainAxisSize: MainAxisSize.min, children: [for (var i = 0; i < 5; i++) const SizedBox(width: 48, height: 48)]),
              ),
              e.value,
              1.0));
          expect(t.takeException(), isNull);
          final screen = Offset.zero & e.value;
          final panel = t.getRect(find.byKey(MapOverlayLayout.panelKey));
          final acts = t.getRect(find.byKey(MapOverlayLayout.actionsKey));
          expect(screen.contains(panel.topLeft) && screen.contains(panel.bottomRight - const Offset(1, 1)), isTrue);
          expect(screen.contains(acts.topLeft) && screen.contains(acts.bottomRight - const Offset(1, 1)), isTrue);
          expect(panel.overlaps(acts), isFalse);
          if (left) {
            expect(acts.center.dx, lessThan(panel.center.dx));
          } else {
            expect(acts.center.dx, greaterThan(panel.center.dx));
          }
        });
      }
    }
  });
}
