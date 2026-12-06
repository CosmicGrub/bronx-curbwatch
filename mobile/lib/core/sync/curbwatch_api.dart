import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import '../privacy/network_ledger.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'freshness_guard.dart';
import 'manifest_signature.dart';
import '../diagnostics/crash_log.dart';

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

/// The server answered 429. [retryAfter] is already clamped to 1..600 s. Requests to the same endpoint group are
/// not sent again until it has passed, so a throttled phone never retry-storms the server.
class RateLimitedException implements Exception {
  RateLimitedException(this.retryAfter, {this.daily = false});
  final Duration retryAfter;

  /// True for the per-reporter daily report cap (no point retrying today), false for the per-IP rate limit.
  final bool daily;
  @override
  String toString() => 'RateLimitedException: retry in ${retryAfter.inSeconds}s';
}

/// A 4xx other than 429: the request itself is wrong, so it is never retried.
class PermanentHttpException extends HttpException {
  PermanentHttpException(super.message, this.status);
  final int status;
}

/// Where the "daily cap reached" blocks live so they survive an app restart (the cap does not reset on relaunch).
/// Values are UTC epoch milliseconds per endpoint group.
abstract class DailyCapStore {
  Future<Map<String, int>> load();
  Future<void> save(Map<String, int> untilMillis);
}

/// [DailyCapStore] on SharedPreferences. Holds only endpoint names and timestamps, never any user data.
class PrefsDailyCapStore implements DailyCapStore {
  static const _key = 'api.daily_cap_until.v1';
  @override
  Future<Map<String, int>> load() async {
    final raw = (await SharedPreferences.getInstance()).getString(_key);
    if (raw == null) return {};
    final j = jsonDecode(raw);
    return j is Map ? {for (final e in j.entries) if (e.value is num) '${e.key}': (e.value as num).toInt()} : {};
  }

  @override
  Future<void> save(Map<String, int> untilMillis) async => (await SharedPreferences.getInstance()).setString(_key, jsonEncode(untilMillis));
}

/// HTTP client for the CurbWatch API. Everything here is optional: the app is fully usable offline.
class CurbWatchApi {
  CurbWatchApi({String? baseUrl, http.Client? client, DateTime Function()? now, ManifestVerifier? verifier, this.downloadCap = const Duration(minutes: 10), DailyCapStore? capStore, SerialStore? serialStore, Random? random, this.retryJitter = 0.2})
      : _capStore = capStore,
        _random = random ?? Random(),
        baseUrl = (baseUrl ?? const String.fromEnvironment('CURBWATCH_API', defaultValue: '')).replaceAll(RegExp(r'/+$'), ''),
        _http = client ?? LedgerClient(),
        _now = now ?? DateTime.now,
        _verifier = verifier ?? ManifestVerifier.fromEnvironment(),
        _serialStore = serialStore {
    // Only the host this build was configured for is declared; an unset service stays undeclared and so unreachable.
    final h = this.baseUrl.isEmpty ? null : Uri.tryParse(this.baseUrl)?.host;
    if (client == null && h != null && h.isNotEmpty) NetworkLedger.instance.allowHost(h, 'CurbWatch pack and report service');
  }

  final String baseUrl;
  final http.Client _http;
  final DateTime Function() _now;
  final ManifestVerifier _verifier;
  final SerialStore? _serialStore;
  late final FreshnessGuard _fresh = FreshnessGuard(verifier: _verifier, store: _serialStore, now: _now);
  final DailyCapStore? _capStore;
  final Random _random;

  /// Each 429 wait is stretched by a random 0..[retryJitter] fraction so phones throttled together do not all come back at the same second.
  final double retryJitter;

  /// Hard ceiling for one pack download (the per-request timeout only covers the first byte).
  final Duration downloadCap;
  static const _stallTimeout = Duration(seconds: 30);
  static const _defaultRetry = Duration(seconds: 60);

  /// False when no server was configured at build time (`--dart-define=CURBWATCH_API=https://...`). The app then runs on bundled data only.
  bool get configured => baseUrl.isNotEmpty;

  // ---- rate-limit bookkeeping ---------------------------------------------------------------
  final Map<String, DateTime> _blockedUntil = {};

  /// Daily-cap blocks (until the next UTC midnight). Persisted through [_capStore] when one is supplied.
  final Map<String, DateTime> _dailyUntil = {};
  Future<void>? _capsLoaded;

  Future<void> _loadCaps() => _capsLoaded ??= () async {
        final store = _capStore;
        if (store == null) return;
        try {
          final m = await store.load();
          for (final e in m.entries) {
            final until = DateTime.fromMillisecondsSinceEpoch(e.value, isUtc: true);
            if (until.isAfter(_now())) _dailyUntil.putIfAbsent(e.key, () => until);
          }
        } catch (e, st) {
          CrashLog.recordError('daily cap load', e, st); // unreadable store: start with no daily block, the server enforces it anyway
        }
      }();

