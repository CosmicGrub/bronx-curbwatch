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
  t = t.replaceAllMapped(RegExp(r'''(plate|state|\$where|where|summons_number)\s*(=|%3D|%3d)\s*(%27|')?[^\s,;&'")\]]*(%27|')?''', caseSensitive: false), (m) => '${m.group(1)}=<redacted>');
  // sqflite exceptions end with `sql '...' args [v1, v2, ...]`: the bound values can be a plate or a coordinate. Drop them to end of line.
  t = t.replaceAll(RegExp(r'args\s*\[[^\n]*', caseSensitive: false), 'args [<redacted>]');
  // Coordinates: labelled (lat: 40.84, lng=-73.86) and bare decimal pairs (40.8448, -73.8648). The privacy policy says coordinates are
  // removed from logs; this is what does it.
  t = t.replaceAllMapped(RegExp(r'\b(lat(?:itude)?|lng|lon(?:gitude)?)\s*[:=]\s*-?\d+(?:\.\d+)?', caseSensitive: false), (m) => '${m.group(1)}=<coord>');
  t = t.replaceAll(RegExp(r'-?\d{1,3}\.\d{3,}\s*[,;/]\s*-?\d{1,3}\.\d{3,}'), '<coord>');
  // Bare query strings.
  t = t.replaceAll(RegExp(r'\?[^\s]*=[^\s]*'), '?<redacted>');
  return t;
}

/// Short, non-identifying description for catch blocks: the exception type only.
String errorKind(Object error) => error.runtimeType.toString();
