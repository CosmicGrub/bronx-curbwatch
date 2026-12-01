import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:bronx_curbwatch/features/map/experience/curb_line_geometry.dart';
import 'package:bronx_curbwatch/features/map/experience/map_camera_presets.dart';
import 'package:bronx_curbwatch/features/map/experience/map_motion_spec.dart';

double _m(LatLngPoint a, LatLngPoint b) {
  final dLat = (b.lat - a.lat) * 111320.0;
  final dLng = (b.lng - a.lng) * 111320.0 * math.cos(a.lat * math.pi / 180);
  return math.sqrt(dLat * dLat + dLng * dLng);
}

void main() {
  group('curbLine', () {
    test('length matches the segment (200 ft ≈ 61 m) and runs north for bearing 0', () {
      final l = curbLine(lat: 40.85, lng: -73.88, bearingDeg: 0, lengthFt: 200, offsetM: 0);
      expect(l, hasLength(2));
      expect(_m(l[0], l[1]), closeTo(60.96, 0.5));
      expect(l[1].lat, greaterThan(l[0].lat));
      expect((l[1].lng - l[0].lng).abs(), lessThan(1e-9));
    });
    test('right and left curbs sit on opposite sides', () {
      final r = curbLine(lat: 40.85, lng: -73.88, bearingDeg: 0, lengthFt: 100, side: CurbSide.right, offsetM: 4);
      final lf = curbLine(lat: 40.85, lng: -73.88, bearingDeg: 0, lengthFt: 100, side: CurbSide.left, offsetM: 4);
      expect(r.first.lng, greaterThan(-73.88)); // heading north, right side is east
      expect(lf.first.lng, lessThan(-73.88));
    });
    test('missing bearing or bad numbers yield no line (caller keeps the dot)', () {
      expect(curbLine(lat: 40.85, lng: -73.88, bearingDeg: null, lengthFt: 100), isEmpty);
      expect(curbLine(lat: double.nan, lng: -73.88, bearingDeg: 10, lengthFt: 100), isEmpty);
      expect(curbLine(lat: 95, lng: -73.88, bearingDeg: 10, lengthFt: 100), isEmpty);
      expect(curbLine(lat: 40.85, lng: -73.88, bearingDeg: double.infinity, lengthFt: 100), isEmpty);
    });
    test('absurd lengths are clamped to 20..400 ft', () {
      final tiny = curbLine(lat: 40.85, lng: -73.88, bearingDeg: 90, lengthFt: 0, offsetM: 0);
      final huge = curbLine(lat: 40.85, lng: -73.88, bearingDeg: 90, lengthFt: 99999, offsetM: 0);
      expect(_m(tiny[0], tiny[1]), closeTo(6.096, 0.2));
      expect(_m(huge[0], huge[1]), closeTo(121.92, 1.0));
    });
  });

  group('camera presets', () {
    test('flat is straight down, drive is the steepest and heading-up', () {
      expect(MapCameraPresets.flat.pitch, 0);
      expect(MapCameraPresets.drive.pitch, greaterThan(MapCameraPresets.tilt.pitch));
      expect(MapCameraPresets.drive.pitch, lessThanOrEqualTo(60));
      expect(MapCameraPresets.drive.headingUp, isTrue);
      expect(MapCameraPresets.tilt.headingUp, isFalse);
    });
    test('view button cycles and reduce motion removes the animation', () {
      expect(MapCameraPresets.next(MapViewMode.flat), MapViewMode.tilt);
      expect(MapCameraPresets.next(MapViewMode.drive), MapViewMode.flat);
      expect(MapCameraPresets.durationMs(MapCameraPresets.drive, reduceMotion: true), 0);
      expect(MapCameraPresets.durationMs(MapCameraPresets.drive, reduceMotion: false), greaterThan(0));
    });
  });

  group('motion spec', () {
    const s = MapMotionSpec();
    test('pulse is a bounded triangle wave and zero when motion is reduced', () {
      for (var t = 0; t < 5000; t += 37) {
        final v = s.pulse(t, reduceMotion: false);
        expect(v, inInclusiveRange(0.0, 1.0));
        expect(s.pulse(t, reduceMotion: true), 0);
      }
      expect(s.pulse(0, reduceMotion: false), 0);
      expect(s.pulse(s.pulsePeriodMs ~/ 2, reduceMotion: false), closeTo(1, 0.01));
    });
    test('frame interval follows the fps cap', () {
      expect(s.frameIntervalMs, 42);
      expect(const MapMotionSpec(maxFps: 30).frameIntervalMs, 33);
    });
  });
}
