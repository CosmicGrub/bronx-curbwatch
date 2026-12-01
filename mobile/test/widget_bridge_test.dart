import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:bronx_curbwatch/core/automotive/automotive_bridge.dart';
import 'package:bronx_curbwatch/core/automotive/session_deadline.dart';

// Team K: the home-screen widget must show the deadline the driver has to obey, and the Dart payload must match what Kotlin reads.
void main() {
  final t = DateTime.utc(2026, 12, 2, 16);
  group('sessionDeadline', () {
    test('meter paid past a restriction that starts earlier: the earlier time wins', () {
      expect(sessionDeadline(paidUntil: t.add(const Duration(hours: 2)), moveByInstant: t), t);
    });
    test('restriction later than the meter: the meter end wins', () {
      expect(sessionDeadline(paidUntil: t, moveByInstant: t.add(const Duration(hours: 5))), t);
    });
    test('only one input', () {
      expect(sessionDeadline(paidUntil: t), t);
      expect(sessionDeadline(moveByInstant: t), t);
      expect(sessionDeadline(), isNull);
    });
  });

  group('Dart <-> Kotlin session contract', () {
    final kt = File('android/app/src/main/kotlin/com/bronxcurbwatch/auto/AutomotiveState.kt').readAsStringSync();
    final fromMap = kt.substring(kt.indexOf('class ParkedSession'), kt.indexOf('object AutomotiveState'));
    final readKeys = RegExp(r'm\["(\w+)"\]').allMatches(fromMap).map((m) => m.group(1)!).toSet();

    test('every key Kotlin reads is sent by Dart and vice versa', () {
      final payload = CarSessionPayload(
        segmentId: 's', title: 'T', sideName: 'North', oppositeSideName: 'South', statusLine: 'ok', lat: 1, lng: 2, expiresAtMs: 5,
      ).toMap();
      expect(payload.keys.toSet(), readKeys);
    });

    test('widget model, strings and manifest wiring exist', () {
      final provider = File('android/app/src/main/kotlin/com/bronxcurbwatch/CurbWidgetProvider.kt').readAsStringSync();
      expect(provider, contains('WidgetModel.of('));
      expect(provider, contains('ACTION_EXPIRE'));
      expect(File('android/app/src/main/AndroidManifest.xml').readAsStringSync(), contains('.CurbWidgetProvider'));
      // an inactive session is sent as {active:false} and Kotlin turns it into "no car parked"
      expect(kt, contains('m["active"] == false'));
    });
  });
}
