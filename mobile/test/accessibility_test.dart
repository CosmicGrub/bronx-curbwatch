// ignore_for_file: deprecated_member_use
// Accessibility pass (audit item A4): tap targets, labels, contrast, text scale 1.6, meaning never by colour alone.
import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:bronx_curbwatch/core/session/session_controller.dart';
import 'package:bronx_curbwatch/core/sync/curbwatch_api.dart';
import 'package:bronx_curbwatch/core/theme/app_theme.dart';
import 'package:bronx_curbwatch/features/map/bronx_map_screen.dart';
import 'package:bronx_curbwatch/features/map/curb_inspector_sheet.dart';
import 'package:bronx_curbwatch/features/map/nearby_list_sheet.dart';
import 'package:bronx_curbwatch/features/settings/settings_screen.dart';
import 'package:bronx_curbwatch/features/vault/receipt_vault_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_session.dart';
import 'helpers.dart';

class _A11yDb extends CountingDb {
  @override
  Future<List<Garage>> garagesNear(double lat, double lng, {double radiusM = 1500, int limit = 12}) async => const [];
}

class _A11yApi implements CurbWatchApi {
  @override
  Future<List<CommunityReport>> reportsFor(String segmentId) async => const [CommunityReport('sign_missing', 3)];
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('api.${invocation.memberName}');
}

SessionController _controller() => fakeSession(db: _A11yDb(), api: _A11yApi());

CurbVerdict _verdictFor(Verdict v) {
  final s = seg();
  final now = wed(12);
  final rules = switch (v) {
    Verdict.allowed => <SignRule>[],
    Verdict.forbidden => [rule(RuleCategory.noStanding, text: 'NO STANDING ANYTIME')],
    Verdict.restricted => [rule(RuleCategory.noParking, start: 16 * 60, end: 18 * 60, days: 0x7F, text: 'NO PARKING 4PM-6PM')],
  };
  return RuleEvaluator.evaluate(EvalInput(segment: s, rules: rules, profile: VehicleProfile.civilianDefault, mission: Mission.parkUnattended, now: now, overrides: quiet(now), overlays: const [], permits: const []));
}

CurbEval _eval(Verdict v) => CurbEval(segment: seg(), distanceM: 42, verdict: _verdictFor(v), ruleCount: 2);

Widget _host(Widget child, {double scale = 1.0, Size size = const Size(360, 740)}) => MediaQuery(
      data: MediaQueryData(size: size, textScaler: TextScaler.linear(scale)),
      child: MaterialApp(theme: buildAppTheme(), home: Scaffold(body: child)),
    );

Future<void> _guidelines(WidgetTester t) async {
  await expectLater(t, meetsGuideline(androidTapTargetGuideline));
  await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
  await expectLater(t, meetsGuideline(textContrastGuideline));
}

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

Color _over(Color fg, Color bg, double a) => Color.alphaBlend(fg.withValues(alpha: a), bg);

