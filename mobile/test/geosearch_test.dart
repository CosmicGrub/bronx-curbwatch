import 'dart:convert';
import 'dart:io';

import 'package:bronx_curbwatch/core/sync/geosearch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Live response captured from geosearch.planninglabs.nyc on 2026-12-01.
String fixture() => File('test/fixtures/geosearch_yankee.json').readAsStringSync();

void main() {
  group('parse', () {
    test('real fixture: three places, GeoJSON lng/lat order handled', () {
      final p = GeoSearchClient.parse(fixture())!;
      expect(p, hasLength(3));
      expect(p.first.label, 'YANKEE STADIUM, Bronx, NY, USA');
      expect(p.first.name, 'YANKEE STADIUM');
      expect(p.first.lat, closeTo(40.82882, 1e-6));
      expect(p.first.lng, closeTo(-73.926474, 1e-6));
      expect(p.first.borough, 'Bronx');
      expect(p.first.confidence, 1);
    });

    test('non-JSON and wrong-shape bodies return null', () {
      expect(GeoSearchClient.parse('<html>502</html>'), isNull);
      expect(GeoSearchClient.parse('[]'), isNull);
      expect(GeoSearchClient.parse('{"features":"x"}'), isNull);
      expect(GeoSearchClient.parse('{}'), isNull);
    });

    test('empty feature list is a valid empty result', () {
      expect(GeoSearchClient.parse('{"features":[]}'), isEmpty);
    });

    test('features with bad geometry, missing label or out-of-range coordinates are skipped', () {
      final body = jsonEncode({
        'features': [
          {'geometry': {'coordinates': [-73.9]}, 'properties': {'label': 'short coords'}},
          {'geometry': {'coordinates': ['a', 'b']}, 'properties': {'label': 'strings'}},
          {'geometry': {'coordinates': [-73.9, 140.0]}, 'properties': {'label': 'lat out of range'}},
          {'geometry': {'coordinates': [-73.9, 40.8]}, 'properties': {'name': 'no label'}},
          {'geometry': {'coordinates': [-73.9, 40.8]}, 'properties': {'label': '   '}},
          'not a map',
          {'geometry': {'coordinates': [-73.9, 40.8]}, 'properties': {'label': ' OK, Bronx '}},
        ],
      });
      final p = GeoSearchClient.parse(body)!;
      expect(p, hasLength(1));
      expect(p.single.label, 'OK, Bronx');
      expect(p.single.name, 'OK, Bronx'); // falls back to label
      expect(p.single.borough, isNull);
    });
  });

  group('client', () {
    test('builds the documented request and returns parsed places', () async {
      late Uri seen;
      final c = GeoSearchClient(client: MockClient((r) async {
        seen = r.url;
        return http.Response(fixture(), 200);
      }));
      final r = await c.search('  1 Yankee Stadium Bronx ', size: 3);
      expect(r.ok, isTrue);
      expect(r.places, hasLength(3));
      expect(seen.scheme, 'https');
      expect(seen.host, 'geosearch.planninglabs.nyc');
      expect(seen.path, '/v2/search');
      expect(seen.queryParameters['text'], '1 Yankee Stadium Bronx');
      expect(seen.queryParameters['boundary.country'], 'USA');
      expect(seen.queryParameters['size'], '3');
    });

    test('too-short text does not hit the network', () async {
      var calls = 0;
      final c = GeoSearchClient(client: MockClient((r) async {
        calls++;
        return http.Response('{}', 200);
      }));
      final r = await c.search(' a ');
      expect(r.error, GeoSearchError.empty);
      expect(calls, 0);
    });

    test('no match is ok with an empty list and a helpful message', () async {
      final c = GeoSearchClient(client: MockClient((r) async => http.Response('{"features":[]}', 200)));
      final r = await c.search('zzzzqq');
      expect(r.ok, isTrue);
      expect(r.places, isEmpty);
      expect(r.message, contains('No NYC address'));
    });

    test('HTTP 500 maps to server error', () async {
      final c = GeoSearchClient(client: MockClient((r) async => http.Response('boom', 500)));
      expect((await c.search('Fordham Road')).error, GeoSearchError.server);
    });

    test('offline (SocketException and ClientException) maps to offline', () async {
      final a = GeoSearchClient(client: MockClient((r) async => throw const SocketException('no route')));
      expect((await a.search('Fordham Road')).error, GeoSearchError.offline);
      final b = GeoSearchClient(client: MockClient((r) async => throw http.ClientException('dns')));
      final rb = await b.search('Fordham Road');
      expect(rb.error, GeoSearchError.offline);
      expect(rb.message, contains('Offline'));
    });

    test('slow server maps to timeout', () async {
      final c = GeoSearchClient(
        timeout: const Duration(milliseconds: 20),
        client: MockClient((r) async {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          return http.Response(fixture(), 200);
        }),
      );
      expect((await c.search('Fordham Road')).error, GeoSearchError.timeout);
    });

    test('garbage 200 body maps to badResponse and never throws', () async {
      final c = GeoSearchClient(client: MockClient((r) async => http.Response('<html>', 200)));
      final r = await c.search('Fordham Road');
      expect(r.error, GeoSearchError.badResponse);
      expect(r.places, isEmpty);
    });

    test('unexpected exception types are contained', () async {
      final c = GeoSearchClient(client: MockClient((r) async => throw StateError('weird')));
      expect((await c.search('Fordham Road')).error, GeoSearchError.badResponse);
    });
  });
}
