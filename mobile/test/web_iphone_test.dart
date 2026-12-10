// ignore_for_file: deprecated_member_use
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:bronx_curbwatch/core/theme/app_theme.dart';
import 'package:bronx_curbwatch/features/map/answer_pill.dart';
import 'package:bronx_curbwatch/web/iphone_frame.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

CurbVerdict _v(List<SignRule> rules) {
  final n = wed(12);
  return RuleEvaluator.evaluate(EvalInput(segment: seg(), rules: rules, profile: VehicleProfile.civilianDefault, mission: Mission.parkUnattended, now: n, overrides: quiet(n), overlays: const [], permits: const []));
}

Widget _app(Widget child) => MaterialApp(theme: buildAppTheme(), home: child);

void main() {
  test('iPhone 17 Pro Max spec', () {
    expect(IphoneSpec.size(false), const Size(440, 956));
    expect(IphoneSpec.size(true), const Size(956, 440));
    expect(IphoneSpec.pixelRatio, 3);
    expect(440 * 3, 1320);
    expect(956 * 3, 2868);
    expect(IphoneSpec.portraitInsets.top, 62);
    expect(IphoneSpec.portraitInsets.bottom, 34);
    expect(IphoneSpec.landscapeInsets.left, 62);
    expect(IphoneSpec.landscapeInsets.right, 62);
  });

  test('a phone-sized window is full screen, a bigger one gets the frame', () {
    expect(IphoneSpec.needsFrame(const Size(440, 956)), isFalse);
    expect(IphoneSpec.needsFrame(const Size(956, 440)), isFalse);
    expect(IphoneSpec.needsFrame(const Size(1280, 800)), isTrue);
    expect(IphoneSpec.needsFrame(const Size(820, 1180)), isTrue);
  });

  group('frame on a desktop window', () {
    testWidgets('child sees 440x956 with the safe areas, then 956x440 after rotating', (t) async {
      t.view.physicalSize = const Size(1400, 1000);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      MediaQueryData? seen;
      await t.pumpWidget(_app(IphoneFrame(child: Builder(builder: (c) {
        seen = MediaQuery.of(c);
        return const SizedBox.expand();
      }))));
      expect(seen!.size, const Size(440, 956));
      expect(seen!.padding, IphoneSpec.portraitInsets);
      expect(seen!.devicePixelRatio, 3);
      await t.tap(find.byKey(const ValueKey('rotate-phone')));
      await t.pump();
      expect(seen!.size, const Size(956, 440));
      expect(seen!.padding, IphoneSpec.landscapeInsets);
    });

    testWidgets('on a real phone-sized screen there is no frame', (t) async {
      t.view.physicalSize = const Size(440, 956);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(_app(const IphoneFrame(child: Text('app'))));
      expect(find.byKey(const ValueKey('phone-body')), findsNothing);
      expect(find.text('app'), findsOneWidget);
      expect(MediaQuery.of(t.element(find.text('app'))).padding, IphoneSpec.portraitInsets);
    });
  });

  group('answer pill at iPhone sizes', () {
    for (final landscape in [false, true]) {
      for (final scale in [1.0, 1.6]) {
        for (final sp in [38.0, 46.0, 56.0]) {
          testWidgets('${landscape ? 'landscape' : 'portrait'} ${scale}x answerSp $sp: no overflow, answer first for TalkBack', (t) async {
            final dev = IphoneSpec.size(landscape);
            t.view.physicalSize = dev;
            t.view.devicePixelRatio = 1;
            addTearDown(t.view.reset);
            final h = t.ensureSemantics();
            await t.pumpWidget(MediaQuery(
              data: MediaQueryData(size: dev, padding: IphoneSpec.insets(landscape), textScaler: TextScaler.linear(scale)),
              child: _app(Scaffold(body: SafeArea(child: AnswerPillView(verdict: _v([rule(RuleCategory.noStopping)]), street: 'Webster Ave · east', distanceM: 40, answerSp: sp, nowWall: wed(12), onOpen: () {})))),
            ));
            expect(t.takeException(), isNull);
            expect(find.bySemanticsLabel(RegExp(r'^No\. ')), findsOneWidget);
            h.dispose();
          });
        }
      }
    }
  });

  group('web shell files', () {
    final html = File('web/index.html').readAsStringSync();
    final manifest = jsonDecode(File('web/manifest.json').readAsStringSync()) as Map<String, dynamic>;

    test('index.html covers the Dynamic Island and installs full screen on iOS', () {
      expect(html, contains('viewport-fit=cover'));
      expect(html, contains('apple-mobile-web-app-capable'));
      expect(html, contains('black-translucent'));
      expect(html, contains('apple-touch-icon'));
      expect(html, contains('device-width: 440px'));
      expect(html, contains('device-height: 956px'));
      expect(html, contains('-webkit-device-pixel-ratio: 3'));
      expect(html, isNot(contains('user-scalable=no')));
    });

    test('manifest allows rotation and names the app', () {
      expect(manifest['orientation'], 'any');
      expect(manifest['display'], 'standalone');
      expect(manifest['short_name'], 'CurbWatch');
    });

    test('splash images are exactly 1320x2868 and 2868x1320', () {
      Size png(String f) {
        final b = File('web/icons/$f').readAsBytesSync();
        final bd = ByteData.sublistView(b);
        return Size(bd.getUint32(16).toDouble(), bd.getUint32(20).toDouble());
      }

      expect(png('splash-1320x2868.png'), const Size(1320, 2868));
      expect(png('splash-2868x1320.png'), const Size(2868, 1320));
      expect(png('apple-touch-icon-180.png'), const Size(180, 180));
    });
  });
}
