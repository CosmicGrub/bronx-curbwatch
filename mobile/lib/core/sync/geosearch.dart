import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;

import '../privacy/network_ledger.dart';
import 'package:http/http.dart' as http;
import '../diagnostics/crash_log.dart';

/// One geocoded destination from NYC GeoSearch.
class GeoPlace {
  const GeoPlace({required this.label, required this.name, required this.lat, required this.lng, this.borough, this.confidence});
  final String label;
  final String name;
  final double lat;
  final double lng;
  final String? borough;
  final double? confidence;
}

enum GeoSearchError { empty, offline, timeout, server, badResponse, rateLimited }

/// Result of a search: either [places] (possibly empty = no match) or an [error].
class GeoSearchResult {
  const GeoSearchResult.ok(this.places) : error = null;
  const GeoSearchResult.failed(this.error) : places = const [];
  final List<GeoPlace> places;
  final GeoSearchError? error;
  bool get ok => error == null;

  String get message => switch (error) {
        null => places.isEmpty ? 'No NYC address found. Try adding the borough.' : '',
        GeoSearchError.empty => 'Type an address or place name.',
        GeoSearchError.offline => 'Offline: address search needs a connection. The map still works.',
        GeoSearchError.timeout => 'Address search timed out. Try again.',
        GeoSearchError.server => 'Address search is unavailable right now. Try again later.',
        GeoSearchError.badResponse => 'Address search returned something unexpected.',
        GeoSearchError.rateLimited => 'Address search is busy. Slow down and try again in a few seconds.',
      };
}

/// Key-less client for NYC GeoSearch (Pelias, NYC Planning Labs). Never throws: failures come back as [GeoSearchResult.error].
class GeoSearchClient {
  GeoSearchClient({http.Client? client, this.timeout = const Duration(seconds: 8), DateTime Function()? now, this.cooldown = const Duration(seconds: 10)})
      : _http = client ?? LedgerClient(),
        _now = now ?? DateTime.now;
  final http.Client _http;
  final Duration timeout;
  final DateTime Function() _now;

  /// After a 429 from the public endpoint, further searches are answered locally (no request) for this long.
  final Duration cooldown;
  DateTime? _coolUntil;

  static const host = 'geosearch.planninglabs.nyc';
  static const minChars = 3;

  /// Longest query sent. A pasted wall of text would make an oversized URL (414) that shows up as "unavailable".
  static const maxChars = 200;

  static Uri uriFor(String text, {int size = 5}) =>
      Uri.https(host, '/v2/search', {'text': _clip(text.trim()), 'boundary.country': 'USA', 'size': '$size'});

  static String _clip(String t) => t.length <= maxChars ? t : t.substring(0, maxChars).trim();

  Future<GeoSearchResult> search(String text, {int size = 5}) async {
    final q = text.trim();
    if (q.length < minChars) return const GeoSearchResult.failed(GeoSearchError.empty);
    final cool = _coolUntil;
    if (cool != null) {
      if (_now().isBefore(cool)) return const GeoSearchResult.failed(GeoSearchError.rateLimited);
      _coolUntil = null;
    }
    try {
      final r = await _http.get(uriFor(q, size: size)).timeout(timeout);
      if (r.statusCode == 429) {
        _coolUntil = _now().add(cooldown);
        return const GeoSearchResult.failed(GeoSearchError.rateLimited);
      }
      if (r.statusCode != 200) return const GeoSearchResult.failed(GeoSearchError.server);
      final places = parse(r.body);
      return places == null ? const GeoSearchResult.failed(GeoSearchError.badResponse) : GeoSearchResult.ok(places);
    } on TimeoutException { /* silent-ok: a slow network is an expected outcome; the caller falls back */
      return const GeoSearchResult.failed(GeoSearchError.timeout);
    } on SocketException { /* silent-ok: offline is an expected outcome; the caller falls back */
      return const GeoSearchResult.failed(GeoSearchError.offline);
    } on http.ClientException { /* silent-ok: network failure is an expected outcome; the caller falls back */
      return const GeoSearchResult.failed(GeoSearchError.offline);
    } catch (e, st) {
      CrashLog.recordError('destination search', e, st);
      return const GeoSearchResult.failed(GeoSearchError.badResponse);
    }
  }

  /// Parse a Pelias FeatureCollection. Returns null when the body is not one; skips features without a usable point.
  static List<GeoPlace>? parse(String body) {
    final Object? j;
    try {
      j = jsonDecode(body);
    } on FormatException { /* silent-ok: unparseable optional input falls back to the default */
      return null;
    }
    if (j is! Map || j['features'] is! List) return null;
    final out = <GeoPlace>[];
    for (final f in j['features'] as List) {
      if (f is! Map) continue;
      final g = f['geometry'];
      final p = f['properties'];
      if (g is! Map || g['coordinates'] is! List || p is! Map) continue;
      final c = g['coordinates'] as List;
      if (c.length < 2 || c[0] is! num || c[1] is! num) continue;
      final lng = (c[0] as num).toDouble(); // GeoJSON order is lng, lat
      final lat = (c[1] as num).toDouble();
      if (!lat.isFinite || !lng.isFinite || lat.abs() > 90 || lng.abs() > 180) continue;
      final label = p['label'];
      final name = p['name'];
      if (label is! String || label.trim().isEmpty) continue;
      out.add(GeoPlace(
        label: label.trim(),
        name: name is String && name.trim().isNotEmpty ? name.trim() : label.trim(),
        lat: lat,
        lng: lng,
        borough: p['borough'] is String ? p['borough'] as String : null,
        confidence: p['confidence'] is num ? (p['confidence'] as num).toDouble() : null,
      ));
    }
    return out;
  }
}