  Future<void> _persistCaps() async {
    final store = _capStore;
    if (store == null) return;
    try {
      await store.save({for (final e in _dailyUntil.entries) e.key: e.value.millisecondsSinceEpoch});
    } catch (e, st) {
      CrashLog.recordError('daily cap save', e, st);
    }
  }

  bool _dailyBlocked(String endpoint) {
    final until = _dailyUntil[endpoint];
    if (until == null) return false;
    if (until.isAfter(_now())) return true;
    _dailyUntil.remove(endpoint);
    return false;
  }

  /// Seconds until [endpoint] may be called again; zero when it is free.
  Duration blockedFor(String endpoint) {
    if (_dailyBlocked(endpoint)) return _dailyUntil[endpoint]!.difference(_now());
    final until = _blockedUntil[endpoint];
    if (until == null) return Duration.zero;
    final left = until.difference(_now());
    if (left <= Duration.zero) {
      _blockedUntil.remove(endpoint);
      return Duration.zero;
    }
    return left;
  }

  void _guard(String endpoint) {
    final left = blockedFor(endpoint);
    if (left > Duration.zero) throw RateLimitedException(left, daily: _dailyBlocked(endpoint));
  }

  /// Retry-After header (seconds), else JSON `retry_after_seconds`, else 60 s; clamped to 1..600 s.
  static Duration parseRetryAfter(Map<String, String> headers, String? body) {
    int? secs = int.tryParse((headers['retry-after'] ?? '').trim());
    if (secs == null && body != null) {
      try {
        final j = jsonDecode(body);
        if (j is Map && j['retry_after_seconds'] is num) secs = (j['retry_after_seconds'] as num).toInt();
      } catch (_) {
        // silent-ok: a non-JSON 429 body is normal (proxies); the documented default wait applies.
      }
    }
    return Duration(seconds: (secs ?? _defaultRetry.inSeconds).clamp(1, 600));
  }

  static bool _isDaily(String? body) {
    if (body == null) return false;
    try {
      final j = jsonDecode(body);
      return j is Map && '${j['detail']}'.toLowerCase().contains('daily');
    } catch (_) {
      // silent-ok: an unparseable body just means "not the daily-limit message"; the per-minute path applies.
      return false;
    }
  }

  /// Shared status check. 200..299 passes; 429 records a block and throws; other 4xx are permanent; 5xx is transient.
  void _check(int status, Map<String, String> headers, String? body, String endpoint, {Set<int> ok = const {200}}) {
    if (ok.contains(status)) return;
    if (status == 429) {
      final daily = _isDaily(body);
      final base = parseRetryAfter(headers, body);
      final d = retryJitter > 0 ? base + Duration(milliseconds: (base.inMilliseconds * retryJitter * _random.nextDouble()).round()) : base;
      if (daily) {
        final n = _now().toUtc();
        _dailyUntil[endpoint] = DateTime.utc(n.year, n.month, n.day).add(const Duration(days: 1));
        unawaited(_persistCaps());
      } else {
        _blockedUntil[endpoint] = _now().add(d);
      }
      throw RateLimitedException(d, daily: daily);
    }
    if (status >= 400 && status < 500) throw PermanentHttpException('$endpoint $status', status);
    throw HttpException('$endpoint $status');
  }

  Uri _u(String path, [Map<String, String>? q]) {
    if (!configured) throw StateError('CurbWatch API not configured');
    return Uri.parse('$baseUrl$path').replace(queryParameters: q);
  }

  Future<Map<String, Object?>> fetchOverridesJson() async {
    _guard('overrides');
    final r = await _http.get(_u('/v1/status/overrides')).timeout(const Duration(seconds: 6));
    _check(r.statusCode, r.headers, r.body, 'overrides');
    final j = (jsonDecode(r.body) as Map).cast<String, Object?>();
    // With a pinned key: signature, not expired, not older than one already accepted. A rejected document throws and the
    // caller falls back to the statutory calendar, so a forged or replayed "no suspensions today" is never believed.
    await _fresh.check('overrides', j);
    return j;
  }

  /// Fetches the pack manifest. When a public key is pinned the Ed25519 signature is verified BEFORE any pack field is
  /// read (throws [ManifestSignatureException]); the caller still checks size + SHA-256 after download.
  Future<List<PackInfo>> fetchManifest() async {
    _guard('manifest');
    final r = await _http.get(_u('/v1/packs/manifest')).timeout(const Duration(seconds: 8));
    _check(r.statusCode, r.headers, r.body, 'manifest');
    final j = (jsonDecode(r.body) as Map).cast<String, Object?>();
    await _fresh.check('manifest', j);
    return [for (final p in (j['packs'] as List)) PackInfo.fromJson((p as Map).cast<String, Object?>())];
  }

