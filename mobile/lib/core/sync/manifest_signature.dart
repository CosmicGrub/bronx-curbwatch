import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:crypto/crypto.dart' as hash;
import 'package:flutter/foundation.dart';

/// Thrown when the pack manifest or overrides document is unsigned, mis-signed, signed by an unknown key, or no key is pinned.
/// Callers must not download or install anything and should show a calm "Update check failed" status.
class ManifestSignatureException implements Exception {
  ManifestSignatureException(this.reason);
  final String reason;
  @override
  String toString() => 'ManifestSignatureException: $reason';
}

/// Serialises [v] exactly like Python `json.dumps(v, sort_keys=True, separators=(",", ":"), ensure_ascii=True)`.
///
/// Supports maps (string keys, sorted by Unicode code point at every level), lists, strings, ints, bools and null.
/// Floats are rejected: the signed manifest never contains them and their text form differs between languages.
/// Do NOT use jsonEncode for this: key order and non-ASCII handling differ.
String canonicalise(Object? v) {
  final b = StringBuffer();
  _write(b, v);
  return b.toString();
}

void _write(StringBuffer b, Object? v) {
  if (v == null) {
    b.write('null');
  } else if (v is bool) {
    b.write(v ? 'true' : 'false');
  } else if (v is int) {
    b.write(v.toString());
  } else if (v is double) {
    throw const FormatException('floats are not allowed in a signed manifest');
  } else if (v is String) {
    _writeString(b, v);
  } else if (v is List) {
    b.write('[');
    for (var i = 0; i < v.length; i++) {
      if (i > 0) b.write(',');
      _write(b, v[i]);
    }
    b.write(']');
  } else if (v is Map) {
    final keys = [for (final k in v.keys) k is String ? k : throw const FormatException('non-string key')];
    keys.sort(_compareCodePoints);
    b.write('{');
    for (var i = 0; i < keys.length; i++) {
      if (i > 0) b.write(',');
      _writeString(b, keys[i]);
      b.write(':');
      _write(b, v[keys[i]]);
    }
    b.write('}');
  } else {
    throw FormatException('unsupported type ${v.runtimeType}');
  }
}

/// Python sorts str keys by code point; Dart's String.compareTo uses UTF-16 units (differs for astral characters).
int _compareCodePoints(String a, String b) {
  final x = a.runes.iterator, y = b.runes.iterator;
  while (true) {
    final hx = x.moveNext(), hy = y.moveNext();
    if (!hx || !hy) return hx == hy ? 0 : (hx ? 1 : -1);
    if (x.current != y.current) return x.current < y.current ? -1 : 1;
  }
}

void _writeString(StringBuffer b, String s) {
  b.write('"');
  for (final u in s.codeUnits) {
    switch (u) {
      case 0x22:
        b.write(r'\"');
      case 0x5c:
        b.write(r'\\');
      case 0x0a:
        b.write(r'\n');
      case 0x0d:
        b.write(r'\r');
      case 0x09:
        b.write(r'\t');
      case 0x08:
        b.write(r'\b');
      case 0x0c:
        b.write(r'\f');
      default:
        // Python escapes everything outside space..'~' (including DEL) as \uXXXX, lowercase, UTF-16 surrogate pairs.
        if (u < 0x20 || u > 0x7e) {
          b.write('\\u${u.toRadixString(16).padLeft(4, '0')}');
        } else {
          b.writeCharCode(u);
        }
    }
  }
  b.write('"');
}

/// Verifies the Ed25519 signature on a pack manifest or overrides document against compile-time pinned public keys.
///
/// Key source: `--dart-define=CURBWATCH_MANIFEST_PUBKEY=<base64 raw 32-byte key>` (and optionally
/// `CURBWATCH_MANIFEST_PUBKEYS=<comma list>` for rotation). The key is never fetched from the server.
///
/// FAIL CLOSED: with no usable key pinned, [verify] throws [ManifestSignatureException] for every document, so a build
/// without a key can neither install a downloaded pack nor believe a live override (the app keeps its bundled pack and the
/// statutory holiday calendar). The only way to skip verification is the developer define
/// `--dart-define=CURBWATCH_ALLOW_UNSIGNED_DEV=true`, and that is ignored entirely in release builds ([kReleaseMode]).
class ManifestVerifier {
  /// [allowUnsigned] defaults to the compile-time define; tests pass it explicitly. It never has any effect in release mode.
  ManifestVerifier(Iterable<String> publicKeysB64, {bool? allowUnsigned, @visibleForTesting bool? releaseMode})
      : _keys = _index(publicKeysB64),
        _allowUnsignedRequested = allowUnsigned ?? devAllowUnsigned,
        _release = releaseMode ?? kReleaseMode;

