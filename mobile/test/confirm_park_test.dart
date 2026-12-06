// ignore_for_file: deprecated_member_use
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/features/map/confirm_park_listener.dart';

import 'fake_session.dart';

class FakeRequests implements LaunchRequests {
  FakeRequests(this.queue);
  final List<bool> queue;
  int calls = 0;
  @override
  Future<bool> takeConfirmPark() async {
    calls++;
    return queue.isEmpty ? false : queue.removeAt(0);
  }
}

void main() {
  Future<int> run(WidgetTester t, FakeRequests r, {String? tap}) async {
    var saved = 0;
    await t.pumpWidget(MaterialApp(
      home: ConfirmParkListener(controller: fakeSession(), requests: r, onSave: () async => saved++, child: const Scaffold(body: Text('MAP'))),
    ));
    await t.pumpAndSettle();
    if (tap != null) {
      await t.tap(find.byKey(ValueKey(tap)));
      await t.pumpAndSettle();
    }
    return saved;
  }

  testWidgets('no request: nothing is shown', (t) async {
    final saved = await run(t, FakeRequests([false]));
    expect(find.text('Save where you parked?'), findsNothing);
    expect(saved, 0);
  });
  testWidgets('a request shows the question and saves nothing until Save', (t) async {
    final saved = await run(t, FakeRequests([true]));
    expect(find.text('Save where you parked?'), findsOneWidget);
    expect(saved, 0);
  });
  testWidgets('Save parks once', (t) async {
    expect(await run(t, FakeRequests([true]), tap: 'confirm-park-save'), 1);
    expect(find.text('Save where you parked?'), findsNothing);
  });
  testWidgets('Cancel parks nothing', (t) async {
    expect(await run(t, FakeRequests([true]), tap: 'confirm-park-cancel'), 0);
  });
  testWidgets('the dialog names no street or plate', (t) async {
    await run(t, FakeRequests([true]));
    final texts = t.widgetList<Text>(find.byType(Text)).map((w) => w.data ?? '').join(' ');
    expect(RegExp(r'\d').hasMatch(texts.replaceAll('MAP', '')), isFalse);
  });
  testWidgets('resuming the app checks again and asks again for a new request', (t) async {
    final r = FakeRequests([false, true]);
    await run(t, r);
    expect(find.text('Save where you parked?'), findsNothing);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.text('Save where you parked?'), findsOneWidget);
    expect(r.calls, greaterThanOrEqualTo(2));
  });
  test('Dart and Kotlin agree on the channel and method names', () {
    final dart = File('lib/features/map/confirm_park_listener.dart').readAsStringSync();
    final kt = File('android/app/src/main/kotlin/com/bronxcurbwatch/MainActivity.kt').readAsStringSync();
    expect(dart.contains("'com.bronxcurbwatch/launch'") && kt.contains('"com.bronxcurbwatch/launch"'), isTrue);
    expect(dart.contains("'takeConfirmPark'") && kt.contains('"takeConfirmPark"'), isTrue);
    expect(kt.contains('com.bronxcurbwatch.action.CONFIRM_PARK'), isTrue);
    expect(File('android/app/src/main/res/xml/shortcuts.xml').readAsStringSync().contains('com.bronxcurbwatch.action.CONFIRM_PARK'), isTrue);
  });
}
