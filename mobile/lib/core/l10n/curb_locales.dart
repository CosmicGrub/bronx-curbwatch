import 'dart:ui' show Locale;

/// How much we can vouch for a language. Never "reviewed" unless a human reviewer is recorded in tools/i18n/REVIEW_STATUS.csv.
enum LangBadge {
  /// English source text.
  original,

  /// Machine translation whose core vocabulary was compared with official NYC translated pages (tools/i18n/DICTIONARY_EVIDENCE.csv).
  dictionaryChecked,

  /// Machine translation with weak or no verification.
  preview,
}

/// Native names are written as \uXXXX escapes on purpose: the localisation gate allows non-Latin characters only in ARB and Android strings files.
/// One language the app can show. This registry is the single place that knows locale codes (the localisation gate allows
/// `Locale(` literals only under core/l10n and in app_bootstrap.dart).
class CurbLocale {
  const CurbLocale({
    required this.tag,
    required this.locale,
    required this.nativeName,
    required this.englishName,
    required this.wave,
    required this.badge,
    this.rtl = false,
    this.ttsTags = const [],
    this.formatLocale = 'en_US',
    this.frameworkLocale,
    this.webSafe = true,
    this.hidden = false,
  });

  /// Stored in the `langOverride` setting.
  final String tag;
  final Locale locale;

  /// The language written in its own script, shown in the picker.
  final String nativeName;
  final String englishName;
  final int wave;
  final LangBadge badge;
  final bool rtl;

  /// Candidate text-to-speech language tags, best first. Empty means "do not attempt voice".
  final List<String> ttsTags;

  /// Locale used with package:intl for dates and numbers (ht and yi have no intl data and borrow fr and he).
  final String formatLocale;

  /// Locale for Flutter's own widgets (Material, Cupertino). Null = the locale itself.
  final Locale? frameworkLocale;

  /// False when the script needs fonts the browser preview would download from a forbidden host.
  final bool webSafe;
  final bool hidden;

  bool get isEnglish => locale.languageCode == 'en';
}

class CurbLocales {
  CurbLocales._();

  static const en = CurbLocale(
      tag: 'en', locale: Locale('en', 'US'), nativeName: 'English', englishName: 'English', wave: 0, badge: LangBadge.original, ttsTags: ['en-US']);

