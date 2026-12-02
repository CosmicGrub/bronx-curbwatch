import 'dart:math' as math;

import 'package:bronx_curbwatch/core/location/geo_utils.dart';
import 'package:bronx_curbwatch/features/map/experience/accuracy_ring.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const lat = 40.8448, lng = -73.8648; // the Bronx

  test('every vertex lies radius metres from the centre, at any radius and latitude', () {
    for (final c in [(lat, lng), (0.5, 10.0), (60.0, -120.0)]) {
      for (final r in [3.0, 8.0, 25.0, 120.0, 500.0]) {
        final ring = AccuracyRing.polygon(c.$1, c.$2, r);
        expect(ring.length, AccuracyRing.steps + 1);
        for (final p in ring) {
          expect(haversineM(c.$1, c.$2, p[0], p[1]), closeTo(r, r * 0.002 + 0.001), reason: 'centre $c radius $r');
        }
      }
    }
  });

  test('the ring is closed and east-west spread widens with latitude', () {
    final ring = AccuracyRing.polygon(lat, lng, 100);
    expect(ring.first, ring.last);
    final lngs = ring.map((p) => p[1]), lats = ring.map((p) => p[0]);
    final dLng = lngs.reduce(math.max) - lngs.reduce(math.min);
    final dLat = lats.reduce(math.max) - lats.reduce(math.min);
    expect(dLng / dLat, closeTo(1 / math.cos(lat * math.pi / 180), 0.01)); // ~1.32 in the Bronx
  });

  test('centre of the ring is the fix', () {
    final ring = AccuracyRing.polygon(lat, lng, 40)..removeLast();
    final cLat = ring.map((p) => p[0]).reduce((a, b) => a + b) / ring.length;
    final cLng = ring.map((p) => p[1]).reduce((a, b) => a + b) / ring.length;
    expect(haversineM(lat, lng, cLat, cLng), lessThan(0.05));
  });

  test('unusable input draws nothing instead of a wrong circle', () {
    expect(AccuracyRing.polygon(double.nan, lng, 10), isEmpty);
    expect(AccuracyRing.polygon(lat, double.infinity, 10), isEmpty);
    expect(AccuracyRing.polygon(90, lng, 10), isEmpty);
    expect(AccuracyRing.polygon(lat, lng, 0), isEmpty);
    expect(AccuracyRing.polygon(lat, lng, -5), isEmpty);
    expect(AccuracyRing.polygon(lat, lng, 10, vertices: 3), isEmpty);
    expect(AccuracyRing.radiusFor(0), isNull);
    expect(AccuracyRing.radiusFor(double.nan), isNull);
    expect(AccuracyRing.radiusFor(-1), isNull);
  });

  test('radius is the accuracy, capped at 500 m', () {
    expect(AccuracyRing.radiusFor(7.5), 7.5);
    expect(AccuracyRing.radiusFor(5000), 500);
  });

  test('longitude wraps at the date line', () {
    final ring = AccuracyRing.polygon(10, 179.9999, 100);
    for (final p in ring) {
      expect(p[1], inInclusiveRange(-180, 180));
    }
  });

  test('pixel size halves per zoom out and shrinks toward the poles', () {
    final a = AccuracyRing.pixelRadius(8, lat, 18.5);
    expect(a, closeTo(50, 2)); // 8 m at zoom 18.5 in the Bronx
    expect(AccuracyRing.pixelRadius(8, lat, 17.5), closeTo(a / 2, 0.001));
    expect(AccuracyRing.pixelRadius(8, 0, 18.5), lessThan(a)); // at the equator a metre is fewer pixels than at 40.8 N
    expect(AccuracyRing.pixelRadius(8, 60, 18.5), greaterThan(a));
  });

  test('style is calm: no pure white or black, low opacity, both themes', () {
    for (final dark in [false, true]) {
      final s = AccuracyRing.style(dark: dark);
      for (final hex in [s.fillHex, s.outlineHex]) {
        expect(hex, matches(RegExp(r'^#[0-9A-F]{6}$')));
        expect(hex, isNot('#FFFFFF'));
        expect(hex, isNot('#000000'));
      }
      expect(s.fillOpacity, inInclusiveRange(0.05, 0.25));
    }
  });
}
