// ignore_for_file: deprecated_member_use
// Team X-D accessibility regression tests: screen-reader actions, contrast across every palette (real WCAG formula), 320 px at 1.6x.
import 'dart:io';
import 'dart:math' as math;

import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:bronx_curbwatch/core/session/session_controller.dart' show CurbEval;
import 'package:bronx_curbwatch/core/theme/app_theme.dart';
import 'package:bronx_curbwatch/features/map/bronx_map_screen.dart' show HudBarForTest;
import 'package:bronx_curbwatch/features/map/nearby_list_sheet.dart';
import 'package:bronx_curbwatch/features/map/pay_for_parking.dart';
import 'package:bronx_curbwatch/features/map/report_311_sheet.dart';
import 'package:bronx_curbwatch/features/vault/receipt_vault_screen.dart';
import 'package:bronx_curbwatch/features/vault/sr311_tracker_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_session.dart';
import 'helpers.dart';

double _lin(double c) => c <= 0.03928 ? c / 12.92 : math.pow((c + 0.055) / 1.055, 2.4).toDouble();

/// WCAG 2.x relative luminance, from 8-bit sRGB channels (independent of Flutter's computeLuminance).
double _lum(Color c) {
  final r = (c.r * 255).round(), g = (c.g * 255).round(), b = (c.b * 255).round();
  return 0.2126 * _lin(r / 255) + 0.7152 * _lin(g / 255) + 0.0722 * _lin(b / 255);
}

double _ratio(Color a, Color b) {
  final x = _lum(a), y = _lum(b);
  return ((x > y ? x : y) + 0.05) / ((x > y ? y : x) + 0.05);
}

Color _tint(Color fg, Color bg, double a) => Color.alphaBlend(fg.withValues(alpha: a), bg);

Widget _host(Widget child, {double scale = 1.0, Size size = const Size(320, 640)}) => MediaQuery(
      data: MediaQueryData(size: size, textScaler: TextScaler.linear(scale)),
      child: MaterialApp(theme: buildAppTheme(), home: Scaffold(body: child)),
    );

CurbEval _eval(Verdict v) {
  final s = seg();
  final now = wed(12);
  final rules = switch (v) {
    Verdict.allowed => <SignRule>[],
    Verdict.forbidden => [rule(RuleCategory.noStanding, text: 'NO STANDING ANYTIME')],
    Verdict.restricted => [rule(RuleCategory.noParking, start: 16 * 60, end: 18 * 60, days: 0x7F, text: 'NO PARKING 4PM-6PM')],
  };
  final cv = RuleEvaluator.evaluate(EvalInput(segment: s, rules: rules, profile: VehicleProfile.civilianDefault, mission: Mission.parkUnattended, now: now, overrides: quiet(now), overlays: const [], permits: const []));
  return CurbEval(segment: s, distanceM: 42, verdict: cv, ruleCount: rules.length);
}

