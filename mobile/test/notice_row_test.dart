// ignore_for_file: deprecated_member_use
import 'package:bronx_curbwatch/core/l10n/curb_l10n.dart';
import 'package:bronx_curbwatch/core/l10n/curb_locales.dart';
import 'package:bronx_curbwatch/core/models/override_state.dart';
import 'package:bronx_curbwatch/core/theme/app_theme.dart';
import 'package:bronx_curbwatch/features/map/bronx_map_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_session.dart';

OverrideState _ov({bool snow = false, bool flood = false}) => OverrideState(
      calendar: const {},
      schoolInSessionToday: false,
      snowAlert: snow,
      floodWarning: flood,
      stadiumLockoutStart: null,
      stadiumLockoutEnd: null,
      nextStadiumLockoutStart: null,
      tfrActive: false,
      fetchedAt: DateTime.now().toUtc(),
      fromServer: true,
    );

Widget _host(Widget c, {double scale = 1}) => MediaQuery(
      data: MediaQueryData(size: const Size(360, 740), textScaler: TextScaler.linear(scale)),
      child: MaterialApp(theme: buildAppTheme(), home: Scaffold(body: SingleChildScrollView(child: c))),
    );

void main() {
  setUp(() => CurbL10n.use(CurbLocales.en));

  testWidgets('nothing to say: no row', (t) async {
    final c = fakeSession();
    c.overrides = _ov();
    c.packInfo = {'source': 'nyc-open-data'};
    await t.pumpWidget(_host(NoticeRowForTest(controller: c, onDemoTap: () {})));
    expect(find.byKey(const ValueKey('notice-row')), findsNothing);
  });

  testWidgets('one notice shows on its own, no "more"', (t) async {
    final c = fakeSession();
    c.overrides = _ov(snow: true);
    c.packInfo = {'source': 'nyc-open-data'};
    await t.pumpWidget(_host(NoticeRowForTest(controller: c, onDemoTap: () {})));
    expect(find.text(CurbL10n.t.hudWinterBanner), findsOneWidget);
    expect(find.textContaining('more'), findsNothing);
  });

  testWidgets('several notices collapse to one line and expand on tap, in order, at 1.6x text', (t) async {
    final c = fakeSession();
    c.overrides = _ov(snow: true, flood: true);
    c.packInfo = {'source': 'fixture-synthetic'};
    await t.pumpWidget(_host(NoticeRowForTest(controller: c, onDemoTap: () {}), scale: 1.6));
    expect(find.text(CurbL10n.t.hudDemoBanner), findsOneWidget, reason: 'demo data is the most important notice');
    expect(find.text(CurbL10n.t.hudWinterBanner), findsNothing);
    expect(find.text('+2 more'), findsOneWidget);
    expect(t.getSize(find.byKey(const ValueKey('notice-row'))).height, greaterThanOrEqualTo(48));
    await t.tap(find.byKey(const ValueKey('notice-row')));
    await t.pump();
    expect(find.text(CurbL10n.t.hudWinterBanner), findsOneWidget);
    expect(find.text(CurbL10n.t.hudFloodBanner), findsOneWidget);
    expect(find.text('Less'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.tap(find.byKey(const ValueKey('notice-row')));
    await t.pump();
    expect(find.text(CurbL10n.t.hudWinterBanner), findsNothing);
  });

  testWidgets('a lone demo notice opens Settings', (t) async {
    final c = fakeSession();
    c.overrides = _ov();
    c.packInfo = {'source': 'fixture-synthetic'};
    var taps = 0;
    await t.pumpWidget(_host(NoticeRowForTest(controller: c, onDemoTap: () => taps++)));
    await t.tap(find.byKey(const ValueKey('notice-row')));
    expect(taps, 1);
  });
}
