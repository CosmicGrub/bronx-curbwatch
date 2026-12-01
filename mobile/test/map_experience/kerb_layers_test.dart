import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/features/map/experience/curb_line_geometry.dart';
import 'package:bronx_curbwatch/features/map/experience/kerb_layers.dart';
import 'package:bronx_curbwatch/features/map/experience/map_motion_spec.dart';
import 'package:flutter_test/flutter_test.dart';

KerbInput _k({String id = 's1', double? axis = 90, double len = 100, String color = '#2ecc71'}) =>
    KerbInput(segmentId: id, lat: 40.85, lng: -73.86, axisDeg: axis, lengthFt: len, colorHex: color);

void main() {
  group('street axis drives the line (not the across-street bearing)', () {
    test('axis 90 (an east-west street) gives a line that runs east-west through the point', () {
      final pts = curbLine(lat: 40.85, lng: -73.86, bearingDeg: 90, lengthFt: 100);
      expect(pts[0].lat, closeTo(pts[1].lat, 1e-9));
      expect((pts[1].lng - pts[0].lng).abs(), greaterThan(0.0002));
    });
    test('axis 0 (a north-south street) runs north-south', () {
      final pts = curbLine(lat: 40.85, lng: -73.86, bearingDeg: 0, lengthFt: 100);
      expect(pts[0].lng, closeTo(pts[1].lng, 1e-9));
      expect((pts[1].lat - pts[0].lat).abs(), greaterThan(0.0002));
    });
    test('the axis has no travel sense: 90 and 270 cover the same stretch of kerb', () {
      final a = curbLine(lat: 40.85, lng: -73.86, bearingDeg: 90, lengthFt: 100);
      final b = curbLine(lat: 40.85, lng: -73.86, bearingDeg: 270, lengthFt: 100);
      expect({a[0].lng, a[1].lng}.map((v) => v.toStringAsFixed(7)).toSet(), {b[0].lng, b[1].lng}.map((v) => v.toStringAsFixed(7)).toSet());
    });
    test('the line is centred on the segment point (no hidden offset)', () {
      final pts = curbLine(lat: 40.85, lng: -73.86, bearingDeg: 33, lengthFt: 120);
      expect((pts[0].lat + pts[1].lat) / 2, closeTo(40.85, 1e-9));
      expect((pts[0].lng + pts[1].lng) / 2, closeTo(-73.86, 1e-9));
    });
  });

  group('buildKerbGeoJson', () {
    test('one LineString per usable curb, GeoJSON [lng, lat] order, colour and id as properties', () {
      final g = buildKerbGeoJson([_k(id: 'a'), _k(id: 'b', color: '#e74c3c')]);
      expect(g['type'], 'FeatureCollection');
      final f = (g['features'] as List).cast<Map<String, dynamic>>();
      expect(f.length, 2);
      expect(f[0]['properties'], containsPair('id', 'a'));
      expect(f[1]['properties'], containsPair('color', '#e74c3c'));
      final c = (f[0]['geometry']['coordinates'] as List).first as List;
      expect(c[0], closeTo(-73.86, 0.001)); // longitude first
      expect(c[1], closeTo(40.85, 0.001));
    });
    test('skips curbs with no street axis or a non-finite length instead of guessing', () {
      final g = buildKerbGeoJson([_k(axis: null), _k(axis: double.nan), _k(len: double.nan), _k(id: 'ok')]);
      final f = g['features'] as List;
      expect(f.length, 1);
      expect((f.single as Map)['properties']['id'], 'ok');
    });
    test('empty input is a valid empty collection', () {
      expect((buildKerbGeoJson(const [])['features'] as List), isEmpty);
    });
    test('every feature is JSON-encodable (no NaN, no records, no objects)', () {
      expect(() => buildKerbGeoJson([_k()]).toString(), returnsNormally);
      final f = (buildKerbGeoJson([_k()])['features'] as List).single as Map;
      for (final p in f['geometry']['coordinates'] as List) {
        expect((p as List).every((v) => v is double && v.isFinite), isTrue);
      }
    });
  });

  group('car halo', () {
    test('no session means no feature; a session means one point', () {
      expect((buildCarGeoJson(null, null)['features'] as List), isEmpty);
      expect((buildCarGeoJson(40.8, -73.9)['features'] as List).length, 1);
      expect((buildCarGeoJson(double.nan, -73.9)['features'] as List), isEmpty);
    });
    test('haloAt stays within sane bounds and is a still ring at zero intensity', () {
      final still = haloAt(0), peak = haloAt(1);
      expect(still.radius, lessThan(peak.radius));
      expect(still.opacity, greaterThan(peak.opacity));
      expect(haloAt(-5).radius, still.radius);
      expect(haloAt(9).radius, peak.radius);
      expect(peak.opacity, greaterThan(0));
    });
    test('pulse is 0 under reduce motion and bounded otherwise', () {
      const spec = MapMotionSpec();
      for (var t = 0; t < 4000; t += 37) {
        expect(spec.pulse(t, reduceMotion: true), 0);
        final v = spec.pulse(t, reduceMotion: false);
        expect(v, inInclusiveRange(0, 1));
      }
    });
  });

  group('CurbSegment.axisDeg from the pack row', () {
    Map<String, Object?> row([Object? axis = 90.5]) => {
          'segment_id': 's', 'boro_code': 'B', 'street': 'X ST', 'from_street': null, 'to_street': null, 'side_label': 'N', 'side_name': 'North',
          'opposite_segment_id': null, 'lat': 40.85, 'lng': -73.86, 'bearing_deg': 0.0, 'length_ft': 100.0, 'usable_curb_length_ft': 100.0,
          'zone_type': 'R', 'is_parkway': 0, 'ace_routes': null, 'flood_prone': 0, 'feeder_m': null,
          if (axis != null) 'axis_deg': axis,
        };
    test('reads axis_deg, and an older pack without the column gives null (no line, dot still drawn)', () {
      expect(CurbSegment.fromRow(row()).axisDeg, 90.5);
      expect(CurbSegment.fromRow(row(null)).axisDeg, isNull);
    });
    test('bearingDeg (across the street) and axisDeg (along it) stay separate fields', () {
      final s = CurbSegment.fromRow(row(12));
      expect(s.bearingDeg, 0.0);
      expect(s.axisDeg, 12.0);
    });
  });
}
