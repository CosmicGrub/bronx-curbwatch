// ignore_for_file: curly_braces_in_flow_control_structures
import 'dart:convert';
import '../l10n/curb_l10n.dart';

/// Typed, versioned user settings. Everything here changes only INPUTS (lead times, walking speed, vehicle length) or
/// PRESENTATION (theme, units, text). The rule engine never reads this file: settings cannot change a legal outcome.
///
/// Every field has a default that reproduces the app's behaviour before settings existed, so nothing changes until the
/// user opts in. Values are validated and clamped on every read, so a corrupt row can never crash the app.

/// Bumped when a stored key changes meaning. Unknown keys are ignored, missing keys take their default.
const int kSettingsSchemaVersion = 1;

/// Namespace for the rows in the existing `settings` table (`s1.<field>`), so it can never collide with older keys.
const String kSettingsKeyPrefix = 's1.';

/// Language tags the app can be set to (the locale registry in core/l10n must list exactly these; a test enforces it).
const List<String> kLangTags = [
  'en-XS',
  'es',
  'zh-Hans',
  'zh-Hant',
  'fr',
  'ru',
  'ko',
  'ar',
  'pl',
  'it',
  'ur',
  'bn',
  'ht',
  'yi'
];

enum SettingsSection {
  parking,
  vehicle,
  map,
  accessibility,
  notifications,
  automation,
  data,
  privacy,
  diagnostics,
  about;

  String get title => switch (this) {
        parking => CurbL10n.t.settingsSectionParking,
        vehicle => CurbL10n.t.settingsSectionVehicle,
        map => CurbL10n.t.settingsSectionMap,
        accessibility => CurbL10n.t.settingsSectionAccessibility,
        notifications => CurbL10n.t.settingsSectionNotifications,
        automation => CurbL10n.t.settingsSectionAutomation,
        data => CurbL10n.t.settingsSectionData,
        privacy => CurbL10n.t.settingsSectionPrivacy,
        diagnostics => CurbL10n.t.settingsSectionDiagnostics,
        about => CurbL10n.t.settingsSectionAbout,
      };

  /// One-line summary under the section name in the settings hub.
  String get blurb => switch (this) {
        parking => CurbL10n.t.settingsBlurbParking,
        vehicle => CurbL10n.t.settingsBlurbVehicle,
        map => CurbL10n.t.settingsBlurbMap,
        accessibility => CurbL10n.t.settingsBlurbAccessibility,
        notifications => CurbL10n.t.settingsBlurbNotifications,
        automation => CurbL10n.t.settingsBlurbAutomation,
        data => CurbL10n.t.settingsBlurbData,
        privacy => CurbL10n.t.settingsBlurbPrivacy,
        diagnostics => CurbL10n.t.settingsBlurbDiagnostics,
        about => CurbL10n.t.settingsBlurbAbout,
      };
}

enum WalkSpeed {
  slow('Slow', 60),
  normal('Normal', 80),
  fast('Fast', 100);

  const WalkSpeed(this.label, this.metersPerMinute);
  final String label;

  /// Feeds `WalkEstimate.fromStraightLineM(..., metersPerMinute:)`. `normal` is the long-standing 80 m/min.
  final double metersPerMinute;
}

/// How close to a station or stop a curb must be for the Transit button to keep it (straight line, from the pack's `feeder_m`).
enum TransitRadius {
  m400('400 m', 400),
  m600('600 m', 600),
  m800('800 m', 800),
  m1200('1.2 km', 1200);

  const TransitRadius(this.label, this.meters);
  final String label;
  final double meters;
}

enum MapDensity {
  standard('Standard'),
  minimal('Minimal'),
  detailed('Detailed');

  const MapDensity(this.label);
  final String label;

  /// Radius of a curb dot on the map, in logical pixels (standard is the long-standing 9).
  double get dotRadius =>
      switch (this) { standard => 9, minimal => 7, detailed => 11 };

  /// How many nearby curbs are drawn (the nearest first). The verdict list and rule evaluation are unaffected.
  int get maxDots =>
      switch (this) { standard => 40, minimal => 20, detailed => 40 };
}