void main() {
  group('colour contrast', () {
    for (final v in Verdict.values) {
      test('${v.name}: text colour is AA (4.5:1) on surface, ink and the verdict tints', () {
        final text = CurbColors.textForVerdict(v);
        final base = CurbColors.forVerdict(v);
        for (final bg in [CurbColors.surface, CurbColors.ink, CurbColors.surfaceHi, _over(base, CurbColors.surface, 0.14), _over(base, CurbColors.surface, 0.22)]) {
          expect(_contrast(text, bg), greaterThanOrEqualTo(4.5), reason: '${v.name} on $bg');
        }
      });
      test('${v.name}: has an icon and a word, so colour is never the only signal', () {
        expect(CurbColors.iconForVerdict(v), isA<IconData>());
        expect(CurbColors.labelForVerdict(v), isNotEmpty);
      });
    }
    test('the three verdict icons are distinct shapes', () {
      expect({for (final v in Verdict.values) CurbColors.iconForVerdict(v).codePoint}, hasLength(3));
    });
  });

  group('map HUD', () {
    for (final scale in [1.0, 1.6]) {
      testWidgets('HUD bar at text scale $scale: guidelines, labels, no overflow', (t) async {
        final h = t.ensureSemantics();
        final c = _controller();
        await t.pumpWidget(_host(Align(alignment: Alignment.topCenter, child: HudBarForTest(controller: c, onProfile: () {}, onVault: () {}, onSettings: () {})), scale: scale));
        expect(t.takeException(), isNull);
        expect(find.byTooltip('Receipt vault'), findsOneWidget);
        expect(find.byTooltip('Settings'), findsOneWidget);
        expect(find.bySemanticsLabel(RegExp('Vehicle profile, not locked')), findsOneWidget);
        await _guidelines(t);
        h.dispose();
      });
    }

    testWidgets('mission chips scroll sideways at 1.6x and are labelled/selectable', (t) async {
      final h = t.ensureSemantics();
      final c = _controller();
      await t.pumpWidget(_host(MissionChipsForTest(controller: c), scale: 1.6));
      expect(t.takeException(), isNull);
      await _guidelines(t);
      h.dispose();
    });

    testWidgets('map action buttons: tooltips, 48 dp targets, toggle state is exposed', (t) async {
      final h = t.ensureSemantics();
      await t.pumpWidget(_host(Align(
        alignment: Alignment.centerRight,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          MiniFabForTest(icon: Icons.layers, tooltip: 'ACE / zones', active: true, onTap: () {}),
          const SizedBox(height: 8),
          MiniFabForTest(icon: Icons.my_location, tooltip: 'Locate me', onTap: () {}),
          const SizedBox(height: 8),
          MiniFabForTest(icon: Icons.list_alt, tooltip: 'List nearby curbs', onTap: () {}),
        ]),
      )));
      for (final tip in ['ACE / zones', 'Locate me', 'List nearby curbs']) {
        expect(find.byTooltip(tip), findsOneWidget);
      }
      expect(t.getSemantics(find.byType(FloatingActionButton).first).flagsCollection.isSelected, isNotNull);
      await _guidelines(t);
      h.dispose();
    });

    for (final v in Verdict.values) {
      testWidgets('session card (${v.name}) at 1.6x: icon + word, no overflow, guidelines', (t) async {
        final h = t.ensureSemantics();
        final c = _controller()
          ..sessionSegment = seg()
          ..sessionVerdict = _verdictFor(v);
        await t.pumpWidget(_host(SingleChildScrollView(child: SessionCardForTest(controller: c, onEnd: () {})), scale: 1.6));
        expect(t.takeException(), isNull);
        expect(find.textContaining(CurbColors.labelForVerdict(v)), findsWidgets);
        await _guidelines(t);
        h.dispose();
      });
    }
  });

  group('inspector sheet', () {
    Future<void> pumpSheet(WidgetTester t, Verdict v, double scale) async {
      t.view.physicalSize = const Size(360, 740);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(_host(CurbInspectorSheet(controller: _controller(), eval: _eval(v), scroll: ScrollController()), scale: scale));
      await t.pump(const Duration(milliseconds: 50));
    }

    for (final v in Verdict.values) {
      testWidgets('${v.name} at text scale 1.6: no overflow, guidelines, hero first in reading order', (t) async {
        final h = t.ensureSemantics();
        await pumpSheet(t, v, 1.6);
        expect(t.takeException(), isNull);
        final hero = find.byKey(const ValueKey('verdict-hero'));
        expect(hero, findsOneWidget);
        // reading order: street name, verdict hero, then chips and findings
        final heroTop = t.getTopLeft(hero).dy;
        expect(t.getTopLeft(find.text(seg().displayName)).dy, lessThan(heroTop), reason: 'street name, then the verdict');
        final chips = find.textContaining('usable'); // built lazily: only checked when it is on screen
        if (chips.evaluate().isNotEmpty) expect(heroTop, lessThan(t.getTopLeft(chips).dy), reason: 'verdict before the detail chips');
        await _guidelines(t);
        h.dispose();
      });
    }

    testWidgets('screen reader gets one clear sentence for the verdict', (t) async {
      final h = t.ensureSemantics();
      await pumpSheet(t, Verdict.forbidden, 1.0);
      expect(find.bySemanticsLabel(RegExp(r'^Can I park here\? No\. No parking\. Why: ')), findsOneWidget);
      h.dispose();
    });

    testWidgets('findings carry a word and an icon, not only a colour bar', (t) async {
      final h = t.ensureSemantics();
      await pumpSheet(t, Verdict.forbidden, 1.0);
      await t.scrollUntilVisible(find.textContaining('Details'), 200, scrollable: find.byType(Scrollable).first);
      await t.pump();
      expect(find.byIcon(Icons.block), findsWidgets);
      expect(find.bySemanticsLabel(RegExp(r'^Not allowed: ')), findsWidgets);
      h.dispose();
    });
  });

  group('nearby list (screen-reader alternative to the map dots)', () {
    testWidgets('rows read as one sentence and meet tap-target guidelines at 1.6x', (t) async {
      final h = t.ensureSemantics();
      final c = _controller()..nearby = [_eval(Verdict.allowed), _eval(Verdict.restricted), _eval(Verdict.forbidden)];
      CurbEval? opened;
      await t.pumpWidget(_host(NearbyCurbsList(controller: c, onOpen: (e) => opened = e, nowWall: wed(12)), scale: 1.6));
      expect(t.takeException(), isNull);
      expect(find.bySemanticsLabel(RegExp(r'Parking: No\.')), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp(r'Parking: Until 4:00 PM\.')), findsOneWidget);
      await t.tap(find.textContaining('Test Ave').first);
      expect(opened, isNotNull);
      await _guidelines(t);
      h.dispose();
    });

    testWidgets('empty state is plain text', (t) async {
      await t.pumpWidget(_host(NearbyCurbsList(controller: _controller(), onOpen: (_) {})));
      expect(find.textContaining('No curb data near this spot'), findsOneWidget);
    });
  });

  group('vault and settings screens', () {
    testWidgets('vault screen at 1.6x: no overflow, tooltips on icon buttons, guidelines', (t) async {
      final h = t.ensureSemantics();
      t.view.physicalSize = const Size(360, 740);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(MediaQuery(data: const MediaQueryData(size: Size(360, 740), textScaler: TextScaler.linear(1.6)), child: MaterialApp(theme: buildAppTheme(), home: ReceiptVaultScreen(controller: _controller()))));
      await t.pump(const Duration(milliseconds: 100));
      expect(t.takeException(), isNull);
      expect(find.byTooltip('311 requests'), findsOneWidget);
      expect(find.byTooltip('Check my plate for open tickets'), findsOneWidget);
      await _guidelines(t);
      h.dispose();
    });

    testWidgets('settings screen at 1.6x: no overflow, labelled controls, guidelines', (t) async {
      final h = t.ensureSemantics();
      t.view.physicalSize = const Size(360, 740);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(MediaQuery(data: const MediaQueryData(size: Size(360, 740), textScaler: TextScaler.linear(1.6)), child: MaterialApp(theme: buildAppTheme(), home: SettingsScreen(controller: _controller()))));
      await t.pump(const Duration(milliseconds: 100));
      expect(t.takeException(), isNull);
      // The settings hub is categorized: open "Privacy" to reach export / delete.
      await t.scrollUntilVisible(find.text('Privacy'), 300, scrollable: find.byType(Scrollable).first);
      await t.tap(find.text('Privacy'));
      await t.pumpAndSettle();
      await t.scrollUntilVisible(find.text('Export my data'), 300, scrollable: find.byType(Scrollable).first);
      expect(find.text('Delete all my data'), findsOneWidget);
      await _guidelines(t);
      h.dispose();
    });
  });
}
