import 'dart:async';
import 'dart:convert';

import '../privacy/network_ledger.dart';
import 'package:http/http.dart' as http;

import 'conditions.dart';

/// Free, keyless public feeds that make a route aware of today: construction closures (NYC Open Data) and the weather
/// (National Weather Service). Neither request carries where you are: closures are asked for the whole city, and weather is
/// asked for a fixed point in the borough, never your position.
class LiveFeeds {
  LiveFeeds({http.Client? client, DateTime Function()? clock}) : _http = client ?? LedgerClient(), _clock = clock ?? DateTime.now;

  final http.Client _http;
  final DateTime Function() _clock;
  static const _timeout = Duration(seconds: 6);
  static const _ua = {'User-Agent': 'BronxCurbWatch/0.11 (privacy-first parking and navigation)', 'Accept': 'application/json'};

  List<ClosureLine>? _closures;
  DateTime? _closuresAt;
  final Map<int, (WeatherKind, DateTime)> _weather = {};

  /// A fixed reference point per borough, so the weather request never contains the user's position.
  static const Map<int, (double, double)> boroughPoint = {
    1: (40.7831, -73.9712),
    2: (40.8448, -73.8648),
    3: (40.6782, -73.9442),
    4: (40.7282, -73.7949),
    5: (40.5795, -74.1502),
  };

  /// Active closures citywide. Cached for 30 minutes; null when offline and nothing cached.
  Future<List<ClosureLine>?> closures() async {
    final now = _clock();
    if (_closures != null && _closuresAt != null && now.difference(_closuresAt!) < const Duration(minutes: 30)) return _closures;
    final day = '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}T00:00:00';
    final uri = Uri.https('data.cityofnewyork.us', '/resource/i6b5-j7bu.json', {
      r'$select': 'the_geom,onstreetname,purpose,work_end_date',
      r'$where': "work_start_date <= '$day' AND work_end_date >= '$day'",
      r'$limit': '20000',
    });
    try {
      final r = await _http.get(uri, headers: _ua).timeout(_timeout);
      if (r.statusCode != 200) return _closures;
      final list = (jsonDecode(r.body) as List).whereType<Map<String, Object?>>().map(ClosureLine.fromJson).whereType<ClosureLine>().toList();
      _closures = list;
      _closuresAt = now;
      return list;
    } on Object {
      // silent-ok: offline or a slow feed is normal on a road; routing keeps the last closures it had (or none)
      return _closures;
    }
  }

  /// Only the NWS API host over https is ever followed from a server-supplied link.
  static bool isTrustedForecastUri(Uri u) => u.scheme == 'https' && u.host == 'api.weather.gov' && !u.hasPort && u.userInfo.isEmpty;

  /// Current weather class for a borough from the NWS hourly forecast, or null when it could not be checked
  /// (offline, bad answer, untrusted link, or a cached value older than 3 hours). Cached for 30 minutes.
  Future<WeatherKind?> weatherOrNull(int borough) async {
    final now = _clock();
    final hit = _weather[borough];
    if (hit != null && now.difference(hit.$2) < const Duration(minutes: 30)) return hit.$1;
    WeatherKind? stale() => hit != null && now.difference(hit.$2) < const Duration(hours: 3) ? hit.$1 : null;
    final pt = boroughPoint[borough];
    if (pt == null) return null;
    try {
      final p = await _http.get(Uri.https('api.weather.gov', '/points/${pt.$1},${pt.$2}'), headers: _ua).timeout(_timeout);
      if (p.statusCode != 200) return stale();
      final hourly = ((jsonDecode(p.body) as Map)['properties'] as Map)['forecastHourly'] as String?;
      final hu = hourly == null ? null : Uri.tryParse(hourly);
      if (hu == null || !isTrustedForecastUri(hu)) return stale();
      final f = await _http.get(hu, headers: _ua).timeout(_timeout);
      if (f.statusCode != 200) return stale();
      final periods = (((jsonDecode(f.body) as Map)['properties'] as Map)['periods'] as List);
      if (periods.isEmpty) return stale();
      final kind = classify((periods.first as Map)['shortForecast'] as String? ?? '');
      _weather[borough] = (kind, now);
      return kind;
    } on Object {
      // silent-ok: offline or a slow feed is normal on a road; the caller treats null as "not checked"
      return stale();
    }
  }

  /// Routing view of [weatherOrNull]: an unchecked forecast means no adjustment (clear), never a claim that it is clear.
  Future<WeatherKind> weather(int borough) async => (await weatherOrNull(borough)) ?? WeatherKind.clear;

  /// Turns the NWS short forecast text into a routing class.
  static WeatherKind classify(String shortForecast) {
    final t = shortForecast.toLowerCase();
    if (t.contains('freezing') || t.contains('sleet') || t.contains('ice')) return WeatherKind.ice;
    if (t.contains('snow') || t.contains('blizzard') || t.contains('flurr')) return WeatherKind.snow;
    if (t.contains('thunder') || t.contains('heavy rain') || t.contains('downpour')) return WeatherKind.heavyRain;
    if (t.contains('rain') || t.contains('shower') || t.contains('drizzle')) return WeatherKind.rain;
    if (t.contains('fog') || t.contains('haze') || t.contains('mist')) return WeatherKind.fog;
    return WeatherKind.clear;
  }

  void close() => _http.close();
}
