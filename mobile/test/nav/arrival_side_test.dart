import 'package:bronx_curbwatch/core/nav/nav_geo.dart';
import 'package:flutter_test/flutter_test.dart';

// 1e-4 deg lat ~ 11.1 m; 1e-4 deg lng at 40.8N ~ 8.4 m.
const _c = 40.8;
List<LatLngPoint> _northbound() => [for (var i = 0; i <= 10; i++) LatLngPoint(_c + i * 0.0001, -73.9)];

void main() {
  test('northbound: a point east is on the right, west on the left', () {
    final r = _northbound();
    final endLat = r.last.lat;
    expect(arrivalSideOf(r, endLat, -73.9 + 0.0003), 1);
    expect(arrivalSideOf(r, endLat, -73.9 - 0.0003), -1);
  });

  test('southbound flips the answer for the same point', () {
    final r = _northbound().reversed.toList();
    final endLat = r.last.lat;
    expect(arrivalSideOf(r, endLat, -73.9 + 0.0003), -1);
    expect(arrivalSideOf(r, endLat, -73.9 - 0.0003), 1);
  });

  test('a destination on the street line itself gives no side', () {
    final r = _northbound();
    expect(arrivalSideOf(r, r.last.lat, -73.9 + 0.00003), 0, reason: '~2.5 m off the line is not decisive');
    expect(arrivalSideOf(r, r.last.lat, -73.9), 0);
  });

  test('degenerate routes give no side', () {
    expect(arrivalSideOf(const [], _c, -73.9), 0);
    expect(arrivalSideOf([const LatLngPoint(_c, -73.9)], _c, -73.9), 0);
    expect(arrivalSideOf([const LatLngPoint(_c, -73.9), const LatLngPoint(_c, -73.9)], _c, -73.8999), 0);
  });

  test('uses the last stretch, not the whole route (a final turn changes the side)', () {
    // north for 100 m, then east for 30 m; a point to the south of the last stretch is on the right of eastbound travel
    final r = [
      for (var i = 0; i <= 9; i++) LatLngPoint(_c + i * 0.0001, -73.9),
      for (var j = 1; j <= 4; j++) LatLngPoint(_c + 0.0009, -73.9 + j * 0.0001),
    ];
    expect(arrivalSideOf(r, _c + 0.0009 - 0.0002, -73.9 + 0.0004), 1);
    expect(arrivalSideOf(r, _c + 0.0009 + 0.0002, -73.9 + 0.0004), -1);
  });
}