enum AppThemeMode {
  /// Dark from sunset to sunrise and light by day, computed on the phone from the date (no location needed).
  auto('Day and night (sunset to sunrise)'),
  system('Match phone'),
  light('Light'),
  dark('Dark');

  const AppThemeMode(this.label);
  final String label;
}

enum UnitSystem {
  /// The long-standing display: curb and vehicle lengths in feet, walking distances in metres.
  standard('Feet for length, metres for distance'),
  imperial('Feet and miles everywhere'),
  metric('Metres everywhere');

  const UnitSystem(this.label);
  final String label;
}

enum TimeFormat {
  h12('12-hour'),
  h24('24-hour');

  const TimeFormat(this.label);
  final String label;
}

/// How big the one-word answer is on the sheet and the pill. "Huge" is for glare, a dash mount or tired eyes.
enum AnswerSize {
  standard('Standard'),
  large('Large'),
  huge('Huge');

  const AnswerSize(this.label);
  final String label;

  /// Font size of the big word on the sheet (the pill uses roughly half).
  double get heroSp => switch (this) { standard => 38, large => 46, huge => 56 };
}

/// Which side the map buttons sit on, so the thumb of either hand reaches them.
enum ActionSide {
  right('Right'),
  left('Left');

  const ActionSide(this.label);
  final String label;
}

enum ListDensity {
  comfortable('Comfortable'),
  compact('Compact');

  const ListDensity(this.label);
  final String label;
}

/// Outcome of reading settings: the clamped value plus a plain description of anything that had to be repaired.
class SettingsParse {
  const SettingsParse(this.settings, this.problems, this.ignoredKeys);
  final AppSettings settings;

  /// One line per repaired value, e.g. `walkSpeed: not one of slow, normal, fast`. Never contains the raw value.
  final List<String> problems;

  /// Keys present in the input that this version does not know about.
  final List<String> ignoredKeys;
}

class AppSettings {
  const AppSettings({
    this.meterWarnLeadMin = 15,
    this.ticketReminders = true,
    this.hearingReminders = true,
    this.quietHoursEnabled = false,
    this.quietStartMin = 22 * 60,
    this.quietEndMin = 7 * 60,
    this.quietAppliesToCritical = false,
    this.quietAppliesToPrompts = false,
    this.defaultArrivalMin = 0,
    this.walkSpeed = WalkSpeed.normal,
    this.transitRadius = TransitRadius.m600,
    this.vehicleLengthOverrideFt,
    this.vehicleLabel = '',
    this.layerLikelihood = false,
    this.layerZones = false,
    this.layerClosures = false,
    this.layerMeters = false,
    this.layerGarages = false,
    this.kerbLines = false,
    this.shareDepartures = false,
    this.geotagPhotos = true,
    this.countSteps = false,
    this.stepsFromWatch = false,
    this.parkRecord = true,
    this.autoSide = true,
    this.findCarVoice = false,
    this.mapDensity = MapDensity.standard,
    this.units = UnitSystem.standard,
    this.timeFormat = TimeFormat.h12,
    this.listDensity = ListDensity.comfortable,
    this.answerPill = true,
    this.driveInCar = true,
    this.answerSize = AnswerSize.standard,
    this.actionSide = ActionSide.right,
    this.themeMode = AppThemeMode.dark,
    this.highContrast = false,
    this.colorBlindSafe = false,
    this.textScale,
    this.boldText = false,
    this.haptics = false,
    this.reduceMotion = false,
    this.speechRate = 0.5,
    this.langOverride = '',
  });

  // ---- parking and alerts / notifications ----
  /// Minutes before a paid meter runs out for the first meter reminder (the 5-minute one is unchanged).
  final int meterWarnLeadMin;
  final bool ticketReminders;
  final bool hearingReminders;
  final bool quietHoursEnabled;

  /// Minutes after local midnight (NYC wall clock).
  final int quietStartMin;
  final int quietEndMin;

  /// Off by default: critical move-by and meter alerts always ring. Turning this on is an explicit opt-out.
  final bool quietAppliesToCritical;

  /// Off by default (prompts behave as before). When on, "Park here?" prompts are not shown while quiet hours are active.
  final bool quietAppliesToPrompts;
  final int defaultArrivalMin;
  final WalkSpeed walkSpeed;
  final TransitRadius transitRadius;

