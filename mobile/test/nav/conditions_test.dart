import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:bronx_curbwatch/core/nav/conditions.dart';
import 'package:bronx_curbwatch/core/nav/geocoder.dart';
import 'package:bronx_curbwatch/core/nav/live_feeds.dart';
import 'package:bronx_curbwatch/core/nav/road_graph.dart';

void main() {
  late RoadGraph g;
  late Geocoder geo;
  late TrafficModel traffic;
  late CongestionZone zone;

  setUpAll(() {
    g = RoadGraph.fromBytes(File('assets/nav/nyc_roads.cwg').readAsBytesSync());
    geo = Geocoder(g);
    traffic = TrafficModel.fromJsonString(File('assets/nav/speed_profile.json').readAsStringSync());
    zone = CongestionZone.fromGraph(g)!;
  });

  test('traffic model: rush hour is slower than 3 a.m., weekday evening slower than Sunday morning', () {
    final tue5pm = DateTime(2026, 12, 1, 17); // a Tuesday
    final tue3am = DateTime(2026, 12, 1, 3);
    final sun9am = DateTime(2026, 11, 29, 9);
    for (final b in [1, 2, 3, 4, 5]) {
      expect(traffic.factor(b, tue5pm), greaterThan(traffic.factor(b, tue3am) + 0.2), reason: 'borough $b');
      expect(traffic.factor(b, tue5pm), greaterThan(traffic.factor(b, sun9am)), reason: 'borough $b');
    }
    expect(traffic.factor(2, tue3am), closeTo(1.0, 0.05));
  });

  test('congestion zone follows 60th Street', () {
    expect(zone.contains(40.7580, -73.9855), isTrue); // Times Square
    expect(zone.contains(40.7359, -73.9911), isTrue); // Union Square
    expect(zone.contains(40.7074, -74.0113), isTrue); // Wall Street
    expect(zone.contains(40.7725, -73.9835), isFalse); // Lincoln Center, north of 62nd
    expect(zone.contains(40.8075, -73.9626), isFalse); // Columbia
    expect(zone.contains(40.7850, -73.9680), isFalse); // Upper West Side
  });

  test('rush hour changes the time of the same route, not the route validity', () {
    final c = RouteConditions(graph: g, traffic: traffic, zone: zone);
    final r = c.makeRouter();
    final a = geo.snapFor(geo.search('E 149 St & Grand Concourse').first)!;
    final b = geo.snapFor(geo.search('E 188 St & Grand Concourse').first)!;
    final night = r.route(a, b, when: DateTime(2026, 12, 1, 3))!;
    final rush = r.route(a, b, when: DateTime(2026, 12, 1, 17))!;
    expect(rush.timeS, greaterThan(night.timeS * 1.15));
  });

  test('snow slows the route and prefers plow-priority streets', () {
    final c = RouteConditions(graph: g, traffic: traffic, zone: zone);
    final r = c.makeRouter();
    final a = geo.snapFor(geo.search('E 149 St & Grand Concourse').first)!;
    final b = geo.snapFor(geo.search('E 233 St & White Plains Rd').first)!;
    final clear = r.route(a, b, when: DateTime(2026, 12, 1, 12))!;
    c.weather = WeatherKind.snow;
    final snow = r.route(a, b, when: DateTime(2026, 12, 1, 12))!;
    expect(snow.timeS, greaterThan(clear.timeS * 1.2));
    int unprioritised(List<int> edges) => edges.where((e) => g.segs[g.eSeg[e]].snowClass == 0 && g.segs[g.eSeg[e]].rwType == 1).length;
    expect(unprioritised(snow.edges), lessThanOrEqualTo(unprioritised(clear.edges)));
  });

  test('closure lines close the matching street only', () {
    final s = geo.search('Grand Concourse, Bronx').first;
    final seg = s.seg!;
    final mid = g.pointOnSeg(seg, g.polyLengthM(seg) / 2);
    final good = ClosureLine(street: 'GRAND CONCOURSE', points: [mid, mid]);
    final wrongName = ClosureLine(street: 'E 149 STREET', points: [mid, mid]);
    expect(RouteConditions.matchClosures(g, [good]), contains(seg));
    expect(RouteConditions.matchClosures(g, [wrongName]), isNot(contains(seg)));
    final c = RouteConditions(graph: g, traffic: traffic, zone: zone)..closedSegs = {seg};
    final r = c.makeRouter();
    final a = g.snapToSegment(seg, mid.lat, mid.lng);
    final b = geo.snapFor(geo.search('E 188 St & Grand Concourse').first)!;
    final plan = r.route(a, b);
    // starting on a closed street is allowed (you are already on it); no later edge may use it
    if (plan != null) expect(plan.edges.skip(1).map((e) => g.eSeg[e]), isNot(contains(seg)));
  });

  test('weather text classification', () {
    expect(LiveFeeds.classify('Light Snow'), WeatherKind.snow);
    expect(LiveFeeds.classify('Freezing Rain'), WeatherKind.ice);
    expect(LiveFeeds.classify('Showers And Thunderstorms'), WeatherKind.heavyRain);
    expect(LiveFeeds.classify('Chance Light Rain'), WeatherKind.rain);
    expect(LiveFeeds.classify('Patchy Fog'), WeatherKind.fog);
    expect(LiveFeeds.classify('Mostly Sunny'), WeatherKind.clear);
  });

  test('live feeds parse closures and weather, never send the user position, and fail safe offline', () async {
    final seen = <Uri>[];
    final client = MockClient((req) async {
      seen.add(req.url);
      if (req.url.host == 'data.cityofnewyork.us') {
        return http.Response(
            jsonEncode([
              {
                'onstreetname': 'GRAND CONCOURSE',
                'purpose': 'WATER MAIN',
                'work_end_date': '2026-12-20T00:00:00.000',
                'the_geom': {
                  'type': 'MultiLineString',
                  'coordinates': [
                    [
                      [-73.92, 40.82],
                      [-73.921, 40.821]
                    ]
                  ]
                }
              },
              {'onstreetname': 'BAD'}
            ]),
            200);
      }
      if (req.url.path.startsWith('/points/')) {
        return http.Response(jsonEncode({'properties': {'forecastHourly': 'https://api.weather.gov/gridpoints/OKX/1,1/forecast/hourly'}}), 200);
      }
      return http.Response(jsonEncode({'properties': {'periods': [{'shortForecast': 'Heavy Snow'}]}}), 200);
    });
    final f = LiveFeeds(client: client);
    final closures = await f.closures();
    expect(closures, hasLength(1)); // the malformed row is dropped
    expect(closures!.first.street, 'GRAND CONCOURSE');
    expect(await f.weather(2), WeatherKind.snow);
    final pointCall = seen.firstWhere((u) => u.path.startsWith('/points/'));
    expect(pointCall.path, contains('40.8448,-73.8648')); // the fixed Bronx reference point, not a user fix
    // cached: no new requests
    final n = seen.length;
    await f.closures();
    await f.weather(2);
    expect(seen.length, n);

    final offline = LiveFeeds(client: MockClient((_) async => throw const SocketException('offline')));
    expect(await offline.closures(), isNull);
    expect(await offline.weather(3), WeatherKind.clear);
    expect(math.max(1, 1), 1);
  });

  group('weather is never claimed clear when it was not checked', () {
    test('offline gives null from weatherOrNull', () async {
      final f = LiveFeeds(client: MockClient((_) async => throw const SocketException('offline')));
      expect(await f.weatherOrNull(2), isNull);
    });

    test('a forecast link on another host, scheme or port is refused', () async {
      for (final bad in [
        'https://evil.example/gridpoints/x',
        'http://api.weather.gov/gridpoints/x',
        'https://api.weather.gov:8443/gridpoints/x',
        'https://user@api.weather.gov/gridpoints/x',
        'https://api.weather.gov.evil.example/x',
      ]) {
        final hosts = <String>[];
        final f = LiveFeeds(client: MockClient((req) async {
          hosts.add(req.url.host);
          if (req.url.path.startsWith('/points/')) return http.Response(jsonEncode({'properties': {'forecastHourly': bad}}), 200);
          return http.Response(jsonEncode({'properties': {'periods': [{'shortForecast': 'Heavy Snow'}]}}), 200);
        }));
        expect(await f.weatherOrNull(2), isNull, reason: bad);
        expect(hosts, ['api.weather.gov'], reason: 'only the NWS points call may leave: $bad');
      }
      expect(LiveFeeds.isTrustedForecastUri(Uri.parse('https://api.weather.gov/gridpoints/OKX/1,1/forecast/hourly')), isTrue);
    });

    test('a cached value older than 3 hours is not reused after a failure', () async {
      var now = DateTime(2026, 12, 3, 8);
      var fail = false;
      final f = LiveFeeds(
        clock: () => now,
        client: MockClient((req) async {
          if (fail) throw const SocketException('offline');
          if (req.url.path.startsWith('/points/')) {
            return http.Response(jsonEncode({'properties': {'forecastHourly': 'https://api.weather.gov/gridpoints/OKX/1,1/forecast/hourly'}}), 200);
          }
          return http.Response(jsonEncode({'properties': {'periods': [{'shortForecast': 'Snow'}]}}), 200);
        }),
      );
      expect(await f.weatherOrNull(2), WeatherKind.snow);
      fail = true;
      now = now.add(const Duration(hours: 1));
      expect(await f.weatherOrNull(2), WeatherKind.snow);
      now = now.add(const Duration(hours: 3));
      expect(await f.weatherOrNull(2), isNull);
      expect(await f.weather(2), WeatherKind.clear); // routing still gets "no adjustment"
    });
  });
}
