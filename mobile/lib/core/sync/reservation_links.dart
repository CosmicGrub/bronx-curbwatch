import 'package:url_launcher/url_launcher.dart';
import '../diagnostics/crash_log.dart';

/// https hand-off links to reservation sites. No API calls, no accounts, no prices.
///
/// Verification state (2026-12-01):
///  * ParkWhiz: `https://www.parkwhiz.com/?lat=..&lng=..` is the documented coordinates-only web link
///    (partners.arrive.com web-links/search-page). Time options need a /destination/{Name} route, so none are sent.
///  * SpotHero: no public documentation for web search URL parameters was found. `/search?latitude=..&longitude=..`
///    loads (HTTP 200) but whether it pre-fills the map is UNVERIFIED; at worst the user lands on SpotHero search.
class ReservationLinks {
  ReservationLinks._();

  static const spotHeroHost = 'spothero.com';
  static const parkWhizHost = 'www.parkwhiz.com';

  static Uri spotHero(double lat, double lng) =>
      Uri.https(spotHeroHost, '/search', {'latitude': lat.toStringAsFixed(6), 'longitude': lng.toStringAsFixed(6)});

  static Uri parkWhiz(double lat, double lng) =>
      Uri.https(parkWhizHost, '/', {'lat': lat.toStringAsFixed(6), 'lng': lng.toStringAsFixed(6)});

  /// Opens [uri] in the external browser/app. Returns false (never throws) when nothing could handle it.
  static Future<bool> open(Uri uri, {Future<bool> Function(Uri)? launcher}) async {
    if (uri.scheme != 'https' || (uri.host != spotHeroHost && uri.host != parkWhizHost)) return false;
    try {
      return await (launcher ?? (u) => launchUrl(u, mode: LaunchMode.externalApplication))(uri);
    } catch (e, st) {
      CrashLog.recordError('open reservation link', e, st); // the card shows a calm "could not open" message
      return false;
    }
  }
}
