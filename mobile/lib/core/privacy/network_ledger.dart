import 'dart:async';

import 'package:http/http.dart' as http;

/// One thing the app sent over the network. By design it holds no URL, path, query, header or body: only which declared host, why,
/// how big, and when to the minute. Nothing here can say where you were or what you searched.
class LedgerEntry {
  const LedgerEntry({required this.at, required this.host, required this.purpose, required this.method, required this.status, required this.bytesOut, required this.bytesIn, this.blocked = false, this.errorType});
  final DateTime at;
  final String host;
  final String purpose;
  final String method;
  final int? status;
  final int bytesOut;
  final int bytesIn;
  final bool blocked;
  final String? errorType;
}

/// Thrown instead of sending when a request goes to a host that was never declared. The request does not leave the phone.
class UndeclaredHostException implements Exception {
  const UndeclaredHostException(this.host);
  final String host;
  @override
  String toString() => 'UndeclaredHostException($host)';
}

/// In-memory only, since the app started: a ring of the last [capacity] requests plus a declared host list. Never written to disk, so
/// there is nothing to leak in a backup, export or crash log, and Delete all my data only has to call [clear].
class NetworkLedger {
  NetworkLedger({this.capacity = 300, DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  static final NetworkLedger instance = NetworkLedger();

  /// Hosts the app is built to talk to, each with the plain reason. The one out-of-band entry is the map basemap, which the map
  /// library fetches itself (tiles and style), so it cannot be wrapped and is declared here so the screen can say so.
  static const declaredHosts = <String, String>{
    'data.cityofnewyork.us': 'NYC Open Data: street alerts, closures, 311',
    'api.weather.gov': 'National Weather Service forecast',
    'geosearch.planninglabs.nyc': 'Address search (NYC Planning Labs)',
  };
  static const outOfBand = <String, String>{
    'tiles.openfreemap.org': 'Map style and tiles, fetched by the map itself (not counted below)',
  };

  final int capacity;
  final DateTime Function() _clock;
  final List<LedgerEntry> _entries = [];
  final Map<String, String> _extra = {};

  List<LedgerEntry> get entries => List.unmodifiable(_entries);

  /// Declares a host chosen at build time (for example the pack service), with its reason. Only an exact hostname is accepted.
  void allowHost(String host, String purpose) {
    final h = host.trim().toLowerCase();
    if (h.isEmpty || h.contains('/') || h.contains(':') || h.contains('@')) return;
    _extra[h] = purpose;
  }

  String? purposeFor(String host) {
    final h = host.toLowerCase();
    return declaredHosts[h] ?? _extra[h];
  }

  Map<String, String> get allDeclared => {...declaredHosts, ..._extra};

  void record(LedgerEntry e) {
    _entries.add(e);
    if (_entries.length > capacity) _entries.removeRange(0, _entries.length - capacity);
  }

  DateTime nowMinute() {
    final t = _clock().toUtc();
    return DateTime.utc(t.year, t.month, t.day, t.hour, t.minute);
  }

  /// Forgets the log. Declared hosts stay: they are build configuration, not your data.
  void clear() => _entries.clear();

  /// Totals per host for the screen.
  Map<String, ({int requests, int bytesOut, int bytesIn, int blocked})> totals() {
    final out = <String, ({int requests, int bytesOut, int bytesIn, int blocked})>{};
    for (final e in _entries) {
      final p = out[e.host] ?? (requests: 0, bytesOut: 0, bytesIn: 0, blocked: 0);
      out[e.host] = (requests: p.requests + 1, bytesOut: p.bytesOut + e.bytesOut, bytesIn: p.bytesIn + e.bytesIn, blocked: p.blocked + (e.blocked ? 1 : 0));
    }
    return out;
  }
}

/// An http client that refuses undeclared hosts and logs every request to the ledger (host, size, purpose, time; never the URL).
/// Redirects are followed by hand so each hop is checked against the declared list too.
class LedgerClient extends http.BaseClient {
  LedgerClient({http.Client? inner, NetworkLedger? ledger, this.maxRedirects = 3})
      : _inner = inner ?? http.Client(),
        _ledger = ledger ?? NetworkLedger.instance;

  final http.Client _inner;
  final NetworkLedger _ledger;
  final int maxRedirects;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final host = request.url.host.toLowerCase();
    final purpose = _ledger.purposeFor(host);
    if (purpose == null || request.url.scheme != 'https' || (request.url.hasPort && request.url.port != 443)) {
      _ledger.record(LedgerEntry(at: _ledger.nowMinute(), host: host.isEmpty ? '(none)' : host, purpose: 'blocked: not declared', method: request.method, status: null, bytesOut: 0, bytesIn: 0, blocked: true));
      throw UndeclaredHostException(host);
    }
    final out = request.contentLength ?? 0;
    request.followRedirects = false;
    try {
      final res = await _inner.send(request);
      final loc = res.headers['location'];
      final isRedirect = const {301, 302, 303, 307, 308}.contains(res.statusCode) && loc != null && maxRedirects > 0;
      final keepsBody = res.statusCode == 307 || res.statusCode == 308;
      // A redirect that must resend a body can only be followed when the body is in memory; otherwise it is handed back unfollowed.
      final canFollow = isRedirect && (!keepsBody || request is http.Request || request.method == 'GET' || request.method == 'HEAD');
      if (canFollow) {
        final next = request.url.resolve(loc);
        _ledger.record(LedgerEntry(at: _ledger.nowMinute(), host: host, purpose: purpose, method: request.method, status: res.statusCode, bytesOut: out, bytesIn: 0));
        await res.stream.drain<void>();
        final toGet = !keepsBody && request.method == 'POST';
        final r = http.Request(toGet ? 'GET' : request.method, next)..followRedirects = false;
        r.headers.addAll(request.headers);
        if (next.host.toLowerCase() != host) {
          r.headers.removeWhere((k, _) => const {'authorization', 'cookie', 'proxy-authorization', 'x-install-token'}.contains(k.toLowerCase()));
        }
        if (!toGet && request is http.Request) r.bodyBytes = request.bodyBytes;
        return await LedgerClient(inner: _inner, ledger: _ledger, maxRedirects: maxRedirects - 1).send(r);
      }
      var counted = 0;
      var finished = false;
      void finish(String? err) {
        if (finished) return;
        finished = true;
        _ledger.record(LedgerEntry(at: _ledger.nowMinute(), host: host, purpose: purpose, method: request.method, status: res.statusCode, bytesOut: out, bytesIn: counted, errorType: err));
      }

      late final StreamSubscription<List<int>> sub;
      final ctl = StreamController<List<int>>(sync: true);
      ctl.onListen = () {
        sub = res.stream.listen(
          (d) {
            counted += d.length;
            ctl.add(d);
          },
          onError: (Object e, StackTrace st) {
            finish(e.runtimeType.toString());
            ctl.addError(e, st);
          },
          onDone: () {
            finish(null);
            ctl.close();
          },
        );
        ctl.onPause = sub.pause;
        ctl.onResume = sub.resume;
      };
      ctl.onCancel = () {
        finish('cancelled'); // a body read abandoned by a timeout is still traffic that happened
        return sub.cancel();
      };
      return http.StreamedResponse(ctl.stream, res.statusCode,
          contentLength: res.contentLength, request: res.request, headers: res.headers, isRedirect: res.isRedirect, persistentConnection: res.persistentConnection, reasonPhrase: res.reasonPhrase);
    } on UndeclaredHostException {
      rethrow;
    } on Object catch (e) {
      _ledger.record(LedgerEntry(at: _ledger.nowMinute(), host: host, purpose: purpose, method: request.method, status: null, bytesOut: out, bytesIn: 0, errorType: e.runtimeType.toString()));
      rethrow;
    }
  }

  @override
  void close() => _inner.close();
}
