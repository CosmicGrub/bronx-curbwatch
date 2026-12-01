import 'dart:convert';
import 'dart:ui' show Locale, PlatformDispatcher;

import '../../l10n/app_localizations.dart';
import 'curb_locales.dart';

/// Context-free access to the app's text. Widgets use `AppLocalizations.of(context)`; everything that has no BuildContext
/// (alarm planners, notification text, WorkManager isolates, the car bridge, tests) uses [CurbL10n.t].
///
/// Default is English, exactly as before translations existed. Generated [AppLocalizations] classes are plain Dart (no assets,
/// no platform channel), so [lookupAppLocalizations] works inside a background isolate.
class CurbL10n {
  CurbL10n._();

  static CurbLocale _current = CurbLocales.en;
  static AppLocalizations _t = lookupAppLocalizations(CurbLocales.en.locale);

  static AppLocalizations get t => _t;
  static CurbLocale get current => _current;

  /// Switches the language used by [t]. Called from settings changes (applyGlobalSettings) and at isolate start.
  static void use(CurbLocale l) {
    try {
      _t = lookupAppLocalizations(l.locale);
      _current = l;
    } catch (_) {
      // silent-ok: A language without a bundled translation falls back to English rather than crashing an alert or the UI.
      _current = CurbLocales.en;
      _t = lookupAppLocalizations(CurbLocales.en.locale);
    }
  }

  /// Resolves the stored `langOverride` value ('' | 'device' | tag) and switches to it.
  static void configure(String override, {Iterable<Locale>? deviceLocales}) =>
      use(CurbLocales.resolve(override, deviceLocales ?? PlatformDispatcher.instance.locales));

  /// For background isolates: reads the setting row `s1.langOverride` (stored as JSON) through [read] and switches to it.
  /// Any failure leaves English in place.
  static Future<void> loadFrom(Future<String?> Function(String key) read) async {
    try {
      final raw = await read('s1.langOverride');
      if (raw == null) return;
      final v = jsonDecode(raw);
      configure(v is String ? v : '');
    } catch (_) {
      // silent-ok: an unreadable language setting means English, which is the safe default for an alert.
    }
  }

  /// Text for a specific language regardless of the current one (tests, previews).
  static AppLocalizations forTag(String tag) => lookupAppLocalizations((CurbLocales.byTag(tag) ?? CurbLocales.en).locale);

  /// Money as printed on a ticket: "$65.00", Western digits in every language.
  static String money(double amount) => '\$${amount.toStringAsFixed(2)}';

  /// Wraps user data (a street name, a plate, a number) so it keeps its own direction inside right-to-left text.
  static String isolate(String text) => _current.rtl ? '\u2066$text\u2069' : text;

  /// Short weekday name for DateTime.weekday (1 = Monday). Used inside rule text and times.
  static String weekdayShort(int weekday) {
    final l = _t;
    return switch (weekday) {
      1 => l.weekdayMon,
      2 => l.weekdayTue,
      3 => l.weekdayWed,
      4 => l.weekdayThu,
      5 => l.weekdayFri,
      6 => l.weekdaySat,
      _ => l.weekdaySun,
    };
  }

  /// True when the app is showing a machine translation (the "English governs" note belongs next to safety text then).
  static bool get isTranslated => !_current.isEnglish;
}
