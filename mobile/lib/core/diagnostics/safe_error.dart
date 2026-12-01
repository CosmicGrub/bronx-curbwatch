/// Strips anything that could identify a request from error text before it is logged or shown.
///
/// `package:http` exceptions (`ClientException`, `SocketException` with a uri) embed the full request URL.
/// For NYC Open Data plate lookups that URL contains `plate='ABC123'`, so error text must never reach the
/// shareable diagnostics file unsanitised.
String safeErrorText(Object? error) => scrubSensitive('$error');

String scrubSensitive(String s) {
  var t = s;
  // Whole URLs (scheme://host/path?query) first.
  t = t.replaceAll(RegExp(r'''[a-zA-Z][a-zA-Z0-9+.\-]*://[^\s,;'")\]]+'''), '<url>');
  // Percent-encoded SoQL fragments that survive without a scheme: plate=..., state=..., $where=...
  t = t.replaceAll(RegExp(r'''(plate|state|\$where|where|summons_number)\s*(=|%3D|%3d)\s*(%27|')?[^\s,;&'")\]]*(%27|')?''', caseSensitive: false), r'$1=<redacted>');
  // sqflite exceptions end with `sql '...' args [v1, v2, ...]`: the bound values can be a plate or a coordinate. Drop them to end of line.
  t = t.replaceAll(RegExp(r'args\s*\[[^\n]*', caseSensitive: false), 'args [<redacted>]');
  // Bare query strings.
  t = t.replaceAll(RegExp(r'\?[^\s]*=[^\s]*'), '?<redacted>');
  return t;
}

/// Short, non-identifying description for catch blocks: the exception type only.
String errorKind(Object error) => error.runtimeType.toString();
