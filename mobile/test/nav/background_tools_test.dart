import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/core/nav/battery_guard.dart';
import 'package:bronx_curbwatch/core/nav/dead_reckoning.dart';
import 'package:bronx_curbwatch/core/nav/fix_rate.dart';
import 'package:bronx_curbwatch/core/nav/nav_resume.dart';
import 'package:bronx_curbwatch/core/nav/router.dart' show walkingMps;
import 'package:bronx_curbwatch/core/nav/nav_geo.dart' show metersBetween;

void main() {
  group('NavResume', () {
    var now = DateTime(2026, 12, 2, 12);
    late MemoryResumeStore store;
    late NavResume r;
    setUp(() {
      now = DateTime(2026, 12, 2, 12);
      store = MemoryResumeStore();
      r = NavResume(store, clock: () => now);
    });

    test('nothing saved: nothing offered', () async => expect(await r.pending(), isNull));

    test('a started trip is offered, then gone after it finishes', () async {
      await r.started(label: 'Home', lat: 40.8, lng: -73.9, walking: false);
      final t = await r.pending();
      expect(t!.label, 'Home');
      expect(t.walking, isFalse);
      await r.finished();
      expect(await r.pending(), isNull);
    });

    test('an old trip is not offered and is removed', () async {
      await r.started(label: 'Home', lat: 40.8, lng: -73.9, walking: true);
      now = now.add(const Duration(hours: 3));
      expect(await r.pending(), isNull);
      expect(store.value, isNull);
    });

    test('damaged and out-of-city records are ignored', () async {
      store.value = '{not json';
      expect(await r.pending(), isNull);
      store.value = '{"l":"x","a":10.0,"o":10.0,"w":false,"t":1}';
      expect(await r.pending(), isNull);
    });
  });

  group('DeadReckoning', () {
    final t0 = DateTime(2026, 12, 2, 12);
    test('projects along the heading at the last speed', () {
      final d = DeadReckoning()..fix(lat: 40.8, lng: -73.9, speedMps: 10, headingDeg: 0, at: t0);
      final p = d.at(t0.add(const Duration(seconds: 10)))!;
      expect(p.estimated, isTrue);
      expect(metersBetween(40.8, -73.9, p.lat, p.lng), closeTo(100, 1));
      expect(p.lat, greaterThan(40.8)); // north
    });
    test('gives up after the gap, when slow, with no heading, or going backwards in time', () {
      final d = DeadReckoning()..fix(lat: 40.8, lng: -73.9, speedMps: 10, headingDeg: 90, at: t0);
      expect(d.at(t0.add(const Duration(seconds: 61))), isNull);
      expect(d.at(t0.subtract(const Duration(seconds: 1))), isNull);
      final slow = DeadReckoning()..fix(lat: 40.8, lng: -73.9, speedMps: 0.2, headingDeg: 90, at: t0);
      expect(slow.at(t0.add(const Duration(seconds: 5))), isNull);
      final noHeading = DeadReckoning()..fix(lat: 40.8, lng: -73.9, speedMps: 10, headingDeg: null, at: t0);
      expect(noHeading.at(t0.add(const Duration(seconds: 5))), isNull);
      d.reset();
      expect(d.at(t0.add(const Duration(seconds: 5))), isNull);
    });
  });

  test('fix rate: stopped is sparse, near a turn is dense, highway is wider', () {
    expect(FixRate.forState(speedMps: 0, metersToNextManeuver: 500).distanceFilterM, 10);
    expect(FixRate.forState(speedMps: 10, metersToNextManeuver: 100).distanceFilterM, 2);
    expect(FixRate.forState(speedMps: 10, metersToNextManeuver: 500).distanceFilterM, 4);
    expect(FixRate.forState(speedMps: 25, metersToNextManeuver: null).distanceFilterM, 8);
    expect(walkingMps, greaterThan(1)); // walking speed stays above the "stopped" threshold
  });

  group('BatteryGuard', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const ch = MethodChannel('test/battery');
    tearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, null));

    test('reports the native answer and opens settings', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, (c) async => c.method == 'batteryUnrestricted' ? false : true);
      final g = BatteryGuard(channel: ch, supported: () => true);
      expect(await g.unrestricted(), isFalse);
      expect(await g.openSettings(), isTrue);
    });
    test('unknown off Android and with an older native half', () async {
      expect(await BatteryGuard(channel: ch, supported: () => false).unrestricted(), isNull);
      expect(await BatteryGuard(channel: ch, supported: () => false).openSettings(), isFalse);
      expect(await BatteryGuard(channel: ch, supported: () => true).unrestricted(), isNull); // no handler: MissingPluginException
    });
    test('prompts only when restricted and not asked before', () {
      expect(BatteryGuard.shouldPrompt(unrestricted: false, alreadyAsked: false), isTrue);
      expect(BatteryGuard.shouldPrompt(unrestricted: false, alreadyAsked: true), isFalse);
      expect(BatteryGuard.shouldPrompt(unrestricted: true, alreadyAsked: false), isFalse);
      expect(BatteryGuard.shouldPrompt(unrestricted: null, alreadyAsked: false), isFalse);
    });
  });
}
