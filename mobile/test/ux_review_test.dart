// ignore_for_file: deprecated_member_use
// UX / accessibility review fixes (2026-12-02): map buttons readable in every palette, one TalkBack node per button with the
// long-press action named, the status line announced as a live region, the "sign rules" line on the curb sheet.
import 'dart:math' as math;

import 'package:bronx_curbwatch/core/l10n/curb_l10n.dart';
import 'package:bronx_curbwatch/core/theme/app_theme.dart';
import 'package:bronx_curbwatch/features/map/bronx_map_screen.dart' show MiniFabForTest, StatusStripForTest;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

double _ratio(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}

Widget _host(Widget child) => MaterialApp(theme: buildAppTheme(), home: Scaffold(body: Center(child: child)));

void main() {
  final saved = CurbColors.palette;
  tearDown(() => CurbColors.palette = saved);

  group('map button icon colour', () {
    final palettes = <String, CurbPalette>{
      'dark': CurbPalette.dark,
      'light': CurbPalette.light,
      'dark high contrast': CurbPalette.dark.highContrast(),
      'light high contrast': CurbPalette.light.highContrast(),
      'dark colour-blind': CurbPalette.dark.colorBlindSafe(),
      'light colour-blind': CurbPalette.light.colorBlindSafe(),
    };
    palettes.forEach((name, p) {
      test('$name: icon is at least 4.5:1 on the idle and the active button face', () {
        CurbColors.palette = p;
        for (final active in [false, true]) {
          final bg = active ? p.accent : p.surface;
          expect(_ratio(MiniFabForTest.iconColor(active), bg), greaterThanOrEqualTo(4.5), reason: '$name active=$active');
        }
      });
    });
  });

  testWidgets('a button with a long-press action is one TalkBack node that names that action', (t) async {
    final h = t.ensureSemantics();
    var longs = 0;
    await t.pumpWidget(_host(MiniFabForTest(icon: Icons.my_location, tooltip: 'Locate me', onTap: () {}, onLongPress: () => longs++, longPressLabel: 'Keep the map on my position')));
    final node = t.getSemantics(find.byType(FloatingActionButton));
    final d = node.getSemanticsData();
    expect(d.hasFlag(SemanticsFlag.isButton), isTrue);
    expect(d.hasAction(SemanticsAction.tap), isTrue);
    expect(d.hasAction(SemanticsAction.longPress), isTrue, reason: 'follow mode must be reachable without a touch gesture');
    expect(d.customSemanticsActionIds, isNotEmpty);
    expect(d.tooltip, 'Locate me');
    t.binding.pipelineOwner.semanticsOwner!.performAction(node.id, SemanticsAction.longPress);
    expect(longs, 1);
    h.dispose();
  });

  testWidgets('the status strip is a live region, so Pinpoint results are announced', (t) async {
    final h = t.ensureSemantics();
    await t.pumpWidget(_host(const StatusStripForTest(text: 'You are here, within about 20 ft (6 m).')));
    final node = t.getSemantics(find.text('You are here, within about 20 ft (6 m).'));
    expect(node.getSemanticsData().hasFlag(SemanticsFlag.isLiveRegion), isTrue);
    h.dispose();
  });

  test('new strings exist in every shipped language and say the sign rules', () {
    for (final tag in ['en', 'es', 'fr', 'ko', 'ru', 'zh', 'zh-Hant']) {
      final l = CurbL10n.forTag(tag);
      expect(l.inspectorSignsRule, isNotEmpty);
      expect(l.welcomeLocationWhy, isNotEmpty);
      expect(l.hudTooltipTheme('x'), contains('x'));
      expect(l.hudTooltipMapView('y'), contains('y'));
    }
  });
}
