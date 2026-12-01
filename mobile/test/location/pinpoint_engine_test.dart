import 'dart:async';

import 'package:bronx_curbwatch/core/location/pinpoint_engine.dart';
import 'package:flutter_test/flutter_test.dart';

PinpointSample s(double lat, double lng, double acc, DateTime t, {double? h}) =>
    PinpointSample(lat: lat, lng: lng, accuracyM: acc, time: t, headingDeg: h);

void main() {
  final now = DateTime.utc(2026, 12, 1, 12);

  test('one tight fresh reading is exact', () {
    final r = PinpointEngine.best([s(40.82, -73.91, 5, now)], now)!;
    expect(r.quality, PinpointQuality.exact);
    expect(r.accuracyM, 5);
    expect(r.zoom, 18.5);
  });

  test('picks the tight readings and weights them over a loose one', () {
    final r = PinpointEngine.best([
      s(40.8200, -73.9100, 4, now),
      s(40.8200, -73.9100, 5, now),
      s(40.8300, -73.9200, 60, now), // loose reading far away must not drag the answer
    ], now)!;
    expect((r.lat - 40.82).abs() < 1e-4, isTrue);
    expect(r.samples, 2);
    expect(r.accuracyM, greaterThanOrEqualTo(2.8)); // never claims much better than the best single reading
  });

  test('an old cached position is flagged stale, never live', () {
    final old = now.subtract(const Duration(hours: 3));
    final r = PinpointEngine.best([s(40.82, -73.91, 4, old)], now)!;
    expect(r.isStale, isTrue);
    expect(PinpointEngine.describe(r), contains('older position'));
  });

  test('a fresh reading beats a better but old one', () {
    final old = now.subtract(const Duration(minutes: 10));
    final r = PinpointEngine.best([s(40.80, -73.90, 3, old), s(40.82, -73.91, 12, now)], now)!;
    expect((r.lat - 40.82).abs() < 1e-6, isTrue);
    expect(r.quality, PinpointQuality.good);
  });

  test('invalid readings are ignored', () {
    expect(PinpointEngine.best([s(0, 0, 5, now), s(double.nan, -73.9, 5, now), s(40.8, -73.9, -1, now), s(95, -73.9, 5, now)], now), isNull);
  });

  test('quality bands and zoom follow accuracy', () {
    expect(PinpointEngine.qualityFor(8, ageSeconds: 1), PinpointQuality.exact);
    expect(PinpointEngine.qualityFor(20, ageSeconds: 1), PinpointQuality.good);
    expect(PinpointEngine.qualityFor(50, ageSeconds: 1), PinpointQuality.rough);
    expect(PinpointEngine.qualityFor(51, ageSeconds: 1), PinpointQuality.poor);
    expect(PinpointEngine.qualityFor(5, ageSeconds: 61), PinpointQuality.stale);
    expect(PinpointEngine.zoomForAccuracy(30), 17);
    expect(PinpointEngine.zoomForAccuracy(200), 16);
  });

  test('heading comes from the newest moving sample', () {
    final r = PinpointEngine.best([s(40.82, -73.91, 6, now.subtract(const Duration(seconds: 3)), h: 90), s(40.82, -73.91, 6, now, h: 270)], now)!;
    expect(r.headingDeg, 270);
  });

  test('gather stops early once a sample is accurate enough', () async {
    final c = StreamController<PinpointSample>();
    final f = PinpointEngine.gather(c.stream, limit: const Duration(seconds: 5));
    c.add(s(40.82, -73.91, 40, now));
    c.add(s(40.82, -73.91, 6, now));
    c.add(s(40.82, -73.91, 3, now)); // arrives after the target was met
    final out = await f.timeout(const Duration(seconds: 2));
    expect(out.length, greaterThanOrEqualTo(2));
    await c.close();
  });

  test('gather returns what it has at the time limit', () async {
    final c = StreamController<PinpointSample>();
    final f = PinpointEngine.gather(c.stream, limit: const Duration(milliseconds: 150));
    c.add(s(40.82, -73.91, 35, now));
    final out = await f;
    expect(out.single.accuracyM, 35);
    await c.close();
  });

  test('failure messages are plain and distinct', () {
    final all = PinpointFailure.values.map(PinpointEngine.describeFailure).toSet();
    expect(all.length, PinpointFailure.values.length);
  });
}
