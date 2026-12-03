// ignore_for_file: deprecated_member_use

import 'package:bronx_curbwatch/core/session/arrival_plan.dart';
import 'package:bronx_curbwatch/core/session/discovery_controller.dart';
import 'package:bronx_curbwatch/core/sync/geosearch.dart';
import 'package:bronx_curbwatch/features/map/discovery_panel.dart';
import 'package:bronx_curbwatch/features/map/map_overlay_layout.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fake_session.dart';
import 'helpers.dart';

DiscoveryController _disc() => DiscoveryController(
      geo: GeoSearchClient(client: MockClient((r) async => http.Response('{"features":[]}', 200))),
      arrival: ArrivalPlan(),
      nowWall: () => wed(12),
      nearSegments: (a, b, c, d) async => [],
      estimate: (s, at) async => throw UnimplementedError(),
      garagesNear: (a, b) async => const [],
      visibleSegments: () => const [],
    );

Widget _app({required Size size, required double hudHeight, required DiscoveryController d, double textScale = 1.0}) {
  final c = fakeSession();
  return MediaQuery(
    data: MediaQueryData(size: size, textScaler: TextScaler.linear(textScale), padding: const EdgeInsets.only(top: 24, bottom: 16)),
    child: MaterialApp(
      home: Scaffold(
        body: Stack(children: [
          MapOverlayLayout(
            hud: Container(key: const ValueKey('hud-content'), height: hudHeight, color: Colors.blueGrey),
            panel: DiscoveryPanel(controller: c, discovery: d, onRecentre: (_, __) {}),
            actions: Column(mainAxisSize: MainAxisSize.min, children: [
              for (var i = 0; i < 5; i++) const SizedBox(width: 56, height: 56, child: ColoredBox(color: Colors.teal)),
            ]),
          ),
        ]),
      ),
    ),
  );
}

void main() {
  const sizes = {
    '320x568': Size(320, 568),
    '360x640': Size(360, 640),
    // Galaxy Z Fold 5, in logical dp: cover screen, unfolded portrait-ish, unfolded wide (~1812x2176 px at ~2.6x).
    'fold5-cover 344x882': Size(344, 882),
    'fold5-inner 690x829': Size(690, 829),
    'fold5-inner-landscape 829x690': Size(829, 690),
    // Galaxy Tab S9 FE (10.9 in, 2304x1440 px): portrait and landscape.
    'tabS9FE-portrait 800x1280': Size(800, 1280),
    'tabS9FE-landscape 1280x800': Size(1280, 800),
  };
  // 130 = bare HUD + chips; 360 = HUD + session card; 900 = every banner at once (must scroll inside its cap).
  const hudHeights = [130.0, 360.0, 900.0];

  for (final e in sizes.entries) {
    for (final hh in hudHeights) {
      testWidgets('${e.key}, HUD ${hh.round()} dp: no overflow, panel never overlaps the HUD or the actions', (t) async {
        t.view.physicalSize = e.value;
        t.view.devicePixelRatio = 1.0;
        addTearDown(t.view.reset);
        final d = _disc();
        addTearDown(d.dispose);
        await t.pumpWidget(_app(size: e.value, hudHeight: hh, d: d));
        // Open the panel fully: focus the search field so the arrival chips and layer toggle show too.
        await t.tap(find.byType(TextField));
        await t.pump();
        d.setLayer(true);
        await t.pump();
        expect(t.takeException(), isNull, reason: 'no RenderFlex overflow');

        final hud = t.getRect(find.byKey(MapOverlayLayout.hudKey));
        final panel = t.getRect(find.byKey(MapOverlayLayout.panelKey));
        final actions = t.getRect(find.byKey(MapOverlayLayout.actionsKey));
        expect(hud.overlaps(panel), isFalse, reason: 'hud $hud vs panel $panel');
        expect(hud.overlaps(actions), isFalse, reason: 'hud $hud vs actions $actions');
        expect(panel.overlaps(actions), isFalse, reason: 'panel $panel vs actions $actions');
        final screen = Offset.zero & e.value;
        for (final r in [hud, panel, actions]) {
          expect(screen.contains(r.topLeft) && screen.contains(r.bottomRight), isTrue, reason: '$r is on screen');
        }
        expect(panel.height, lessThanOrEqualTo(e.value.height * 0.42 + 0.01));
        expect(hud.height, lessThanOrEqualTo(e.value.height * 0.5 + 0.01));
      });
    }
  }

  testWidgets('large text (1.6x) at 320x568 still does not overflow and keeps the search row visible', (t) async {
    t.view.physicalSize = const Size(320, 568);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final d = _disc();
    addTearDown(d.dispose);
    await t.pumpWidget(_app(size: const Size(320, 568), hudHeight: 360, d: d, textScale: 1.6));
    await t.tap(find.byType(TextField));
    await t.pump();
    d.setLayer(true);
    await t.pump();
    expect(t.takeException(), isNull);
    expect(find.byType(TextField), findsOneWidget);
    expect(t.getRect(find.byKey(MapOverlayLayout.hudKey)).overlaps(t.getRect(find.byKey(MapOverlayLayout.panelKey))), isFalse);
  });

  testWidgets('the panel body scrolls when its content is taller than its cap', (t) async {
    t.view.physicalSize = const Size(320, 568);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final d = _disc();
    addTearDown(d.dispose);
    await t.pumpWidget(_app(size: const Size(320, 568), hudHeight: 130, d: d));
    await t.tap(find.byType(TextField));
    await t.pump();
    d.setLayer(true);
    await t.pump();
    final scroll = t.state<ScrollableState>(find.descendant(of: find.byKey(const ValueKey('discovery-panel-scroll')), matching: find.byType(Scrollable)));
    expect(scroll.position.maxScrollExtent, greaterThan(0), reason: 'chips + legend + disclaimer exceed 42% of 568 dp, so they must scroll');
  });

  testWidgets('interactive controls in the panel meet the Android 48 dp tap target and have labels', (t) async {
    t.view.physicalSize = const Size(360, 640);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    final handle = t.ensureSemantics();
    final d = _disc();
    addTearDown(d.dispose);
    await t.pumpWidget(_app(size: const Size(360, 640), hudHeight: 130, d: d));
    await t.tap(find.byType(TextField));
    await t.pump();
    await expectLater(t, meetsGuideline(androidTapTargetGuideline));
    await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
    expect(find.bySemanticsLabel(RegExp('Destination search and parking likelihood')), findsWidgets);
    handle.dispose();
  });
}
