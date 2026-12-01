import 'package:bronx_curbwatch/core/location/side_inference.dart';
import 'package:bronx_curbwatch/core/location/travel_heading.dart';
import 'package:bronx_curbwatch/core/location/walk_back.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/settings/app_settings.dart';
import 'package:bronx_curbwatch/core/vault/park_record.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // A north-south street at the Bronx's latitude: curb A is ~7 m east of centre, curb B ~7 m west.
  const lat = 40.85;
  const eastLng = -73.8599, westLng = -73.8601;

  group('SideInference', () {
    bool? run(double heading, {double? axis = 0, double aLng = eastLng, double bLng = westLng}) =>
        SideInference.rightCurbIsA(headingDeg: heading, axisDeg: axis, aLat: lat, aLng: aLng, bLat: lat, bLng: bLng);

    test('driving north: the right curb is the east one', () => expect(run(0), isTrue));
    test('driving south: the right curb is the west one', () => expect(run(180), isFalse));
    test('small heading error still works', () {
      expect(run(15), isTrue);
      expect(run(350), isTrue);
      expect(run(195), isFalse);
    });
    test('heading across the street gives no answer', () {
      expect(run(90), isNull);
      expect(run(270), isNull);
      expect(run(45), isNull);
    });
    test('missing axis falls back to the curb pair geometry', () {
      expect(run(0, axis: null), isTrue);
      expect(run(180, axis: null), isFalse);
    });
    test('curbs too close together give no answer', () => expect(run(0, aLng: -73.86, bLng: -73.86001), isNull));
    test('invalid heading gives no answer', () {
      expect(run(-1), isNull);
      expect(run(double.nan), isNull);
    });
    test('A on the west and B on the east flips the answer', () => expect(run(0, aLng: westLng, bLng: eastLng), isFalse));
  });

  group('TravelHeading.acceptHeading', () {
    final now = DateTime.utc(2026, 12, 1, 12);
    double? run({double h = 90, double speed = 6, int ageS = 20}) => GeolocatorTravelHeading.acceptHeading(
        heading: h, speedMps: speed, at: now.subtract(Duration(seconds: ageS)), now: now, maxAge: const Duration(seconds: 90), minSpeedMps: 2);
    test('fresh, moving, valid', () => expect(run(), 90));
    test('stale is rejected', () => expect(run(ageS: 600), isNull));
    test('stationary is rejected (heading is noise)', () => expect(run(speed: 0.3), isNull));
    test('invalid values rejected', () {
      expect(run(h: -1), isNull);
      expect(run(h: 360), isNull);
      expect(run(h: double.nan), isNull);
      expect(run(speed: double.nan), isNull);
    });
  });

  group('WalkBack', () {
    test('distance, direction and text', () {
      final w = WalkBack.from(lat: lat, lng: -73.86, carLat: lat + 0.0027, carLng: -73.86); // ~300 m north
      expect(w.compass, 'N');
      expect(w.distanceM, closeTo(300, 5));
      expect(w.distanceText, '300 m');
      expect(w.minutes(80), 4);
      expect(w.atCar, isFalse);
    });
    test('kilometres and all eight points', () {
      expect(WalkBack(distanceM: 1460, bearing: 0).distanceText, '1.5 km');
      const names = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
      for (var i = 0; i < 8; i++) {
        expect(WalkBack(distanceM: 100, bearing: i * 45.0).compass, names[i]);
      }
      expect(WalkBack(distanceM: 100, bearing: 359).compass, 'N');
    });
    test('at the car the guidance hides; at least 1 minute', () {
      expect(WalkBack(distanceM: 39, bearing: 0).atCar, isTrue);
      expect(WalkBack(distanceM: 41, bearing: 0).atCar, isFalse);
      expect(WalkBack(distanceM: 5, bearing: 0).minutes(80), 1);
    });
  });

  group('directions links', () {
    test('Google link per mode', () {
      for (final m in TravelMode.values) {
        final u = WalkBack.directionsUri(40.85, -73.86, m, ios: false);
        expect(u.host, 'www.google.com');
        expect(u.queryParameters['destination'], '40.850000,-73.860000');
        expect(u.queryParameters['travelmode'], m.googleName);
      }
      expect(WalkBack.directionsUri(40.85, -73.86, TravelMode.walk, ios: false).queryParameters['travelmode'], 'walking');
    });
    test('Apple link per mode', () {
      final u = WalkBack.directionsUri(40.85, -73.86, TravelMode.walk, ios: true);
      expect(u.host, 'maps.apple.com');
      expect(u.queryParameters['daddr'], '40.850000,-73.860000');
      expect(u.queryParameters['dirflg'], 'w');
      expect(WalkBack.directionsUri(1, 2, TravelMode.transit, ios: true).queryParameters['dirflg'], 'r');
      expect(WalkBack.directionsUri(1, 2, TravelMode.drive, ios: true).queryParameters['dirflg'], 'd');
    });
    test('the link carries only the destination (no origin, no plate, no session id)', () {
      final u = WalkBack.directionsUri(40.85, -73.86, TravelMode.walk, ios: false);
      expect(u.queryParameters.keys.toSet(), {'api', 'destination', 'travelmode'});
    });
  });

  group('ParkRecord', () {
    ParkingSession s0() => ParkingSession(id: 's1', segmentId: 'seg1', lat: 40.85, lng: -73.86, startedAt: DateTime.utc(2026, 12, 1, 12), source: SessionSource.manual);
    test('stores what is known and nothing more', () {
      final d = ParkRecord.dataFor(session: s0(), segment: null, verdict: null, accuracyM: 7.5, method: 'gps', ambiguous: true, dataRevision: 'r1', sideNote: 'right side');
      expect(d['sessionId'], 's1');
      expect(d['accuracyM'], 7.5);
      expect(d['ambiguous'], true);
      expect(d['sideNote'], 'right side');
      expect(d['dataRevision'], 'r1');
      expect(d.containsKey('verdict'), isFalse);
      expect(d.containsKey('plate'), isFalse); // the plate is never copied into the record
      expect(d.containsKey('flippedAt'), isFalse);
      final f = ParkRecord.dataFor(session: s0(), segment: null, verdict: null, accuracyM: 7.5, method: 'gps', ambiguous: true, dataRevision: 'r1', flippedAt: DateTime.utc(2026, 12, 1, 13));
      expect(f['flippedAt'], '2026-12-01T13:00:00.000Z');
      expect(f['accuracyM'], 7.5); // the original fix details survive a flip
    });
    test('latestFor and summary', () {
      VaultEntry e(String id, DateTime at, Map<String, Object?> data, [VaultKind k = VaultKind.parkRecord]) =>
          VaultEntry(id: id, kind: k, capturedAt: at, rawText: '', data: data);
      final t = DateTime.utc(2026, 12, 1);
      final l = [
        e('a', t, {'sessionId': 's1'}),
        e('b', t.add(const Duration(minutes: 1)), {'sessionId': 's1', 'street': 'Main St', 'side': 'North', 'verdict': 'allowed', 'headline': 'Legal'}),
        e('c', t.add(const Duration(hours: 1)), {'sessionId': 's1'}, VaultKind.spotPhoto),
      ];
      expect(ParkRecord.latestFor(l, 's1')?.id, 'b');
      expect(ParkRecord.latestFor(l, 's2'), isNull);
      expect(ParkRecord.summary(l[1]), 'Main St · North · allowed · Legal');
      expect(VaultEntry.fromRow(l[1].toRow()).kind, VaultKind.parkRecord);
    });
  });

  group('settings', () {
    test('both new switches default ON, round-trip, and reset with their section', () {
      const d = AppSettings();
      expect(d.parkRecord, isTrue);
      expect(d.autoSide, isTrue);
      final off = const AppSettings(parkRecord: false, autoSide: false);
      final back = AppSettings.parse(off.toJson()).settings;
      expect(back.parkRecord, isFalse);
      expect(back.autoSide, isFalse);
      expect(off.resetFields(AppSettings.fieldsBySection[SettingsSection.privacy]!).parkRecord, isTrue);
      expect(off.resetFields(AppSettings.fieldsBySection[SettingsSection.parking]!).autoSide, isTrue);
    });
  });
}
