import 'package:bronx_curbwatch/core/diagnostics/safe_error.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('bare and labelled coordinates never reach the log', () {
    expect(scrubSensitive('fix at 40.844812, -73.864801 failed'), 'fix at <coord> failed');
    expect(scrubSensitive('LatLng(lat: 40.8448, lng: -73.8648)'), 'LatLng(lat=<coord>, lng=<coord>)');
    expect(scrubSensitive('latitude=40.8448&longitude=-73.8648'), contains('<coord>'));
    expect(scrubSensitive('latitude=40.8448&longitude=-73.8648').contains('40.84'), isFalse);
  });

  test('ordinary diagnostics survive: versions, line numbers, durations', () {
    const s = 'package:foo/bar.dart 123:45  v1.2.3 took 3.5 s';
    expect(scrubSensitive(s), s);
  });
}