  static const all = <CurbLocale>[
    en,
    CurbLocale(tag: 'en-XS', locale: Locale('en', 'XS'), nativeName: 'Simple English', englishName: 'Simple English', wave: 0, badge: LangBadge.original, ttsTags: ['en-US']),
    CurbLocale(tag: 'es', locale: Locale('es'), nativeName: 'Español', englishName: 'Spanish', wave: 1, badge: LangBadge.dictionaryChecked, ttsTags: ['es-US', 'es-ES'], formatLocale: 'es_US'),
    CurbLocale(
        tag: 'zh-Hans',
        locale: Locale('zh'),
        nativeName: '\u7B80\u4F53\u4E2D\u6587',
        englishName: 'Chinese, Simplified',
        wave: 1,
        badge: LangBadge.dictionaryChecked,
        ttsTags: ['zh-CN', 'cmn-Hans-CN'],
        formatLocale: 'zh_CN',
        webSafe: false),
    CurbLocale(
        tag: 'zh-Hant',
        locale: Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
        nativeName: '\u7E41\u9AD4\u4E2D\u6587',
        englishName: 'Chinese, Traditional',
        wave: 1,
        badge: LangBadge.dictionaryChecked,
        ttsTags: ['zh-TW', 'cmn-Hant-TW', 'yue-HK'],
        formatLocale: 'zh_TW',
        frameworkLocale: Locale('zh', 'TW'),
        webSafe: false),
    CurbLocale(tag: 'fr', locale: Locale('fr'), nativeName: 'Français', englishName: 'French', wave: 1, badge: LangBadge.dictionaryChecked, ttsTags: ['fr-FR', 'fr-CA'], formatLocale: 'fr'),
    CurbLocale(tag: 'ru', locale: Locale('ru'), nativeName: '\u0420\u0443\u0441\u0441\u043A\u0438\u0439', englishName: 'Russian', wave: 1, badge: LangBadge.dictionaryChecked, ttsTags: ['ru-RU'], formatLocale: 'ru', webSafe: false),
    CurbLocale(tag: 'ko', locale: Locale('ko'), nativeName: '\uD55C\uAD6D\uC5B4', englishName: 'Korean', wave: 1, badge: LangBadge.dictionaryChecked, ttsTags: ['ko-KR'], formatLocale: 'ko', webSafe: false),
    CurbLocale(tag: 'ar', locale: Locale('ar'), nativeName: '\u0627\u0644\u0639\u0631\u0628\u064A\u0629', englishName: 'Arabic', wave: 1, badge: LangBadge.dictionaryChecked, rtl: true, ttsTags: ['ar', 'ar-SA'], formatLocale: 'ar', webSafe: false),
    CurbLocale(tag: 'pl', locale: Locale('pl'), nativeName: 'Polski', englishName: 'Polish', wave: 1, badge: LangBadge.dictionaryChecked, ttsTags: ['pl-PL'], formatLocale: 'pl'),
    CurbLocale(tag: 'it', locale: Locale('it'), nativeName: 'Italiano', englishName: 'Italian', wave: 1, badge: LangBadge.dictionaryChecked, ttsTags: ['it-IT'], formatLocale: 'it'),
    CurbLocale(tag: 'ur', locale: Locale('ur'), nativeName: '\u0627\u0631\u062F\u0648', englishName: 'Urdu', wave: 2, badge: LangBadge.preview, rtl: true, ttsTags: ['ur-PK'], formatLocale: 'ur', webSafe: false),
    CurbLocale(tag: 'bn', locale: Locale('bn'), nativeName: '\u09AC\u09BE\u0982\u09B2\u09BE', englishName: 'Bengali', wave: 2, badge: LangBadge.preview, ttsTags: ['bn-IN', 'bn-BD'], formatLocale: 'bn', webSafe: false),
    CurbLocale(
        tag: 'ht',
        locale: Locale('ht'),
        nativeName: 'Kreyòl ayisyen',
        englishName: 'Haitian Creole',
        wave: 3,
        badge: LangBadge.preview,
        ttsTags: ['ht-HT'],
        formatLocale: 'fr',
        frameworkLocale: Locale('fr')),
    CurbLocale(
        tag: 'yi',
        locale: Locale('yi'),
        nativeName: '\u05D9\u05D9\u05B4\u05D3\u05D9\u05E9',
        englishName: 'Yiddish',
        wave: 3,
        badge: LangBadge.preview,
        rtl: true,
        ttsTags: ['yi'],
        formatLocale: 'he',
        frameworkLocale: Locale('he'),
        webSafe: false),
    // Pseudo-locale for tests and eyeballing: accented text padded to about 1.6x. Never offered to users.
    CurbLocale(tag: 'en-XA', locale: Locale('en', 'XA'), nativeName: 'Pseudo', englishName: 'Pseudo-locale', wave: 0, badge: LangBadge.original, hidden: true, ttsTags: ['en-US']),
  ];

  static CurbLocale? byTag(String tag) {
    for (final l in all) {
      if (l.tag == tag) return l;
    }
    return null;
  }

  /// The choices shown in the picker (everything but English, the pseudo-locale).
  static List<CurbLocale> get pickable => [for (final l in all) if (!l.hidden && l.tag != 'en' && isShipped(l)) l];

  /// Languages whose translation file is actually bundled. v0.7.0 ships English plus the machine translations listed here; the registry keeps the planned
  /// languages so the work resumes in v0.7.0 without rewrites. Add a tag here only together with its ARB file and review status.
  static const Set<String> shippedTags = {'en', 'es', 'zh-Hans', 'zh-Hant', 'fr', 'ru', 'ko'};
  static bool isShipped(CurbLocale l) => shippedTags.contains(l.tag);

  static List<Locale> get supportedLocales => [for (final l in all) if (isShipped(l)) l.locale];

  /// Matches one of the phone's preferred locales to a shipped language. Chinese: Traditional for TW, HK, MO or script Hant.
  static CurbLocale? matchDevice(Iterable<Locale> preferred) {
    for (final d in preferred) {
      final lang = d.languageCode;
      if (lang == 'en') return en;
      if (lang == 'zh') {
        final trad = d.scriptCode == 'Hant' || (d.scriptCode == null && const {'TW', 'HK', 'MO'}.contains(d.countryCode));
        final z = byTag(trad ? 'zh-Hant' : 'zh-Hans');
        return (z != null && isShipped(z)) ? z : null;
      }
      for (final l in all) {
        if (!l.hidden && isShipped(l) && l.locale.languageCode == lang && l.tag != 'en-XS') return l;
      }
    }
    return null;
  }

  /// '' or unknown -> English (today's behaviour); 'device' -> follow the phone; otherwise the registry entry.
  static CurbLocale resolve(String override, Iterable<Locale> deviceLocales) {
    if (override.isEmpty || override == 'en') return en;
    if (override == 'device') return matchDevice(deviceLocales) ?? en;
    final l = byTag(override);
    return (l != null && isShipped(l)) ? l : en;
  }
}
