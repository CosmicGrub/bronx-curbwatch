import 'package:url_launcher/url_launcher.dart';

import '../diagnostics/crash_log.dart';

/// The ONLY place the app hands a link to another app. Every outbound link goes through [safeOpen], which refuses any
/// scheme or host that is not on the list below. (test/safe_open_test.dart fails if any other file calls launchUrl.)
const kSafeLinkHosts = <String>{
  'spothero.com',
  'www.parkwhiz.com',
  'www.google.com', // Google Maps directions
  'maps.apple.com',
  'portal.311.nyc.gov',
  'play.google.com', // ParkNYC store page
  'apps.apple.com',
  'www.parknycapp.com',
};

/// City sites: nyc.gov and any subdomain of it, over https only.
bool _isNycGov(String host) => host == 'nyc.gov' || host.endsWith('.nyc.gov');

/// True when [u] is an https link on an allowed host (no port, no embedded credentials), or a `tel:` link with digits only.
bool isSafeLink(Uri u) {
  if (u.scheme == 'tel') return RegExp(r'^\+?\d{3,15}$').hasMatch(u.path);
  if (u.scheme != 'https' || u.hasPort || u.userInfo.isNotEmpty) return false;
  final h = u.host.toLowerCase();
  return kSafeLinkHosts.contains(h) || _isNycGov(h);
}

typedef LinkLauncher = Future<bool> Function(Uri url);

Future<bool> _platformLaunch(Uri u) => launchUrl(u, mode: LaunchMode.externalApplication);

/// Opens [url] in the browser or the matching app. Returns false (never throws) when the link is not allowed or nothing handles it.
Future<bool> safeOpen(Uri url, {LinkLauncher? launcher}) async {
  if (!isSafeLink(url)) return false;
  try {
    return await (launcher ?? _platformLaunch)(url);
  } catch (e, st) {
    CrashLog.recordError('open external link', e, st); // callers show a calm "could not open" message
    return false;
  }
}