  // ---- vehicle ----
  /// Null = use the length in the locked vehicle profile.
  final double? vehicleLengthOverrideFt;
  final String vehicleLabel;

  // ---- map ----
  final bool layerLikelihood;
  final bool layerZones;
  final bool layerClosures;
  final bool layerMeters;
  final bool layerGarages;

  /// Map experience (v0.8.0, beta): colour the kerb itself with a line along each block instead of only a dot. Off by default until it has been checked on real phones.
  final bool kerbLines;

  /// Opt-in, default OFF. When on (and the build has a CurbWatch server), leaving a block sends an anonymous segment-id ping and
  /// inspecting a block asks the server for its recent reports. When off, the app makes neither request.
  final bool shareDepartures;

  /// Default ON. Photos taken with the camera inside the app record where they were taken, on the phone only (see PhotoGeotag).
  final bool geotagPhotos;

  /// Count steps from the phone's step sensor while the app is used (stored on the phone only). Off by default.
  final bool countSteps;

  /// Also read today's steps from Health Connect, where Samsung Health puts the watch's steps. Off by default.
  final bool stepsFromWatch;
  final bool parkRecord;
  final bool autoSide;
  final bool findCarVoice;
  final MapDensity mapDensity;
  final UnitSystem units;
  final TimeFormat timeFormat;
  final ListDensity listDensity;

  /// Show the nearest curb's answer above the map while no car is parked.
  final bool answerPill;

  /// Switch to the big driving layout by itself while Android Auto / CarPlay is connected. No extra GPS is used.
  final bool driveInCar;
  final AnswerSize answerSize;
  final ActionSide actionSide;

  // ---- accessibility ----
  /// Dark is the long-standing look, so it is the default; "Match phone" is opt-in.
  final AppThemeMode themeMode;
  final bool highContrast;
  final bool colorBlindSafe;

  /// Null = follow the phone's font size. Otherwise a fixed multiplier, clamped to [minTextScale]..[maxTextScale].
  final double? textScale;
  final bool boldText;
  final bool haptics;
  final bool reduceMotion;

  /// Text-to-speech rate (flutter_tts scale: 0.5 is the long-standing value).
  final double speechRate;

  /// App language. '' (default) = English, exactly as before translations existed. 'device' follows the phone. Otherwise one of
  /// [kLangTags] (es, zh-Hans, zh-Hant, ru, bn, ht, ko, ar, ur, fr, pl, yi, it, en-XS). Stored as row s1.langOverride.
  final String langOverride;

  // ---- limits (single source of truth for UI and clamping) ----
  static const int minMeterLead = 6, maxMeterLead = 60;
  static const List<int> arrivalChoices = [0, 30, 60];
  static const double minVehicleFt = 6, maxVehicleFt = 75;
  static const int maxLabelLength = 24;
  static const double minTextScale = 0.85, maxTextScale = 1.6;
  static const double minSpeechRate = 0.25, maxSpeechRate = 1.0;

  static const AppSettings defaults = AppSettings();

  /// The fields that belong to each hub section (used by per-section reset). Automation, data, privacy, diagnostics and
  /// about hold no [AppSettings] fields: their toggles live in the services that own them.
  static const Map<SettingsSection, List<String>> fieldsBySection = {
    SettingsSection.parking: [
      'meterWarnLeadMin',
      'defaultArrivalMin',
      'walkSpeed',
      'transitRadius',
      'autoSide'
    ],
    SettingsSection.vehicle: ['vehicleLengthOverrideFt', 'vehicleLabel'],
    SettingsSection.map: [
      'layerLikelihood',
      'layerZones',
      'layerClosures',
      'layerMeters',
      'layerGarages',
      'kerbLines',
      'mapDensity',
      'units',
      'timeFormat',
      'listDensity',
      'answerPill',
      'driveInCar',
      'answerSize',
      'actionSide',
      'langOverride'
    ],
    SettingsSection.privacy: ['shareDepartures', 'geotagPhotos', 'parkRecord', 'countSteps', 'stepsFromWatch'],
    SettingsSection.accessibility: [
      'themeMode',
      'highContrast',
      'colorBlindSafe',
      'textScale',
      'boldText',
      'haptics',
      'reduceMotion',
      'speechRate',
      'findCarVoice'
    ],
    SettingsSection.notifications: [
      'ticketReminders',
      'hearingReminders',
      'quietHoursEnabled',
      'quietStartMin',
      'quietEndMin',
      'quietAppliesToCritical',
      'quietAppliesToPrompts'
    ],
  };

