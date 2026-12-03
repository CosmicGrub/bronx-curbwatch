// ignore_for_file: deprecated_member_use
import 'dart:io';

import 'package:bronx_curbwatch/core/ui/adaptive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('window classes at the owner\'s two devices', () {
    expect(windowClassFor(344), WindowClass.compact, reason: 'Fold 5 cover screen');
    expect(windowClassFor(690), WindowClass.medium, reason: 'Fold 5 unfolded');
    expect(windowClassFor(829), WindowClass.medium);
    expect(windowClassFor(800), WindowClass.medium, reason: 'Tab S9 FE portrait');
    expect(windowClassFor(1280), WindowClass.expanded, reason: 'Tab S9 FE landscape');
  });

  for (final w in [344.0, 690.0, 800.0, 1280.0]) {
    testWidgets('AdaptiveBody at ${w.round()} dp: never wider than ${kReadingMaxWidth.round()}, full width when narrower', (t) async {
      t.view.physicalSize = Size(w, 900);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(
        home: Scaffold(body: AdaptiveBody(child: ListView(children: [for (var i = 0; i < 30; i++) ListTile(title: Text('Row $i'))]))),
      ));
      final box = t.getSize(find.byType(ListView));
      expect(box.width, w < kReadingMaxWidth ? w : kReadingMaxWidth);
      expect(t.takeException(), isNull);
    });
  }

  testWidgets('folding mid-use (344 -> 690 -> 344 dp) keeps state and throws nothing', (t) async {
    final counter = ValueNotifier<int>(0);
    Widget app() => MaterialApp(
          home: Scaffold(
            body: AdaptiveBody(
              child: ValueListenableBuilder<int>(
                valueListenable: counter,
                builder: (_, v, __) => Column(children: [Text('count $v'), for (var i = 0; i < 5; i++) const ListTile(title: Text('x'))]),
              ),
            ),
          ),
        );
    addTearDown(t.view.reset);
    t.view.devicePixelRatio = 1.0;
    t.view.physicalSize = const Size(344, 882);
    await t.pumpWidget(app());
    counter.value = 7;
    await t.pump();
    t.view.physicalSize = const Size(690, 829);
    await t.pump();
    expect(find.text('count 7'), findsOneWidget);
    t.view.physicalSize = const Size(344, 882);
    await t.pump();
    expect(find.text('count 7'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  test('manifest never locks orientation or disables resizing (Fold 5 and Tab S9 FE need both)', () {
    final m = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(m.contains('screenOrientation'), isFalse);
    expect(m.contains('resizeableActivity="false"'), isFalse);
    expect(m.contains('maxAspectRatio'), isFalse);
    for (final c in ['screenSize', 'smallestScreenSize', 'screenLayout', 'orientation', 'density']) {
      expect(m.contains(c), isTrue, reason: 'configChanges must include $c so folding does not restart the activity');
    }
  });

  test('navigation pane: full width on phone and Fold cover, left pane on Fold open and Tab S9 FE', () {
    expect(navPaneMaxWidth(344), isNull);
    expect(navPaneMaxWidth(360), isNull);
    expect(navPaneMaxWidth(690), kOverlayCardMaxWidth);
    expect(navPaneMaxWidth(800), kOverlayCardMaxWidth);
    expect(navPaneMaxWidth(1280), kOverlayCardMaxWidth);
  });

  test('upcoming-turn list needs width and height', () {
    expect(showUpcomingSteps(344, 882), isFalse);
    expect(showUpcomingSteps(690, 829), isTrue);
    expect(showUpcomingSteps(829, 690), isTrue);
    expect(showUpcomingSteps(800, 1280), isTrue);
    expect(showUpcomingSteps(1280, 800), isTrue);
    expect(showUpcomingSteps(900, 380), isFalse, reason: 'a landscape phone has no room');
  });
}
