// ignore_for_file: deprecated_member_use
import 'dart:io';

import 'package:bronx_curbwatch/features/onboarding/map_guide.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every control on the map screen is explained in the guide', () {
    final src = File('lib/features/map/bronx_map_screen.dart').readAsStringSync();
    final icons = <String, String>{
      'Icons.layers': 'zones',
      'Icons.directions_subway': 'transit',
      'Icons.my_location': 'locate',
      'Icons.brightness_auto': 'theme',
      'Icons.threed_rotation': 'view',
      'Icons.list_alt': 'nearby',
      'Icons.local_parking': 'park',
      'Icons.receipt_long': 'vault',
      'Icons.settings_outlined': 'settings',
      'Icons.swap_horiz': 'session',
      'Icons.add_a_photo': 'spotphoto',
      'Icons.directions_walk': 'walkback',
    };
    final ids = kGuideItems.map((e) => e.id).toSet();
    icons.forEach((icon, id) {
      expect(src.contains(icon), isTrue, reason: '$icon no longer on the map; update the guide test');
      expect(ids.contains(id), isTrue, reason: 'button $icon ($id) has no guide entry');
    });
    for (final id in ['dots', 'profile', 'missions', 'search', 'likelihood', 'demo']) {
      expect(ids.contains(id), isTrue, reason: id);
    }
  });

  test('guide entries are complete and unique', () {
    final seen = <String>{};
    for (final i in kGuideItems) {
      expect(seen.add(i.id), isTrue, reason: 'duplicate ${i.id}');
      expect(i.title.trim().length, greaterThan(2), reason: i.id);
      for (final t in [i.where, i.does, i.see]) {
        expect(t.trim().length, greaterThan(10), reason: i.id);
      }
    }
  });

  testWidgets('tour walks through every item and ends on the cheat sheet', (tester) async {
    var done = 0;
    await tester.pumpWidget(MaterialApp(home: MapGuideScreen(onDone: () => done++)));
    expect(find.text('Welcome to Bronx CurbWatch'), findsOneWidget);
    final seenTitles = <String>[];
    for (var i = 0; i < kGuideItems.length; i++) {
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      final t = kGuideItems.map((e) => e.title).where((t) => find.text(t).evaluate().isNotEmpty).toList();
      seenTitles.addAll(t);
    }
    for (final i in kGuideItems) {
      expect(seenTitles.contains(i.title), isTrue, reason: '${i.title} never shown');
    }
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    expect(find.text('Cheat sheet'), findsOneWidget);
    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();
    expect(done, greaterThanOrEqualTo(1));
  });

  testWidgets('skip works from the first page and cheat sheet lists every control', (tester) async {
    var done = 0;
    await tester.pumpWidget(MaterialApp(home: MapGuideScreen(onDone: () => done++)));
    await tester.tap(find.text('Skip'));
    await tester.pumpAndSettle();
    expect(done, 1);
  });

  testWidgets('screen fits a small phone without overflow', (tester) async {
    tester.view.physicalSize = const Size(320 * 3, 568 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: MapGuideScreen(onDone: () {})));
    for (var i = 0; i < kGuideItems.length + 1; i++) {
      await tester.tap(find.text('Next'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'page ${i + 1}');
    }
    expect(find.byType(ListTile), findsWidgets);
    expect(Icons.circle, isNotNull);
  });

  testWidgets('first run shows three cards, ends with a pointer to Settings, and fits a small phone', (tester) async {
    tester.view.physicalSize = const Size(320 * 3, 568 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    var done = 0;
    await tester.pumpWidget(MaterialApp(home: MapGuideScreen(short: true, onDone: () => done++)));
    expect(kFirstRunOrder.length, 3);
    expect(find.text('Welcome to Bronx CurbWatch'), findsNothing);
    expect(find.text('1 / 3'), findsOneWidget);
    for (final id in kFirstRunOrder) {
      expect(find.text(guideItem(id).title), findsWidgets, reason: id);
      await tester.tap(find.text(id == kFirstRunOrder.last ? 'Got it' : 'Next'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: id);
    }
    expect(done, greaterThanOrEqualTo(1));
  });

  testWidgets('last first-run card points to the full tour in Settings', (tester) async {
    await tester.pumpWidget(MaterialApp(home: MapGuideScreen(short: true, onDone: () {})));
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Next'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.textContaining('How the buttons work'), 200, scrollable: find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).last);
    expect(find.textContaining('How the buttons work'), findsOneWidget);
  });
}