  static List<String> get allFields =>
      [for (final l in fieldsBySection.values) ...l];

  AppSettings copyWith({
    int? meterWarnLeadMin,
    bool? ticketReminders,
    bool? hearingReminders,
    bool? quietHoursEnabled,
    int? quietStartMin,
    int? quietEndMin,
    bool? quietAppliesToCritical,
    bool? quietAppliesToPrompts,
    int? defaultArrivalMin,
    WalkSpeed? walkSpeed,
    TransitRadius? transitRadius,
    double? vehicleLengthOverrideFt,
    bool clearVehicleLength = false,
    String? vehicleLabel,
    bool? layerLikelihood,
    bool? layerZones,
    bool? layerClosures,
    bool? layerMeters,
    bool? layerGarages,
    bool? kerbLines,
    bool? shareDepartures,
    bool? geotagPhotos,
    bool? countSteps,
    bool? stepsFromWatch,
    bool? parkRecord,
    bool? autoSide,
    bool? findCarVoice,
    MapDensity? mapDensity,
    UnitSystem? units,
    TimeFormat? timeFormat,
    ListDensity? listDensity,
    bool? answerPill,
    bool? driveInCar,
    AnswerSize? answerSize,
    ActionSide? actionSide,
    AppThemeMode? themeMode,
    bool? highContrast,
    bool? colorBlindSafe,
    double? textScale,
    bool clearTextScale = false,
    bool? boldText,
    bool? haptics,
    bool? reduceMotion,
    double? speechRate,
    String? langOverride,
  }) =>
      AppSettings(
        meterWarnLeadMin: meterWarnLeadMin ?? this.meterWarnLeadMin,
        ticketReminders: ticketReminders ?? this.ticketReminders,
        hearingReminders: hearingReminders ?? this.hearingReminders,
        quietHoursEnabled: quietHoursEnabled ?? this.quietHoursEnabled,
        quietStartMin: quietStartMin ?? this.quietStartMin,
        quietEndMin: quietEndMin ?? this.quietEndMin,
        quietAppliesToCritical:
            quietAppliesToCritical ?? this.quietAppliesToCritical,
        quietAppliesToPrompts:
            quietAppliesToPrompts ?? this.quietAppliesToPrompts,
        defaultArrivalMin: defaultArrivalMin ?? this.defaultArrivalMin,
        walkSpeed: walkSpeed ?? this.walkSpeed,
        transitRadius: transitRadius ?? this.transitRadius,
        vehicleLengthOverrideFt: clearVehicleLength
            ? null
            : (vehicleLengthOverrideFt ?? this.vehicleLengthOverrideFt),
        vehicleLabel: vehicleLabel ?? this.vehicleLabel,
        layerLikelihood: layerLikelihood ?? this.layerLikelihood,
        layerZones: layerZones ?? this.layerZones,
        layerClosures: layerClosures ?? this.layerClosures,
        layerMeters: layerMeters ?? this.layerMeters,
        layerGarages: layerGarages ?? this.layerGarages,
        kerbLines: kerbLines ?? this.kerbLines,
        shareDepartures: shareDepartures ?? this.shareDepartures,
        geotagPhotos: geotagPhotos ?? this.geotagPhotos,
        countSteps: countSteps ?? this.countSteps,
        stepsFromWatch: stepsFromWatch ?? this.stepsFromWatch,
        parkRecord: parkRecord ?? this.parkRecord,
        autoSide: autoSide ?? this.autoSide,
        findCarVoice: findCarVoice ?? this.findCarVoice,
        mapDensity: mapDensity ?? this.mapDensity,
        units: units ?? this.units,
        timeFormat: timeFormat ?? this.timeFormat,
        listDensity: listDensity ?? this.listDensity,
        answerPill: answerPill ?? this.answerPill,
        driveInCar: driveInCar ?? this.driveInCar,
        answerSize: answerSize ?? this.answerSize,
        actionSide: actionSide ?? this.actionSide,
        themeMode: themeMode ?? this.themeMode,
        highContrast: highContrast ?? this.highContrast,
        colorBlindSafe: colorBlindSafe ?? this.colorBlindSafe,
        textScale: clearTextScale ? null : (textScale ?? this.textScale),
        boldText: boldText ?? this.boldText,
        haptics: haptics ?? this.haptics,
        reduceMotion: reduceMotion ?? this.reduceMotion,
        speechRate: speechRate ?? this.speechRate,
        langOverride: langOverride ?? this.langOverride,
      ).clamped();