void main() {
  group('screen-reader actions on merged rows', () {
    testWidgets('the HUD vehicle-profile button can be activated by TalkBack (label + tap action)', (t) async {
      final h = t.ensureSemantics();
      var taps = 0;
      await t.pumpWidget(_host(Align(alignment: Alignment.topCenter, child: HudBarForTest(controller: fakeSession(), onProfile: () => taps++, onVault: () {}, onSettings: () {})), size: const Size(360, 740)));
      final node = t.getSemantics(find.bySemanticsLabel(RegExp('Vehicle profile, not locked')));
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      t.binding.pipelineOwner.semanticsOwner!.performAction(node.id, SemanticsAction.tap);
      expect(taps, 1);
      h.dispose();
    });

    test('every Semantics(button: true, excludeSemantics: true) in lib carries its own onTap', () {
      final bad = <String>[];
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        final src = f.readAsStringSync();
        for (final m in RegExp(r'Semantics\(').allMatches(src)) {
          var depth = 1, i = m.end;
          while (i < src.length && depth > 0) {
            if (src[i] == '(') depth++;
            if (src[i] == ')') depth--;
            i++;
          }
          final args = src.substring(m.end, i - 1);
          // look only at this widget's own named arguments, not at nested widgets
          final own = args.split('child:').first;
          if (RegExp(r'button:\s*true').hasMatch(own) && own.contains('excludeSemantics: true') && !own.contains('onTap:')) {
            bad.add('${f.path}:${'\n'.allMatches(src.substring(0, m.start)).length + 1}');
          }
        }
      }
      expect(bad, isEmpty, reason: 'excludeSemantics removes the child tap action; add onTap to the Semantics');
    });
  });

  group('verdict colours, every palette', () {
    final palettes = <String, CurbPalette>{
      'dark': CurbPalette.dark,
      'light': CurbPalette.light,
      'dark high contrast': CurbPalette.dark.highContrast(),
      'light high contrast': CurbPalette.light.highContrast(),
      'dark colour-blind': CurbPalette.dark.colorBlindSafe(),
      'light colour-blind': CurbPalette.light.colorBlindSafe(),
    };
    palettes.forEach((name, p) {
      for (final v in Verdict.values) {
        final text = switch (v) { Verdict.allowed => p.allowedText, Verdict.restricted => p.restrictedText, Verdict.forbidden => p.forbiddenText };
        final base = switch (v) { Verdict.allowed => p.allowed, Verdict.restricted => p.restricted, Verdict.forbidden => p.forbidden };
        test('$name / ${v.name}: text >= 4.5:1 on surface, ink, raised surface and the 14% hero tint', () {
          for (final (label, bg) in [('surface', p.surface), ('ink', p.ink), ('surfaceHi', p.surfaceHi), ('tint14 on surface', _tint(base, p.surface, 0.14))]) {
            expect(_ratio(text, bg), greaterThanOrEqualTo(4.5), reason: '$name ${v.name} on $label');
          }
        });
      }
    });

    test('the independent WCAG formula agrees with Flutter on a known pair (white on black = 21:1)', () {
      expect(_ratio(const Color(0xFFFFFFFF), const Color(0xFF000000)), closeTo(21, 0.01));
      expect(_ratio(const Color(0xFF777777), const Color(0xFFFFFFFF)), closeTo(4.48, 0.02));
    });
  });

  group('nearby curbs list', () {
    testWidgets('each row exposes a tap action to screen readers (excludeSemantics must not drop it)', (t) async {
      final h = t.ensureSemantics();
      CurbEval? opened;
      final c = fakeSession()..nearby = [_eval(Verdict.forbidden)];
      await t.pumpWidget(_host(NearbyCurbsList(controller: c, onOpen: (e) => opened = e, nowWall: wed(12))));
      final node = t.getSemantics(find.bySemanticsLabel(RegExp(r'Parking: No\.')));
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue, reason: 'TalkBack double-tap must open the inspector');
      t.binding.pipelineOwner.semanticsOwner!.performAction(node.id, SemanticsAction.tap);
      await t.pump();
      expect(opened, isNotNull);
      h.dispose();
    });

    testWidgets('verdict icons in the list are as legible as the text (>= 4.5:1 on the sheet)', (t) async {
      for (final p in [CurbPalette.light, CurbPalette.light.highContrast()]) {
        CurbColors.palette = p;
        addTearDown(() => CurbColors.palette = CurbPalette.dark);
        final c = fakeSession()..nearby = [_eval(Verdict.restricted)];
        await t.pumpWidget(_host(NearbyCurbsList(controller: c, onOpen: (_) {}, nowWall: wed(12))));
        final icon = t.widget<Icon>(find.byIcon(CurbColors.iconForVerdict(Verdict.restricted)));
        expect(_ratio(icon.color!, p.surface), greaterThanOrEqualTo(4.5), reason: 'restricted icon on ${p.brightness}');
      }
    });
  });

  group('320 px wide at text scale 1.6 (smallest phones, largest text)', () {
    testWidgets('311 tracker screen, empty and with a saved request', (t) async {
      final h = t.ensureSemantics();
      t.view.physicalSize = const Size(320, 640);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(MediaQuery(data: const MediaQueryData(size: Size(320, 640), textScaler: TextScaler.linear(1.6)), child: MaterialApp(theme: buildAppTheme(), home: Sr311TrackerScreen(controller: fakeSession()))));
      await t.pump(const Duration(milliseconds: 50));
      expect(t.takeException(), isNull);
      await expectLater(t, meetsGuideline(androidTapTargetGuideline));
      await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
      h.dispose();
    });

    testWidgets('vault screen (tabs, scan button) at 320 px', (t) async {
      final h = t.ensureSemantics();
      t.view.physicalSize = const Size(320, 640);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(MediaQuery(data: const MediaQueryData(size: Size(320, 640), textScaler: TextScaler.linear(1.6)), child: MaterialApp(theme: buildAppTheme(), home: ReceiptVaultScreen(controller: fakeSession()))));
      await t.pump(const Duration(milliseconds: 100));
      expect(t.takeException(), isNull);
      await expectLater(t, meetsGuideline(androidTapTargetGuideline));
      await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
      h.dispose();
    });

    testWidgets('311 report sheet and the pay-for-parking block', (t) async {
      t.view.physicalSize = const Size(320, 640);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(MediaQuery(
          data: const MediaQueryData(size: Size(320, 640), textScaler: TextScaler.linear(1.6)),
          child: MaterialApp(theme: buildAppTheme(), home: Scaffold(body: Builder(builder: (ctx) => Center(child: TextButton(onPressed: () => showReport311Sheet(ctx, seg()), child: const Text('open'))))))));
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('Blocked fire hydrant'), findsOneWidget);
      Navigator.of(t.element(find.text('Blocked fire hydrant'))).pop();
      await t.pumpAndSettle();
      await t.pumpWidget(_host(const SingleChildScrollView(child: PayForParkingButton(zone: null)), scale: 1.6));
      expect(t.takeException(), isNull);
    });
  });

  group('widget lifecycle guard', () {
    test('no screen disposes a controller it created right after awaiting a dialog or sheet (the route is still animating out)', () {
      final bad = <String>[];
      final show = RegExp(r'await\s+(showDialog|showModalBottomSheet|showDatePicker)\b');
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        final lines = f.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          final m = RegExp(r'^(\s{4,})final (\w+) = (TextEditingController|ScrollController|FocusNode)\(').firstMatch(lines[i]);
          if (m == null) continue;
          final name = m.group(2)!;
          var sawShow = false;
          for (var j = i + 1; j < lines.length && j < i + 80; j++) {
            if (lines[j].startsWith(RegExp('^\\s{0,${m.group(1)!.length - 1}}\\S')) && lines[j].trim() == '}') break; // end of the enclosing method
            if (show.hasMatch(lines[j])) sawShow = true;
            if (sawShow && lines[j].contains('$name.dispose()')) bad.add('${f.path}:${j + 1} $name');
          }
        }
      }
      expect(bad, isEmpty, reason: 'move the controller into a StatefulWidget State.dispose()');
    });
  });
}
