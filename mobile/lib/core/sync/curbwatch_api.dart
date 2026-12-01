import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

class PackInfo {
  const PackInfo({required this.boroCode, required this.boroName, required this.bytes, required this.sha256, required this.downloadPath, required this.builtAt});
  final String boroCode;
  final String boroName;
  final int bytes;
  final String sha256;
  final String downloadPath;
  final String? builtAt;

  factory PackInfo.fromJson(Map<String, Object?> j) => PackInfo(
        boroCode: j['boro_code'] as String,
        boroName: j['boro_name'] as String,
        bytes: (j['bytes'] as num).toInt(),
        sha256: j['sha256'] as String,
        downloadPath: j['download_path'] as String,
        builtAt: j['built_at'] as String?,
      );
}

class PackIntegrityException implements Exception {
  PackIntegrityException(this.message);
  final String message;
  @override
  String toString() => 'PackIntegrityException: $message';
}

/// HTTP client for the CurbWatch API. Everything here is optional: the app is fully usable offline.
class CurbWatchApi {
  CurbWatchApi({String? baseUrl, http.Client? client})
      : baseUrl = (baseUrl ?? const String.fromEnvironment('CURBWATCH_API', defaultValue: '')).replaceAll(RegExp(r'/+$'), ''),
        _http = client ?? http.Client();

  final String baseUrl;
  final http.Client _http;

  /// False when no server was configured at build time (`--dart-define=CURBWATCH_API=https://...`). The app then runs on bundled data only.
  bool get configured => baseUrl.isNotEmpty;

  Uri _u(String path, [Map<String, String>? q]) {
    if (!configured) throw StateError('CurbWatch API not configured');
    return Uri.parse('$baseUrl$path').replace(queryParameters: q);
  }

  Future<Map<String, Object?>> fetchOverridesJson() async {
    final r = await _http.get(_u('/v1/status/overrides')).timeout(const Duration(seconds: 6));
    if (r.statusCode != 200) throw HttpException('overrides ${r.statusCode}');
    return (jsonDecode(r.body) as Map).cast<String, Object?>();
  }

  Future<List<PackInfo>> fetchManifest() async {
    final r = await _http.get(_u('/v1/packs/manifest')).timeout(const Duration(seconds: 8));
    if (r.statusCode != 200) throw HttpException('manifest ${r.statusCode}');
    final j = (jsonDecode(r.body) as Map).cast<String, Object?>();
    return [for (final p in (j['packs'] as List)) PackInfo.fromJson((p as Map).cast<String, Object?>())];
  }

  /// Streams a pack to [target] and verifies size + SHA-256 before returning.
  Future<File> downloadPack(PackInfo pack, File target) async {
    final req = http.Request('GET', _u('/v1/packs/download/${pack.boroCode}'));
    final res = await _http.send(req).timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) throw HttpException('download ${res.statusCode}');
    final sink = target.openWrite();
    final digest = AccumulatorSink<Digest>();
    final hasher = sha256.startChunkedConversion(digest);
    var n = 0;
    try {
      await for (final chunk in res.stream) {
        sink.add(chunk);
        hasher.add(chunk);
        n += chunk.length;
      }
    } finally {
      await sink.close();
    }
    hasher.close();
    if (n != pack.bytes) {
      await target.delete();
      throw PackIntegrityException('expected ${pack.bytes} bytes, got $n');
    }
    if (digest.events.single.toString() != pack.sha256) {
      await target.delete();
      throw PackIntegrityException('SHA-256 mismatch for ${pack.boroName} pack');
    }
    return target;
  }

  Future<Map<String, Object?>> fetchDelta(String boro, DateTime since) async {
    final r = await _http
        .get(_u('/v1/curbs/delta', {'boro': boro, 'since': since.toUtc().toIso8601String()}))
        .timeout(const Duration(seconds: 15));
    if (r.statusCode != 200) throw HttpException('delta ${r.statusCode}');
    return (jsonDecode(r.body) as Map).cast<String, Object?>();
  }

  /// Anonymous departure ping: only a segment id is sent. Fire-and-forget.
  Future<void> postDeparture(String segmentId) async {
    try {
      await _http
          .post(_u('/v1/pulse/departures'), headers: {'content-type': 'application/json'}, body: jsonEncode({'segment_id': segmentId}))
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      // best effort
    }
  }

  Future<int?> recentDepartures(String segmentId) async {
    try {
      final r = await _http.get(_u('/v1/pulse/departures', {'segment_id': segmentId})).timeout(const Duration(seconds: 4));
      if (r.statusCode != 200) return null;
      return ((jsonDecode(r.body) as Map)['departures'] as num).toInt();
    } catch (_) {
      return null;
    }
  }

  /// Community report vote. Returns 'accepted', 'limited' or null (offline / failed).
  Future<String?> postReport(String segmentId, String kind, String installId) async {
    try {
      final r = await _http
          .post(_u('/v1/reports'),
              headers: {'content-type': 'application/json'}, body: jsonEncode({'segment_id': segmentId, 'kind': kind, 'reporter': installId}))
          .timeout(const Duration(seconds: 6));
      if (r.statusCode == 429) return 'limited';
      return r.statusCode == 202 ? 'accepted' : null;
    } catch (_) {
      return null;
    }
  }

  /// Confirmed community reports (kind, count) for a segment; empty when offline.
  Future<List<CommunityReport>> reportsFor(String segmentId) async {
    try {
      final r = await _http.get(_u('/v1/reports', {'segment_id': segmentId})).timeout(const Duration(seconds: 4));
      if (r.statusCode != 200) return const [];
      final j = jsonDecode(r.body) as Map;
      return [for (final c in (j['confirmed'] as List)) CommunityReport((c as Map)['kind'] as String, (c['count'] as num).toInt())];
    } catch (_) {
      return const [];
    }
  }
}

class CommunityReport {
  const CommunityReport(this.kind, this.count);
  final String kind;
  final int count;

  String get label => switch (kind) {
        'hydrant_blocked' => 'Hydrant blocked',
        'sign_missing' => 'Sign missing',
        'sign_damaged' => 'Sign damaged',
        'curb_blocked' => 'Curb blocked',
        _ => kind,
      };
}

class AccumulatorSink<T> implements Sink<T> {
  final List<T> events = [];
  @override
  void add(T data) => events.add(data);
  @override
  void close() {}
}