  /// Returns a copy with every field forced into its valid range. Idempotent.
  AppSettings clamped() => AppSettings(
        meterWarnLeadMin: meterWarnLeadMin.clamp(minMeterLead, maxMeterLead),
        ticketReminders: ticketReminders,
        hearingReminders: hearingReminders,
        quietHoursEnabled: quietHoursEnabled,
        quietStartMin: quietStartMin.clamp(0, 1439),
        quietEndMin: quietEndMin.clamp(0, 1439),
        quietAppliesToCritical: quietAppliesToCritical,
        quietAppliesToPrompts: quietAppliesToPrompts,
        defaultArrivalMin:
            arrivalChoices.contains(defaultArrivalMin) ? defaultArrivalMin : 0,
        walkSpeed: walkSpeed,
        transitRadius: transitRadius,
        vehicleLengthOverrideFt:
            _clampOrNull(vehicleLengthOverrideFt, minVehicleFt, maxVehicleFt),
        vehicleLabel: sanitizeLabel(vehicleLabel),
        layerLikelihood: layerLikelihood,
        layerZones: layerZones,
        layerClosures: layerClosures,
        layerMeters: layerMeters,
        layerGarages: layerGarages,
        kerbLines: kerbLines,
        shareDepartures: shareDepartures,
        geotagPhotos: geotagPhotos,
        countSteps: countSteps,
        stepsFromWatch: stepsFromWatch,
        parkRecord: parkRecord,
        autoSide: autoSide,
        findCarVoice: findCarVoice,
        mapDensity: mapDensity,
        units: units,
        timeFormat: timeFormat,
        listDensity: listDensity,
        answerPill: answerPill,
        driveInCar: driveInCar,
        answerSize: answerSize,
        actionSide: actionSide,
        themeMode: themeMode,
        highContrast: highContrast,
        colorBlindSafe: colorBlindSafe,
        textScale: _clampOrNull(textScale, minTextScale, maxTextScale),
        boldText: boldText,
        haptics: haptics,
        reduceMotion: reduceMotion,
        speechRate:
            (_finite(speechRate, 0.5).clamp(minSpeechRate, maxSpeechRate) * 100)
                    .round() /
                100, // slider steps can drift by 1e-16
        langOverride: (langOverride == '' ||
                langOverride == 'device' ||
                kLangTags.contains(langOverride))
            ? langOverride
            : '',
      );

  static double? _clampOrNull(double? v, double lo, double hi) {
    if (v == null || v.isNaN || v.isInfinite) return null;
    return v.clamp(lo, hi).toDouble();
  }

  static double _finite(double v, double fallback) =>
      (v.isNaN || v.isInfinite) ? fallback : v;

