import 'package:shared_preferences/shared_preferences.dart';

import 'manifest_signature.dart';

/// A signed document is stale, expired or older than one the phone already accepted (a replay).
class FreshnessException implements Exception {
  FreshnessException(this.reason);

  /// One of: missing_freshness | expired | serial_in_future | stale_serial.
  final String reason;
  @override
  String toString() => 'FreshnessException: $reason';
}

/// Remembers the highest `serial` accepted per document, so an attacker who can replay old (validly signed) responses
/// cannot roll the phone back to yesterday's overrides. Holds only a name and a number.
abstract class SerialStore {
  Future<int?> highest(String doc);
  Future<void> record(String doc, int serial);
}

class MemorySerialStore implements SerialStore {
  final Map<String, int> _m = {};
  @override
  Future<int?> highest(String doc) async => _m[doc];
  @override
  Future<void> record(String doc, int serial) async => _m[doc] = serial;
}

class PrefsSerialStore implements SerialStore {
  static String _k(String doc) => 'api.serial.$doc.v1';
  @override
  Future<int?> highest(String doc) async => (await SharedPreferences.getInstance()).getInt(_k(doc));
  @override
  Future<void> record(String doc, int serial) async => (await SharedPreferences.getInstance()).setInt(_k(doc), serial);
}

/// Mirrors the backend's `verify_document` (backend/api/manifest_signing.py): signature, then `valid_until`, then `serial`.
///
/// Fail closed: a document is accepted only if it is signed by a pinned key. With no key pinned every check throws
/// [ManifestSignatureException] (see [ManifestVerifier]); the single exception is a non-release developer build started with
/// CURBWATCH_ALLOW_UNSIGNED_DEV, where the checks are skipped. Release builds always verify.
class FreshnessGuard {
  FreshnessGuard({required this.verifier, SerialStore? store, DateTime Function()? now, this.skew = const Duration(minutes: 10)})
      : store = store ?? MemorySerialStore(),
        _now = now ?? DateTime.now;

  final ManifestVerifier verifier;
  final SerialStore store;
  final Duration skew;
  final DateTime Function() _now;

  /// A serial is epoch seconds at generation, so one more than a day ahead of this phone's clock is not a real document
  /// (a server clock fault would otherwise raise the floor to the future and lock every later correct document out).
  static const Duration maxFuture = Duration(days: 1);
  Future<void> _chain = Future<void>.value(); // checks run one at a time so overlapping fetches cannot lower the floor

  /// False only for the developer opt-in described above (never in release): the checks are skipped entirely.
  bool get enabled => verifier.enabled || !verifier.allowsUnsigned;

  /// Throws [ManifestSignatureException] or [FreshnessException]; returns normally when [doc] may be used.
  /// The serial is recorded only after every check passes, so a rejected document never moves the floor.
  Future<void> check(String name, Map<String, Object?> doc) {
    if (!enabled) return Future<void>.value();
    final run = _chain.then((_) => _check(name, doc));
    _chain = run.then((_) {}, onError: (Object _) {}); // a failed check must not block the next one
    return run;
  }

  Future<void> _check(String name, Map<String, Object?> doc) async {
    await verifier.verify(doc);
    final serial = doc['serial'];
    final until = _parse(doc['valid_until']);
    if (serial is! int || until == null) throw FreshnessException('missing_freshness');
    final now = _now().toUtc();
    if (now.isAfter(until.add(skew))) throw FreshnessException('expired');
    if (serial > now.add(maxFuture).millisecondsSinceEpoch ~/ 1000) throw FreshnessException('serial_in_future');
    final floor = await store.highest(name);
    if (floor != null && serial < floor) throw FreshnessException('stale_serial');
    if (floor == null || serial > floor) await store.record(name, serial);
  }

  static final _fmt = RegExp(r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$');
  static DateTime? _parse(Object? v) {
    if (v is! String || !_fmt.hasMatch(v)) return null;
    return DateTime.tryParse(v)?.toUtc();
  }
}
