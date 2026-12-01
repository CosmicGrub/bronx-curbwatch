# CurbWatch localisation design (Team L)

Status: Phase 1 design, validated by a scratch Flutter project (see "What was proven"). Nothing in mobile/ has been changed
yet. Everything below stays behind the existing behaviour: **English is the default and nothing changes until the user
picks a language.**

## 1. Decisions in one table

| Topic | Decision |
|---|---|
| Mechanism | Flutter official `gen-l10n`: ARB in `mobile/lib/l10n/`, `mobile/l10n.yaml`, class `AppLocalizations`, `flutter_localizations` + `generate: true` in pubspec. `intl` stays in range (`>=0.19.0 <0.21.0` resolves to 0.20.3, the version flutter_localizations pins). |
| Source of truth | `app_en.arb`. All keys, `@key` metadata (description, placeholders, `x-safety`) live only there. Translations hold plain key/value. |
| Locales | en (source), en_XS (Simple English, partial overrides, falls back to en), es, zh (Simplified; the mandatory base for scripts), zh_Hant, ru, bn, ht, ko, ar, ur, fr, pl, yi, it, plus hidden en_XA (pseudo). |
| Default | `langOverride` unset = English (en-US), exactly today's behaviour. "Use device language" is an explicit picker choice, not the default. |
| Setting | New `AppSettings.langOverride` String, '' = default English, 'device', or a tag (`es`, `zh-Hans`, `zh-Hant`, `en-XS`, ...). Stored by the existing SettingsRepository as row `s1.langOverride` (the brief's `lang_override`). Validated against the locale registry on read; unknown values repair to ''. |
| Context-free text | `CurbL10n` (new, `core/l10n/curb_l10n.dart`): static `AppLocalizations t`, `Locale locale`, `loadFrom(read)`, `forTag(tag)` using the generated `lookupAppLocalizations(Locale)`. No BuildContext, no assets, no plugin: safe in WorkManager isolates, planners, the Android Auto bridge and tests. |
| Formatting | Pre-format dates, times, money and distances in Dart (`CurbFormat`, extends the existing `DisplayFormat`) and pass `String` placeholders into messages. Only plural counts are `int`. Reason: `intl` has no data for ht or yi (proven), and Settings units and 12/24 hour must still apply. |
| Digits | Western digits 0-9 in every language (signs, meters, tickets use them). Enforced by the checker and by `CurbFormat.digits()`. |
| Framework strings | `FallbackDelegate` wraps Material, Widgets and Cupertino delegates: ht uses fr, yi uses he (RTL), everything else native. |
| RTL | ar, ur, yi. Directionality comes from the locale (proven). Layouts converted to start/end, list in section 5. Plates, street names and numbers wrapped in Unicode isolates when the locale is RTL. |
| Fonts | None bundled. System fonts (Noto on Android) through Flutter's locale-aware fallback. Text carries the locale so Han picks Simplified vs Traditional shapes. |
| TTS | Locale map with availability probe; if the phone has no voice for the language, voice readout stays off with a message (never reads Haitian or Yiddish text with an English voice). |
| Notifications | Text is built at schedule time from `CurbL10n.t`; changing language re-plans pending alarms and re-creates channels (Android lets a channel's name and description be updated). Background isolate reads `s1.langOverride` from the isolate's own DB connection first. |
| Android native | `res/values-xx/strings.xml`, `locales_config.xml` + manifest `android:localeConfig` (Android 13 per-app language), `android:supportsRtl="true"`, `LocaleHelper.wrap(context)` in the car service, widget and receivers using the tag Dart pushes over the existing channel. |
| build.gradle | One line (48): `resourceConfigurations += ["en"]` becomes the list of shipped qualifiers. Without this change R8/aapt strips every translation. Edited in Phase 2 only, with a board entry. |
| Simple English | A language choice (`en-XS`), not a second setting: ARB with only the strings that benefit, class extends English so the rest falls back. Default English copy is itself moved toward plain language where it is safe (STYLE_GUIDE). |
| Policy | Machine translation by Claude, not certified. English governs. `englishGovernsNote` shown with safety strings. REVIEW_STATUS.csv tracks machine / reviewed / certified. |

## 2. Files Phase 2 adds or touches

New (all Team L): `mobile/l10n.yaml`, `mobile/lib/l10n/app_*.arb`, `mobile/lib/core/l10n/curb_locales.dart` (registry),
`curb_l10n.dart` (context-free text), `framework_delegates.dart`, `curb_format.dart`, `mobile/lib/features/settings/language_picker.dart`,
`mobile/android/.../res/values-*/strings.xml`, `res/xml/locales_config.xml`, `kotlin/.../LocaleHelper.kt`, tests under `mobile/test/l10n/`.

Touched (owner, announced on the board): `core/app_bootstrap.dart` (delegates, `supportedLocales`, `locale`, resolution callback),
`core/settings/app_settings.dart` and settings repository (one field), `features/settings/settings_screen.dart` (one entry),
`core/settings/display_format.dart` (formatting hooks), every file in string_inventory.csv (string extraction, minimal diffs),
`pubspec.yaml`, `.gitignore`, `AndroidManifest.xml`, `build.gradle` line 48, `tools/verify_all.sh` (already done, section 8).

## 3. Locale registry and resolution

`CurbLocale { tag, Locale locale, nativeName, englishName, tier, bool rtl, String ttsTag, String formatLocale, String frameworkLocale, String androidQualifier, bool hidden, bool webSafe }`.

| tag | Locale | native name in picker | formatLocale (intl) | framework | TTS tag | android qualifier |
|---|---|---|---|---|---|---|
| en | en_US | English | en_US | en | en-US | values |
| en-XS | en_XS | Simple English | en_US | en | en-US | (uses en) |
| es | es | Español | es_US | es | es-US | values-es |
| zh-Hans | zh | 简体中文 | zh_CN | zh | zh-CN | values-b+zh+Hans |
| zh-Hant | zh_Hant | 繁體中文 | zh_TW | zh_TW | zh-TW (or cmn-Hant-TW) | values-b+zh+Hant |
| ru | ru | Русский | ru | ru | ru-RU | values-ru |
| bn | bn | বাংলা | bn | bn | bn-IN, then bn-BD | values-bn |
| ht | ht | Kreyòl ayisyen | fr (no intl data) | fr | probe ht, else off | values-ht |
| ko | ko | 한국어 | ko | ko | ko-KR | values-ko |
| ar | ar | العربية | ar (Western digits forced) | ar | ar | values-ar |
| ur | ur | اردو | ur | ur | ur-PK | values-ur |
| fr | fr | Français | fr | fr | fr-FR | values-fr |
| pl | pl | Polski | pl | pl | pl-PL | values-pl |
| yi | yi | ייִדיש | he (no intl data) | he (RTL) | probe yi, else off | values-yi (also values-ji, see risks) |
| it | it | Italiano | it | it | it-IT | values-it |

Resolution (`resolveLocale(settings, deviceLocales)`):
1. `langOverride` '' or 'en' -> en_US. This preserves today's behaviour exactly.
2. `langOverride` is a tag -> its Locale, no matter what the phone says.
3. `langOverride` is 'device' -> walk the phone's preferred locales; script and region rules for Chinese (TW, HK, MO or script Hant -> zh_Hant, otherwise zh); language match otherwise; en_US if nothing matches. Never picks en_XA.
4. The picker shows each language in its own script plus an English name in a second line, "Use device language", and "Simple English". A one-time, dismissible suggestion ("Change to Español?") when the phone is set to a supported non-English language is optional and OFF in the plan (lead decision), because it would be new UI.

## 4. Context-free text and background isolates

```
core/l10n/curb_l10n.dart
  class CurbL10n {
    static AppLocalizations t = lookupAppLocalizations(const Locale('en', 'US'));
    static CurbLocale current = CurbLocale.en;
    static void use(CurbLocale l)                       // called by the app root on every settings change
    static Future<void> loadFrom(Future<String?> Function(String key) read)   // isolates: reads 's1.langOverride'
    static AppLocalizations forTag(String tag)          // for tests and for text built for another locale
  }
```

- App root: `SettingsController` change -> `CurbL10n.use(...)`, then re-plan alarms and refresh channels (see 6).
- WorkManager plate watch: `_BackgroundEnv.create()` already opens `curbwatch_user.db` and has `getSetting`. Phase 2 adds one
  line before any notification text is built: `await CurbL10n.loadFrom(env.getSetting)`. Generated `AppLocalizations`
  classes are plain Dart (no assets, no platform channel), so `lookupAppLocalizations` works in that isolate. Date symbols
  for intl: `initializeDateFormatting()` is called once per isolate by `CurbFormat.ensureReady()` (in-memory, synchronous data).
- Pure planners (`AlarmPlanner.planTicket`, etc.) stay pure and deterministic: they take an optional `AppLocalizations l`
  parameter defaulting to `CurbL10n.t`, so tests pass English or any locale explicitly.
- Rule engine: `rule_evaluator.dart` stays free of IO. It calls `CurbL10n.t` only to render the text of a finding (title,
  detail, headline). The **verdict, times and the structure of findings never depend on language**; a test evaluates the
  same fixtures in every locale and asserts identical verdicts, windows and move-by instants, only text differs.
  (If the lead prefers a stricter purity story, the alternative is findings as `MessageRef(key, args)` rendered at the edge;
  that is a larger diff and is not planned.)
- Text pushed to Kotlin (Android Auto rows, widget status) is rendered in Dart at push time in the current language; Kotlin-only
  labels come from `res/values*/strings.xml`.

## 5. RTL audit (Arabic, Urdu, Yiddish)

Method: grep of mobile/lib for physical-direction APIs. Result: 0 uses of `*Directional` classes today. Sites to convert in Phase 2
(`EdgeInsets.only(right:)` to `EdgeInsetsDirectional.only(end:)`, `Alignment.centerLeft` to `AlignmentDirectional.centerStart`):

- `main_web.dart:231` (right padding), `features/map/curb_inspector_sheet.dart:252-253` (right margin and padding),
  `features/map/bronx_map_screen.dart:289` (asymmetric `fromLTRB(14,8,6,8)`), `:303` and `:564` (`Alignment.centerLeft`), `:330` (right padding),
  `features/map/map_overlay_layout.dart:54` (`Alignment.bottomLeft`; the controls' side may stay physical if it matches the map's
  attribution corner, decide with D), `features/onboarding/profile_lock_sheet.dart:206` (right padding).
- `EdgeInsets.fromLTRB(a, b, a, d)` with equal left and right (all other hits) is symmetric and safe.
- `Icons.arrow_forward` is auto-mirrored by Flutter. Check any custom arrow or chevron `Icon` that is not in the Icons set.
- The map itself is geographic and is not mirrored. Compass, scale and attribution stay where MapLibre puts them.
- Android: manifest lacks `android:supportsRtl="true"` (default is false), needed for the home-screen widget and Android Auto
  rows. `widget_curb.xml` has no left/right attributes.
- Bidi safety: street names, plates and numbers are inserted with `CurbL10n.isolate(text)` (wraps in U+2066 and U+2069) when the
  locale is RTL, so "Grand Concourse" or "ABC1234" never reorders inside an Arabic sentence. Test with a plate and a street name in
  Arabic, Urdu and Yiddish strings.

## 6. Notifications, alarms, channels

- Alarm copy is created when the alarm is scheduled (AlarmPlanner) and shown later by the OS, so the language is the language at
  schedule time. A language change must re-plan: `SessionController` already re-arms alarms when settings change (meter lead);
  `langOverride` joins the same trigger. Ticket and hearing reminders are rebuilt from the vault the same way.
- Notification channel names and descriptions (`Parking plan reminders`, etc.) are visible in Android system settings. Android allows
  updating the name and description of an existing channel, so channels are re-created with the same ids after a language change.
  Channel ids never change (the gate checks they are unique).
- Plate watch (WorkManager, no BuildContext): see section 4. Test: fake `getSetting` returns 's1.langOverride' = "es", run
  `PlateWatchRunner`, assert the title captured by a fake notifier is Spanish; then 'ar' and assert no raw English fragment remains.
- Safety strings in notifications carry no "English governs" line (no room); About and the language picker state it once, and the
  inspector and ticket screens show `englishGovernsNote` beside them.

## 7. TTS (VoiceReadout)

`VoiceReadout.speak` currently forces `setLanguage('en-US')`. Phase 2: `await _tts.isLanguageAvailable(tag)`; if the result is 0 or less for
the language's `ttsTag` list, try the next tag (bn: bn-IN then bn-BD); if none, do not speak and surface "Voice readout is not available
in this language on this phone" once in Settings. Never fall back to speaking translated text with another language's voice.
Haitian Creole and Yiddish are unlikely to have Google voices; the design accepts that (no voice) rather than a wrong one.
Speech text comes from the same ARB messages, with spoken forms of units (`DisplayFormat.distanceSpoken` gets localized variants).
Test: pure function `ttsTagsFor(tag)` and a fake `FlutterTts` recording `setLanguage` calls.

## 8. Gates and tooling already in place

- `tools/i18n/scan_strings.py` regenerates `string_inventory.csv` (Dart lexer + context heuristics, Kotlin, XML).
- `tools/i18n/check_arb.py` is called by `tools/verify_all.sh` (gate "localisation", edited by L on 2026-12-01, announced to H).
- `tools/i18n/pseudo.py` generates `app_en_XA.arb` (accents, 1.6x padding; keeps placeholders, ICU and do-not-translate tokens).
- Generated Dart (`mobile/lib/l10n/app_localizations*.dart`) is git-ignored and rebuilt by `flutter pub get` or `flutter gen-l10n`
  (verified: deleting it and running `flutter pub get` regenerates; `flutter test` alone does NOT, so verify_all runs `flutter gen-l10n`).

## 9. What was proven in the scratch project (/tmp/l10n_proto, Flutter 3.38 toolchain on this machine)

1. gen-l10n accepts all 15 locales. `zh_Hans` and `zh_Hant` alone fail: a base `app_zh.arb` is mandatory, so zh = Simplified, `zh_Hant` extends it.
2. `en_XS` with a subset of keys generates `AppLocalizationsEnXs extends AppLocalizationsEn` (the fallback works).
3. `intl` 0.20.3 throws `Invalid locale "ht"` and `Invalid locale "yi"` for `DateFormat`. ARB `DateTime` placeholders with `format` therefore crash in those two languages.
   Hence String placeholders and `CurbFormat` (section 1).
4. Material, Widgets and Cupertino delegates do not support ht and yi. With the `FallbackDelegate` (ht to fr, yi to he) all 15 locales
   build a Scaffold with a TextField, `Directionality` is rtl for ar, ur, yi and ltr for the rest, and Material strings localise (OK button in Chinese, Hebrew, etc.).
5. `lookupAppLocalizations(Locale)` works with no context for ht, yi, en_XS and `Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant')`.
6. `intl` NumberFormat gives Bengali digits for bn and Latin digits for ar and ur; the policy forces Latin digits everywhere.
7. check_arb.py catches: missing and extra keys, empty values, mismatched placeholders, missing plural `other`, missing plural categories (ru, ar), non-Western digits, missing
   do-not-translate tokens, broken ICU, RTL without a layout test (negative cases run against deliberately corrupted ARB files).

## 10. Risks and open questions

1. **Volume.** The inventory finds about 800 unique strings (many are enum labels and notification variants). 13 languages is about 10,000 translated
   values. Phase 2 will translate in priority order (safety-critical and core flow first). The checker requires every key in every locale, so a language only
   lands when complete; if time runs short the plan is to ship fewer languages complete rather than many partial.
2. **Machine translation quality**, especially yi, ht, ur, bn and the legal phrases. Mitigation: glossary, English-governs note, REVIEW_STATUS, no "official" claims.
3. **Yiddish on Android.** Java and Android historically map `yi` to the old code `ji`; a `values-yi` folder may not match on some versions. Plan: ship both
   `values-yi` and `values-ji` for the few native strings. Unverified (no device).
4. **resourceConfigurations qualifier syntax** for `b+zh+Hans` is believed to work in aapt2 but has not been proven here (no APK builds allowed). Fallback is `zh-rCN` and `zh-rTW`.
5. **Web preview fonts.** Flutter web (CanvasKit) fetches missing glyph fonts from fonts.gstatic.com, a host the privacy contract and the hosts gate forbid.
   Plan: `CurbLocale.webSafe` limits the web preview picker to Latin-script languages (en, es, fr, it, pl, ht) unless the lead documents an exception in tools/audit/host_exceptions.txt.
6. **Alarm text is frozen at schedule time**, so after a language change pending alarms are re-planned. If re-planning fails the old alarms stay in the old language (safe, still correct).
7. **Static `CurbL10n`** is a global read by the rule engine's text; verdict independence is covered by a test, but it is a deliberate impurity of text only.
8. **Data-derived text** is not translated: holiday names from the ASP calendar are translated labels, but violation descriptions read from NYC Open Data, OCR output, street
   names, the summons text and 311 request fields stay as the city wrote them.
9. **Settings hub timing.** Team S is still editing `settings_screen.dart`, `app_settings.dart` and many widgets. No Phase 2 edit starts before S reports finished (board).
10. **Per-app language on Android 13+.** `localeConfig` adds a second place to change language. The app reads its own setting as the source; if the user changes the
    system per-app language, `CurbL10n` follows it only when `langOverride` is 'device'. Documented in the picker help text.