  /// Letters, digits, spaces and `- . ' #` only, collapsed whitespace, at most [maxLabelLength] characters.
  static String sanitizeLabel(String s) {
    final cleaned = s
        .replaceAll(RegExp(r"[^A-Za-z0-9 \-.'#]"), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return cleaned.length > maxLabelLength
        ? cleaned.substring(0, maxLabelLength).trim()
        : cleaned;
  }

  /// Typed JSON values keyed by field name. Enums are written by name; nulls are kept so that "cleared" round-trips.
  Map<String, Object?> toJson() => {
        'meterWarnLeadMin': meterWarnLeadMin,
        'defaultArrivalMin': defaultArrivalMin,
        'walkSpeed': walkSpeed.name,
        'transitRadius': transitRadius.name,
        'vehicleLengthOverrideFt': vehicleLengthOverrideFt,
        'vehicleLabel': vehicleLabel,
        'layerLikelihood': layerLikelihood,
        'layerZones': layerZones,
        'layerClosures': layerClosures,
        'layerMeters': layerMeters,
        'layerGarages': layerGarages,
        'kerbLines': kerbLines,
        'shareDepartures': shareDepartures,
        'geotagPhotos': geotagPhotos,
        'countSteps': countSteps,
        'stepsFromWatch': stepsFromWatch,
        'parkRecord': parkRecord,
        'autoSide': autoSide,
        'findCarVoice': findCarVoice,
        'mapDensity': mapDensity.name,
        'units': units.name,
        'timeFormat': timeFormat.name,
        'listDensity': listDensity.name,
        'answerPill': answerPill,
        'driveInCar': driveInCar,
        'answerSize': answerSize.name,
        'actionSide': actionSide.name,
        'themeMode': themeMode.name,
        'highContrast': highContrast,
        'colorBlindSafe': colorBlindSafe,
        'textScale': textScale,
        'boldText': boldText,
        'haptics': haptics,
        'reduceMotion': reduceMotion,
        'speechRate': speechRate,
        'langOverride': langOverride,
        'ticketReminders': ticketReminders,
        'hearingReminders': hearingReminders,
        'quietHoursEnabled': quietHoursEnabled,
        'quietStartMin': quietStartMin,
        'quietEndMin': quietEndMin,
        'quietAppliesToCritical': quietAppliesToCritical,
        'quietAppliesToPrompts': quietAppliesToPrompts,
      };

  /// Lenient reader: unknown keys are ignored, missing keys take [base]'s value (default: the app defaults), values of
  /// the wrong type or outside their range fall back (ints and doubles are clamped) and are reported in `problems`.
  static SettingsParse parse(Map<String, Object?> raw,
      {AppSettings base = defaults}) {
    final problems = <String>[];
    final known = allFields.toSet();
    final ignored = [
      for (final k in raw.keys)
        if (!known.contains(k)) k
    ];

    bool b(String k, bool d) {
      if (!raw.containsKey(k)) return d;
      final v = raw[k];
      if (v is bool) return v;
      problems.add('$k: expected true or false');
      return d;
    }

    int i(String k, int d) {
      if (!raw.containsKey(k)) return d;
      final v = raw[k];
      if (v is num && v.isFinite) return v.round();
      problems.add('$k: expected a whole number');
      return d;
    }

    double? dOrNull(String k, double? d) {
      if (!raw.containsKey(k)) return d;
      final v = raw[k];
      if (v == null) return null;
      if (v is num && v.isFinite) return v.toDouble();
      problems.add('$k: expected a number');
      return d;
    }

    double dbl(String k, double d) => dOrNull(k, d) ?? d;

    T e<T extends Enum>(String k, List<T> values, T d) {
      if (!raw.containsKey(k)) return d;
      final v = raw[k];
      for (final x in values) {
        if (x.name == v) return x;
      }
      problems.add('$k: not one of ${values.map((x) => x.name).join(', ')}');
      return d;
    }

    String s(String k, String d) {
      if (!raw.containsKey(k)) return d;
      final v = raw[k];
      if (v is String) return v;
      problems.add('$k: expected text');
      return d;
    }

    final parsed = AppSettings(
      meterWarnLeadMin: i('meterWarnLeadMin', base.meterWarnLeadMin),
      ticketReminders: b('ticketReminders', base.ticketReminders),
      hearingReminders: b('hearingReminders', base.hearingReminders),
      quietHoursEnabled: b('quietHoursEnabled', base.quietHoursEnabled),
      quietStartMin: i('quietStartMin', base.quietStartMin),
      quietEndMin: i('quietEndMin', base.quietEndMin),
      quietAppliesToCritical:
          b('quietAppliesToCritical', base.quietAppliesToCritical),
      quietAppliesToPrompts:
          b('quietAppliesToPrompts', base.quietAppliesToPrompts),
      defaultArrivalMin: i('defaultArrivalMin', base.defaultArrivalMin),
      walkSpeed: e('walkSpeed', WalkSpeed.values, base.walkSpeed),
      transitRadius:
          e('transitRadius', TransitRadius.values, base.transitRadius),
      vehicleLengthOverrideFt:
          dOrNull('vehicleLengthOverrideFt', base.vehicleLengthOverrideFt),
      vehicleLabel: s('vehicleLabel', base.vehicleLabel),
      layerLikelihood: b('layerLikelihood', base.layerLikelihood),
      layerZones: b('layerZones', base.layerZones),
      layerClosures: b('layerClosures', base.layerClosures),
      layerMeters: b('layerMeters', base.layerMeters),
      layerGarages: b('layerGarages', base.layerGarages),
      kerbLines: b('kerbLines', base.kerbLines),
      shareDepartures: b('shareDepartures', base.shareDepartures),
      geotagPhotos: b('geotagPhotos', base.geotagPhotos),
      countSteps: b('countSteps', base.countSteps),
      stepsFromWatch: b('stepsFromWatch', base.stepsFromWatch),
      parkRecord: b('parkRecord', base.parkRecord),
      autoSide: b('autoSide', base.autoSide),
      findCarVoice: b('findCarVoice', base.findCarVoice),
      mapDensity: e('mapDensity', MapDensity.values, base.mapDensity),
      units: e('units', UnitSystem.values, base.units),
      timeFormat: e('timeFormat', TimeFormat.values, base.timeFormat),
      listDensity: e('listDensity', ListDensity.values, base.listDensity),
      answerPill: b('answerPill', base.answerPill),
      driveInCar: b('driveInCar', base.driveInCar),
      answerSize: e('answerSize', AnswerSize.values, base.answerSize),
      actionSide: e('actionSide', ActionSide.values, base.actionSide),
      themeMode: e('themeMode', AppThemeMode.values, base.themeMode),
      highContrast: b('highContrast', base.highContrast),
      colorBlindSafe: b('colorBlindSafe', base.colorBlindSafe),
      textScale: dOrNull('textScale', base.textScale),
      boldText: b('boldText', base.boldText),
      haptics: b('haptics', base.haptics),
      reduceMotion: b('reduceMotion', base.reduceMotion),
      speechRate: dbl('speechRate', base.speechRate),
      langOverride: s('langOverride', base.langOverride),
    );
    final clamped = parsed.clamped();
    // Report values that were valid JSON of the right type but outside their range, so import can say so.
    void range(String k, Object? before, Object? after) {
      if (raw.containsKey(k) &&
          before != after &&
          !problems.any((p) => p.startsWith('$k:')))
        problems.add('$k: out of range, adjusted');
    }

    range(
        'meterWarnLeadMin', parsed.meterWarnLeadMin, clamped.meterWarnLeadMin);
    range('quietStartMin', parsed.quietStartMin, clamped.quietStartMin);
    range('quietEndMin', parsed.quietEndMin, clamped.quietEndMin);
    range('defaultArrivalMin', parsed.defaultArrivalMin,
        clamped.defaultArrivalMin);
    range('vehicleLengthOverrideFt', parsed.vehicleLengthOverrideFt,
        clamped.vehicleLengthOverrideFt);
    range('textScale', parsed.textScale, clamped.textScale);
    range('speechRate', parsed.speechRate, clamped.speechRate);
    range('vehicleLabel', parsed.vehicleLabel, clamped.vehicleLabel);
    range('langOverride', parsed.langOverride, clamped.langOverride);
    return SettingsParse(clamped, problems, ignored);
  }

  /// Names of the fields whose values differ from [other].
  Set<String> changedFrom(AppSettings other) {
    final a = toJson(), b = other.toJson();
    return {
      for (final k in a.keys)
        if (a[k] != b[k]) k
    };
  }

  /// Copy with just the [fields] taken from [defaults].
  AppSettings resetFields(Iterable<String> fields) {
    final cur = Map<String, Object?>.from(toJson());
    final d = defaults.toJson();
    for (final f in fields) {
      if (d.containsKey(f)) cur[f] = d[f];
    }
    return parse(cur).settings;
  }

  @override
  bool operator ==(Object other) =>
      other is AppSettings &&
      jsonEncode(other.toJson()) == jsonEncode(toJson());
  @override
  int get hashCode => jsonEncode(toJson()).hashCode;

  // ---- derived values used by the app ----
  double get walkMetersPerMinute => walkSpeed.metersPerMinute;
}
