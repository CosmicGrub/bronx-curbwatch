import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/settings/app_settings.dart';
import 'package:bronx_curbwatch/core/transit/transit_context.dart';
import 'package:bronx_curbwatch/core/transit/transit_models.dart';
import 'package:bronx_curbwatch/features/map/experience/transit_layers.dart';
import 'package:flutter_test/flutter_test.dart';

const _lat = 40.8296, _lng = -73.9262; // near Yankee Stadium

TransitStation _station({String id = 'S1', double dLat = 0.002}) =>
    TransitStation(
        complexId: id,
        name: '161 St-Yankee Stadium',
        lat: _lat + dLat,
        lng: _lng,
        routes: const ['4', 'B', 'D'],
        kind: 'subway',
        ada: 1);

void main() {
  group('route names match across lists', () {
    test('normalize', () {
      expect(AceRoute.normalize('Bx12-SBS'), 'BX12');
      expect(AceRoute.normalize('BX12 SBS'), 'BX12');
      expect(AceRoute.normalize('bx12'), 'BX12');
      expect(AceRoute.normalize('Bx41-SBS'), AceRoute.normalize('BX41'));
      expect(AceRoute.normalize('Bx1'), isNot(AceRoute.normalize('Bx12')));
    });
  });

  group('transit notes', () {
    test('nothing near gives no notes', () {
      expect(
          TransitContext.compute(
              lat: _lat,
              lng: _lng,
              stations: const [],
              entrances: const [],
              busStops: const [],
              busLanes: const [],
              ace: const [],
              metersPerMinute: 80),
          isEmpty);
    });

    test(
        'nearest entrance is preferred over the station point, with minutes and step-free wording',
        () {
      final notes = TransitContext.compute(
        lat: _lat,
        lng: _lng,
        stations: [_station()],
        entrances: [
          TransitEntrance(
              id: 'E1',
              complexId: 'S1',
              lat: _lat + 0.001,
              lng: _lng,
              entry: true,
              exit: true)
        ],
        busStops: const [],
        busLanes: const [],
        ace: const [],
        metersPerMinute: 80,
      );
      expect(notes, hasLength(1));
      final t = notes.first.text;
      expect(t, contains('161 St-Yankee Stadium (4 B D)'));
      expect(t, contains('entrance'));
      expect(t, contains('straight line'));
      expect(t, contains('Step-free'));
      expect(notes.first.caution, isFalse);
    });

    test('an exit-only entrance does not count as the way in', () {
      final notes = TransitContext.compute(
        lat: _lat,
        lng: _lng,
        stations: [_station()],
        entrances: [
          TransitEntrance(
              id: 'E1',
              complexId: 'S1',
              lat: _lat + 0.0001,
              lng: _lng,
              entry: false,
              exit: true)
        ],
        busStops: const [],
        busLanes: const [],
        ace: const [],
        metersPerMinute: 80,
      );
      // the station has no entry entrance in the pack, so the station point (222 m away) is used instead
      expect(notes.single.text, contains('station'));
    });

    test(
        'bus stop within 25 m is a caution that says the legal length is on the sign',
        () {
      final notes = TransitContext.compute(
        lat: _lat,
        lng: _lng,
        stations: const [],
        entrances: const [],
        busStops: const [
          BusStop(
              stopId: 'B1',
              name: 'E 161 St',
              lat: _lat + 0.0001,
              lng: _lng,
              routes: ['BX6', 'BX13'])
        ],
        busLanes: const [],
        ace: const [],
        metersPerMinute: 80,
      );
      expect(notes.single.caution, isTrue);
      expect(notes.single.text, contains('No Standing'));
      expect(notes.single.text, contains('posted sign'));
      expect(notes.single.text, contains('BX13 BX6'));
    });

    test(
        'a bus stop 40 m away is not flagged but its camera status can be (wider radius)',
        () {
      final notes = TransitContext.compute(
        lat: _lat,
        lng: _lng,
        stations: const [],
        entrances: const [],
        busStops: const [
          BusStop(
              stopId: 'B1',
              name: 'E 161 St',
              lat: _lat + 0.00036,
              lng: _lng,
              routes: ['BX12'])
        ],
        busLanes: const [],
        ace: const [
          AceRoute(route: 'Bx12-SBS', status: 'fining', startDate: '2025-01-01')
        ],
        metersPerMinute: 80,
      );
      expect(notes.where((n) => n.kind == TransitNoteKind.busStop), isEmpty);
      final cam = notes.singleWhere((n) => n.kind == TransitNoteKind.camera);
      expect(cam.text, contains('Bx12-SBS'));
      expect(cam.text, contains('not confirmed'));
      expect(cam.caution, isTrue);
    });

    test('warning-period routes are information, not a caution', () {
      final notes = TransitContext.compute(
        lat: _lat,
        lng: _lng,
        stations: const [],
        entrances: const [],
        busStops: const [
          BusStop(
              stopId: 'B1', name: 'x', lat: _lat, lng: _lng, routes: ['BX21'])
        ],
        busLanes: const [],
        ace: const [AceRoute(route: 'Bx21', status: 'warning', startDate: '')],
        metersPerMinute: 80,
      );
      final cam = notes.singleWhere((n) => n.kind == TransitNoteKind.camera);
      expect(cam.caution, isFalse);
      expect(cam.text, contains('warning period'));
    });

    test('a bus lane on the block is a caution that points to the signs', () {
      final notes = TransitContext.compute(
        lat: _lat,
        lng: _lng,
        stations: const [],
        entrances: const [],
        busStops: const [],
        busLanes: [
          BusLane(
              segmentId: 'L1',
              street: 'E 161 ST',
              lat: _lat + 0.0001,
              lng: _lng,
              coords: const [],
              hours: '7AM-7PM')
        ],
        ace: const [],
        metersPerMinute: 80,
      );
      expect(notes.single.kind, TransitNoteKind.busLane);
      expect(notes.single.text, contains('7AM-7PM'));
      expect(notes.single.text, contains('signs'));
    });
  });

  group('GeoJSON builders', () {
    test('coordinates are lng,lat and short lines are skipped', () {
      final g = buildLinesGeoJson(const [
        TransitLine(
            routeId: '4',
            shapeId: 'a',
            kind: 'subway',
            name: '4',
            coords: [
              [40.8, -73.9],
              [40.81, -73.91]
            ]),
        TransitLine(
            routeId: 'x',
            shapeId: 'b',
            kind: 'subway',
            name: 'x',
            coords: [
              [40.8, -73.9]
            ]),
      ]);
      final f = (g['features'] as List).single as Map<String, dynamic>;
      expect(
          ((f['geometry'] as Map)['coordinates'] as List).first, [-73.9, 40.8]);
    });

    test(
        'buses can be left out and colours come from our own set, not MTA artwork',
        () {
      const subway = TransitLine(
          routeId: '4',
          shapeId: 'a',
          kind: 'subway',
          name: '4',
          coords: [
            [0, 0],
            [1, 1]
          ]);
      const bus = TransitLine(
          routeId: 'BX12',
          shapeId: 'b',
          kind: 'bus-sbs',
          name: 'BX12',
          coords: [
            [0, 0],
            [1, 1]
          ]);
      expect(
          (buildLinesGeoJson([subway, bus], buses: false)['features'] as List),
          hasLength(1));
      expect(kSubwayPalette, contains(lineColorFor(subway)));
      expect(lineColorFor(bus), '#2E9BFF');
      expect(lineColorFor(subway), lineColorFor(subway)); // stable
    });

    test('station labels carry the routes', () {
      final g = buildStationsGeoJson([_station()]);
      expect(
          (((g['features'] as List).single as Map)['properties']
              as Map)['label'],
          '161 St-Yankee Stadium (4 B D)');
    });

    test('zone labels sit inside the zone and the words are honest', () {
      final z = OverlayZone(
          overlayId: 'z',
          kind: 'IBZ',
          name: 'Hunts Point',
          polygon: const [
            GeoPoint(40.0, -73.0),
            GeoPoint(40.0, -72.9),
            GeoPoint(40.1, -72.9),
            GeoPoint(40.1, -73.0)
          ]);
      final g = buildZoneLabelsGeoJson([z]);
      final c = (((g['features'] as List).single as Map)['geometry']
          as Map)['coordinates'] as List;
      expect(c[0], closeTo(-72.95, 1e-9));
      expect(c[1], closeTo(40.05, 1e-9));
      expect(ZoneInfo.of(z).body, contains('approximate'));
    });
  });

  test(
      'transit radius setting defaults to 600 m, round-trips and repairs bad values',
      () {
    expect(const AppSettings().transitRadius, TransitRadius.m600);
    final s = AppSettings.parse({'transitRadius': 'm1200'}).settings;
    expect(s.transitRadius.meters, 1200);
    expect(AppSettings.parse(s.toJson()).settings.transitRadius,
        TransitRadius.m1200);
    expect(
        AppSettings.parse({'transitRadius': 'nonsense'}).settings.transitRadius,
        TransitRadius.m600);
  });

  group('camera status is worked out for today, not frozen at build time', () {
    const r = AceRoute(route: 'Q65', status: 'warning', startDate: '2026-10-12');
    test('warning inside 60 days, fining after', () {
      expect(r.statusAt(DateTime(2026, 11, 1)), 'warning');
      expect(r.statusAt(DateTime(2026, 12, 12)), 'fining');
    });
    test('unreadable date keeps the stored status', () {
      expect(const AceRoute(route: 'x', status: 'unknown', startDate: '').statusAt(DateTime(2030)), 'unknown');
    });
  });
}