  factory ManifestVerifier.fromEnvironment() => ManifestVerifier([
        const String.fromEnvironment('CURBWATCH_MANIFEST_PUBKEY'),
        ...const String.fromEnvironment('CURBWATCH_MANIFEST_PUBKEYS').split(','),
      ]);

  /// Developer escape hatch (off unless the define is passed; never honoured when [kReleaseMode] is true).
  static const bool devAllowUnsigned = bool.fromEnvironment('CURBWATCH_ALLOW_UNSIGNED_DEV');

  final Map<String, Uint8List> _keys; // key_id -> raw public key
  final bool _allowUnsignedRequested;
  final bool _release;
  static bool _loggedDisabled = false;

  /// True when at least one valid 32-byte key is pinned.
  bool get enabled => _keys.isNotEmpty;

  /// True only in a non-release build that explicitly opted in to unsigned documents. Release builds: always false.
  bool get allowsUnsigned => !_release && _allowUnsignedRequested;

  static Map<String, Uint8List> _index(Iterable<String> keys) {
    final out = <String, Uint8List>{};
    for (final k in keys) {
      final t = k.trim();
      if (t.isEmpty) continue;
      try {
        final raw = base64.decode(t);
        if (raw.length != 32) continue;
        out[hash.sha256.convert(raw).toString().substring(0, 16)] = Uint8List.fromList(raw);
      } on FormatException { /* silent-ok: unparseable optional input falls back to the default */
        // an unusable pinned key is ignored; if none remain, verification is disabled
      }
    }
    return out;
  }

  /// Throws [ManifestSignatureException] unless the manifest is validly signed by a pinned key. With no key pinned it throws
  /// too (fail closed), except in a non-release build started with CURBWATCH_ALLOW_UNSIGNED_DEV, where it returns.
  /// Checks in order: signature object, alg == ed25519, key_id pinned, 64-byte base64 value, signature itself.
  Future<void> verify(Map<String, Object?> manifest) async {
    if (!enabled) {
      if (!allowsUnsigned) throw ManifestSignatureException('no pinned signing key');
      if (!_loggedDisabled) {
        _loggedDisabled = true;
        debugPrint('DEV ONLY: manifest signature verification skipped (CURBWATCH_ALLOW_UNSIGNED_DEV, no pinned key).');
      }
      return;
    }
    final sig = manifest['signature'];
    if (sig is! Map) throw ManifestSignatureException('manifest is not signed');
    if (sig['alg'] != 'ed25519') throw ManifestSignatureException('unsupported signature algorithm');
    final keyId = sig['key_id'];
    final raw = keyId is String ? _keys[keyId] : null;
    if (raw == null) throw ManifestSignatureException('signing key is not pinned');
    final value = sig['value'];
    final Uint8List bytes;
    try {
      bytes = base64.decode(value is String ? value : '');
    } on FormatException {
      throw ManifestSignatureException('signature is not valid base64');
    }
    if (bytes.length != 64) throw ManifestSignatureException('signature has the wrong length');
    final body = Map<String, Object?>.of(manifest)..remove('signature');
    final String canon;
    try {
      canon = canonicalise(body);
    } on FormatException catch (e) {
      throw ManifestSignatureException('manifest cannot be canonicalised: ${e.message}');
    }
    final ok = await Ed25519().verify(
      utf8.encode(canon),
      signature: Signature(bytes, publicKey: SimplePublicKey(raw, type: KeyPairType.ed25519)),
    );
    if (!ok) throw ManifestSignatureException('signature does not match');
  }
}