  /// Streams a pack to [target] and verifies size + SHA-256 before returning. On ANY failure (non-200, 429, stall,
  /// total-time cap, size or hash mismatch) the partial file is deleted.
  Future<File> downloadPack(PackInfo pack, File target) async {
    _guard('download');
    // The code goes into a URL path: only the five borough letters are ever valid.
    if (!RegExp(r'^[BMQKR]$').hasMatch(pack.boroCode)) throw PackIntegrityException('unexpected borough code');
    final req = http.Request('GET', _u('/v1/packs/download/${pack.boroCode}'));
    final res = await _http.send(req).timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      final body = res.statusCode == 429 ? await res.stream.bytesToString().timeout(const Duration(seconds: 5), onTimeout: () => '') : null;
      await _deleteQuietly(target);
      _check(res.statusCode, res.headers, body, 'download');
    }
    final sink = target.openWrite();
    final digest = AccumulatorSink<Digest>();
    final hasher = sha256.startChunkedConversion(digest);
    var n = 0;
    final sw = Stopwatch()..start();
    try {
      await for (final chunk in res.stream.timeout(_stallTimeout)) {
        if (sw.elapsed > downloadCap) throw TimeoutException('pack download exceeded ${downloadCap.inSeconds}s');
        n += chunk.length;
        // The size is declared in the signed manifest: stop writing the moment the server sends more than that.
        if (n > pack.bytes) throw PackIntegrityException('pack is larger than the ${pack.bytes} bytes declared');
        sink.add(chunk);
        hasher.add(chunk);
      }
    } catch (_) {
      await sink.close().catchError((Object _) {}); // silent-ok: already failing, the original error is rethrown below
      await _deleteQuietly(target);
      rethrow;
    }
    await sink.close();
    hasher.close();
    if (n != pack.bytes) {
      await _deleteQuietly(target);
      throw PackIntegrityException('expected ${pack.bytes} bytes, got $n');
    }
    if (digest.events.single.toString() != pack.sha256) {
      await _deleteQuietly(target);
      throw PackIntegrityException('SHA-256 mismatch for ${pack.boroName} pack');
    }
    return target;
  }

  Future<void> _deleteQuietly(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } on FileSystemException { /* silent-ok: best-effort file operation; the file may already be gone */
      // nothing more we can do; the next download overwrites it
    }
  }

  Future<Map<String, Object?>> fetchDelta(String boro, DateTime since) async {
    _guard('delta');
    final r = await _http
        .get(_u('/v1/curbs/delta', {'boro': boro, 'since': since.toUtc().toIso8601String()}))
        .timeout(const Duration(seconds: 15));
    _check(r.statusCode, r.headers, r.body, 'delta');
    return (jsonDecode(r.body) as Map).cast<String, Object?>();
  }

  /// Anonymous departure ping: only a segment id is sent. Fire-and-forget. A 429 (or any failure) DROPS the ping:
  /// it is never queued or retried, and further pings are skipped until the Retry-After window has passed.
  Future<void> postDeparture(String segmentId) async {
    if (blockedFor('pulse') > Duration.zero) return;
    try {
      final r = await _http
          .post(_u('/v1/pulse/departures'), headers: {'content-type': 'application/json'}, body: jsonEncode({'segment_id': segmentId}))
          .timeout(const Duration(seconds: 5));
      _check(r.statusCode, r.headers, r.body, 'pulse', ok: _any2xx);
    } on RateLimitedException {
      // silent-ok: _check recorded the block; the ping is dropped by design and never retried.
    } catch (e, st) {
      CrashLog.recordError('departure pulse', e, st); // best effort, never retried
    }
  }

  Future<int?> recentDepartures(String segmentId) async {
    if (blockedFor('pulse') > Duration.zero) return null;
    try {
      final r = await _http.get(_u('/v1/pulse/departures', {'segment_id': segmentId})).timeout(const Duration(seconds: 4));
      _check(r.statusCode, r.headers, r.body, 'pulse');
      return ((jsonDecode(r.body) as Map)['departures'] as num).toInt();
    } on RateLimitedException {
      return null; // silent-ok: _check recorded the block; the pulse is optional.
    } catch (e, st) {
      CrashLog.recordError('recent departures', e, st);
      return null;
    }
  }

  static const Set<int> _any2xx = {200, 201, 202, 204};

  /// Header the server requires on `POST /v1/reports` (token issued by `POST /v1/installs`).
  static const installTokenHeader = 'X-Install-Token';

  /// Asks the server for the install token bound to [installId] (`POST /v1/installs`). Returns null when the server is
  /// unreachable, rate limited, not configured (503) or answers something unusable; never throws and never retries.
  Future<String?> registerInstall(String installId) async {
    if (blockedFor('installs') > Duration.zero) return null;
    try {
      final r = await _http
          .post(_u('/v1/installs'), headers: {'content-type': 'application/json'}, body: jsonEncode({'install_id': installId}))
          .timeout(const Duration(seconds: 6));
      _check(r.statusCode, r.headers, r.body, 'installs', ok: const {200, 201});
      final j = jsonDecode(r.body);
      final t = j is Map ? j['token'] : null;
      return t is String && t.length >= 8 && t.length <= 512 ? t : null;
    } on RateLimitedException {
      return null; // silent-ok: _check recorded the block; registration is retried only after the wait, by the next report.
    } catch (e, st) {
      CrashLog.recordError('install registration', e, st);
      return null;
    }
  }

  /// Community report vote. Returns 'accepted', 'limited' (daily cap reached; no request is sent again until the next UTC day,
  /// even after a restart), 'slow_down' (per-IP rate limit; try again in about a minute) or null (offline / failed / rejected).
  /// Nothing is ever retried automatically. Callers that need to tell "queue and retry later" from "rejected" use [postReportOutcome].
  Future<String?> postReport(String segmentId, String kind, String installId, {String? token}) async =>
      switch (await postReportOutcome(segmentId, kind, installId, token: token)) {
        ReportOutcome.accepted => 'accepted',
        ReportOutcome.limited => 'limited',
        ReportOutcome.slowDown => 'slow_down',
        _ => null,
      };

  /// Same request as [postReport] with the outcome spelled out. Sends [token] as `X-Install-Token` when given.
  /// 401 -> [ReportOutcome.unauthorized] (token missing, wrong or from another secret: re-register); network errors,
  /// timeouts and 5xx (including 503 "server not configured") -> [ReportOutcome.transient] (worth queueing); any other 4xx
  /// (for example 422 unknown segment) -> [ReportOutcome.rejected] (never retried).
  Future<ReportOutcome> postReportOutcome(String segmentId, String kind, String installId, {String? token}) async {
    await _loadCaps();
    if (_dailyBlocked('reports')) return ReportOutcome.limited;
    if (blockedFor('reports') > Duration.zero) return ReportOutcome.slowDown;
    try {
      final r = await _http
          .post(_u('/v1/reports'),
              headers: {'content-type': 'application/json', if (token != null && token.isNotEmpty) installTokenHeader: token},
              body: jsonEncode({'segment_id': segmentId, 'kind': kind, 'reporter': installId}))
          .timeout(const Duration(seconds: 6));
      _check(r.statusCode, r.headers, r.body, 'reports', ok: const {202});
      return ReportOutcome.accepted;
    } on RateLimitedException catch (e) {
      return e.daily ? ReportOutcome.limited : ReportOutcome.slowDown;
    } on PermanentHttpException catch (e, st) {
      if (e.status == 401) return ReportOutcome.unauthorized;
      CrashLog.recordError('community report', e, st);
      return ReportOutcome.rejected;
    } catch (e, st) {
      CrashLog.recordError('community report', e, st); // the inspector shows "Could not send. Check your connection."
      return ReportOutcome.transient;
    }
  }

  /// Confirmed community reports (kind, count) for a segment; empty when offline or rate limited.
  Future<List<CommunityReport>> reportsFor(String segmentId) async {
    await _loadCaps();
    if (blockedFor('reports') > Duration.zero) return const [];
    try {
      final r = await _http.get(_u('/v1/reports', {'segment_id': segmentId})).timeout(const Duration(seconds: 4));
      _check(r.statusCode, r.headers, r.body, 'reports');
      final j = jsonDecode(r.body) as Map;
      return [for (final c in (j['confirmed'] as List)) CommunityReport((c as Map)['kind'] as String, (c['count'] as num).toInt())];
    } on RateLimitedException {
      return const []; // silent-ok: _check recorded the block; community reports are optional.
    } catch (e, st) {
      CrashLog.recordError('community reports', e, st);
      return const [];
    }
  }
}

/// How one report submission ended; see [CurbWatchApi.postReportOutcome].
enum ReportOutcome { accepted, limited, slowDown, unauthorized, transient, rejected }

class CommunityReport {
  const CommunityReport(this.kind, this.count);
  final String kind;
  final int count;

  String get label => switch (kind) {
        'hydrant_blocked' => 'Hydrant blocked',
        'sign_missing' => 'Sign missing',
        'sign_damaged' => 'Sign damaged',
        'curb_blocked' => 'Curb blocked',
        'rule_wrong' => 'Rule is wrong here',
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
