// ignore_for_file: deprecated_member_use, curly_braces_in_flow_control_structures
import 'network_ledger_screen.dart';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:sqflite/sqflite.dart' show getDatabasesPath;

import '../../core/diagnostics/crash_log.dart';
import '../../core/fieldtest/field_test_store.dart';
import 'field_test_live.dart';
import 'field_test_screen.dart';
import '../../core/session/session_controller.dart';
import '../../core/settings/app_settings.dart';
import '../../core/settings/display_format.dart';
import '../../core/settings/storage_usage.dart';
import '../../core/theme/app_theme.dart';
import '../onboarding/map_guide.dart';
import '../onboarding/profile_lock_sheet.dart';
import 'automation_settings_section.dart';
import 'privacy_section.dart';
import 'settings_widgets.dart';
import '../../core/l10n/curb_l10n.dart';
import 'language_picker.dart';
import 'whats_new_screen.dart';

/// App version shown in About. `test/settings/about_version_test.dart` fails if it drifts from pubspec.yaml.
const String kAppVersionName = '0.11.0';
const String kAppBuildNumber = '15';

const Map<SettingsSection, IconData> kSectionIcons = {
  SettingsSection.parking: Icons.local_parking,
  SettingsSection.vehicle: Icons.directions_car_outlined,
  SettingsSection.map: Icons.map_outlined,
  SettingsSection.accessibility: Icons.accessibility_new,
  SettingsSection.notifications: Icons.notifications_outlined,
  SettingsSection.automation: Icons.auto_mode,
  SettingsSection.data: Icons.storage_outlined,
  SettingsSection.privacy: Icons.privacy_tip_outlined,
  SettingsSection.diagnostics: Icons.bug_report_outlined,
  SettingsSection.about: Icons.info_outline,
};

/// One searchable block in the hub.
class SettingEntry {
  const SettingEntry(
      {required this.id,
      required this.section,
      required this.title,
      required this.description,
      required this.builder,
      this.keywords = const []});
  final String id;
  final SettingsSection section;
  final String title;
  final String description;
  final List<String> keywords;
  final Widget Function(BuildContext context) builder;

  /// Every word must appear in the title, description, keywords or section name (case-insensitive).
  bool matches(String query) {
    final words =
        foldForSearch(query).split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    final hay = foldForSearch(
        '$title $description ${keywords.join(' ')} ${section.title}');
    return words.every(hay.contains);
  }
}

/// Everything the entries need, injectable so widget tests never touch plugins.
class HubEnv {
  HubEnv({
    required this.c,
    this.storageProbe,
    this.cacheDir,
    this.privacySection,
    this.clipboardRead,
    this.clipboardWrite,
    this.shareText,
    this.notice,
  });
  final SessionController c;
  final Future<StorageReport> Function()? storageProbe;
  final Future<Directory> Function()? cacheDir;
  final Widget Function(SessionController c)? privacySection;
  final Future<String?> Function()? clipboardRead;
  final Future<void> Function(String text)? clipboardWrite;
  final Future<void> Function(String json)? shareText;

  /// Shows a short message (the hub wires this to a SnackBar / live region).
  final void Function(String message)? notice;

  AppSettings get v => c.settings.value;
  void say(String m) => notice?.call(m);
  Future<void> set(AppSettings Function(AppSettings) f) => c.settings.update(f);
}

String _hhmm(int minutes) =>
    DisplayFormat.clock(DateTime.utc(2000, 1, 1, minutes ~/ 60, minutes % 60));

/// Resets the toggles that live in services rather than in [AppSettings] (so "Reset section" is honest).
Future<void> resetServiceSettings(
    SessionController c, SettingsSection s) async {
  switch (s) {
    case SettingsSection.parking:
      await c.setAlertLeads(lead: 60, finalLead: 15);
    case SettingsSection.map:
      await c.setDrivingMode(false);
    case SettingsSection.accessibility:
      await c.setVoiceEnabled(false);
    case SettingsSection.automation:
      await c.automation.setMotionEnabled(false);
      await c.automation.setPlateWatchEnabled(false);
      await c.automation.setMinStopMinutes(2);
    case SettingsSection.privacy:
      await c.automation.setPlateWatchEnabled(false); // watching needs consent
      await c.setPlateLookupConsent(false);
    case SettingsSection.vehicle:
    case SettingsSection.notifications:
    case SettingsSection.data:
    case SettingsSection.diagnostics:
    case SettingsSection.about:
      break;
  }
}

List<SettingEntry> buildSettingEntries(HubEnv env) {
  final c = env.c;
  const d = AppSettings.defaults;
  SettingEntry e(String id, SettingsSection s, String title, String desc,
          Widget Function(BuildContext) b, [List<String> kw = const []]) =>
      SettingEntry(
          id: id,
          section: s,
          title: title,
          description: desc,
          builder: b,
          keywords: kw);

  ChoiceSetting<T> choice<T>(String title, String desc, List<(T, String)> opts,
          T value, T def, AppSettings Function(AppSettings, T) apply) =>
      ChoiceSetting<T>(
          title: title,
          description: desc,
          options: opts,
          value: value,
          defaultValue: def,
          onChanged: (x) => env.set((s) => apply(s, x)));

  SwitchSetting sw(String title, String desc, bool value, bool def,
          AppSettings Function(AppSettings, bool) apply) =>
      SwitchSetting(
          title: title,
          description: desc,
          value: value,
          defaultValue: def,
          onChanged: (x) => env.set((s) => apply(s, x)),
          onReset: () => env.set((s) => apply(s, def)));

  return [
    // ---------------- Parking and alerts ----------------
    e(
        'alert.first',
        SettingsSection.parking,
        'First "move soon" alert',
        'How long before a restriction starts you get the first reminder.',
        (_) => ChoiceSetting<int>(
              title: 'First "move soon" alert',
              description:
                  'How long before a restriction starts you get the first reminder.',
              options: const [(30, '30 min'), (60, '1 h'), (120, '2 h')],
              value: c.alertLeadMin,
              defaultValue: 60,
              onChanged: (m) => c.setAlertLeads(lead: m),
            ),
        ['street cleaning', 'asp', 'lead time', 'reminder']),
    e(
        'alert.final',
        SettingsSection.parking,
        'Last-chance alert',
        'The final warning before a restriction starts.',
        (_) => ChoiceSetting<int>(
              title: 'Last-chance alert',
              description: 'The final warning before a restriction starts.',
              options: const [(5, '5 min'), (10, '10 min'), (15, '15 min')],
              value: c.alertFinalMin,
              defaultValue: 15,
              onChanged: (m) => c.setAlertLeads(finalLead: m),
            ),
        ['lead time', 'reminder', 'move']),
    e(
        'alert.meter',
        SettingsSection.parking,
        'Meter expiry reminder',
        'How long before a paid meter runs out you are reminded to re-pay or move. A 5-minute warning always follows.',
        (_) => ChoiceSetting<int>(
              title: 'Meter expiry reminder',
              description:
                  'How long before a paid meter runs out you are reminded to re-pay or move. A 5-minute warning always follows.',
              options: const [(10, '10 min'), (15, '15 min'), (30, '30 min')],
              value: env.v.meterWarnLeadMin,
              defaultValue: d.meterWarnLeadMin,
              onChanged: (m) => env.set((s) => s.copyWith(meterWarnLeadMin: m)),
            ),
        ['parknyc', 'receipt', 'lead time']),
    e(
        'arrival.default',
        SettingsSection.parking,
        'Default arrival time',
        'The arrival chip the map starts on when you search for parking near a destination.',
        (_) => choice<int>('Default arrival time', 'The arrival chip the map starts on when you search for parking near a destination.', const [(0, 'Now'), (30, '+30 min'), (60, '+1 h')], env.v.defaultArrivalMin, d.defaultArrivalMin, (s, x) => s.copyWith(defaultArrivalMin: x)),
        ['destination', 'search', 'chip']),
    // The walking-speed setting is a walking reference: it is not offered while the app is in the on-wheels experience.
    if (c.experience.walkingAllowed)
      e(
        'walk.speed',
        SettingsSection.parking,
        'Walking speed',
        'Used for "about N min walk" estimates. Slow 60, normal 80, fast 100 metres per minute.',
        (_) => choice<WalkSpeed>('Walking speed', 'Used for "about N min walk" estimates. Slow 60, normal 80, fast 100 metres per minute.', [for (final w in WalkSpeed.values) (w, w.label)], env.v.walkSpeed, d.walkSpeed, (s, x) => s.copyWith(walkSpeed: x)),
        ['walk', 'distance', 'pace']),
    e(
        'transit.radius',
        SettingsSection.parking,
        'Transit button distance',
        'How close to a station or stop a curb must be for the Transit button to keep it (straight-line distance). Default 600 m; it was 800 m before 0.11.0.',
        (_) => choice<TransitRadius>('Transit button distance', 'How close to a station or stop a curb must be for the Transit button to keep it (straight-line distance).', [for (final r in TransitRadius.values) (r, r.label)], env.v.transitRadius, d.transitRadius, (s, x) => s.copyWith(transitRadius: x)),
        ['transit', 'subway', 'station', 'radius', 'park and ride']),

    // ---------------- Vehicle ----------------
    e(
        'vehicle.profile',
        SettingsSection.vehicle,
        'Locked vehicle profile',
        'Your vehicle class, plate and permit. Changing it re-locks the rules the app applies.',
        (ctx) => ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.lock_outline),
              title: Text(c.profile.payByPlate),
              subtitle: Text(
                  '${c.profile.vehicleClass.label}, ${DisplayFormat.length(c.profile.lengthFeet)}${c.profileLocked ? ', locked' : ', not locked'}'),
              trailing: const Icon(Icons.chevron_right),
              minVerticalPadding: 12,
              onTap: () => showProfileLockSheet(ctx, c),
            ),
        ['plate', 'permit', 'class', 'truck']),
    e(
        'vehicle.length',
        SettingsSection.vehicle,
        'Vehicle length for curb fit',
        'Overrides the length used to check whether a curb is long enough (for example with a roof box or trailer hitch). Your locked profile is not changed. Leave empty to use the profile length.',
        (_) => _VehicleLengthSetting(env: env),
        ['fit', 'curb length', 'trailer', 'size']),
    e(
        'vehicle.label',
        SettingsSection.vehicle,
        'Vehicle nickname',
        'A short label shown on the map header, for example "Blue Civic". Stays on this phone; never use a plate here.',
        (_) => _VehicleLabelSetting(env: env),
        ['name', 'label', 'car']),

    // ---------------- Map and display ----------------
    e(
        'help.guide',
        SettingsSection.map,
        'How the buttons work',
        'A short tour of every button and icon on the map: where it is, what it does and what you should see.',
        (ctx) => ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.help_outline),
              title: const Text('How the buttons work'),
              subtitle:
                  const Text('A tour of every button and icon on the map.'),
              trailing: const Icon(Icons.chevron_right),
              minVerticalPadding: 12,
              onTap: () => showMapGuide(ctx),
            ),
        [
          'help',
          'tour',
          'onboarding',
          'buttons',
          'guide',
          'icons',
          'tutorial'
        ]),
    e(
        'map.driving',
        SettingsSection.map,
        'Driving mode',
        'Larger text and controls on the map HUD.',
        (_) => SwitchSetting(
            title: 'Driving mode',
            description: 'Larger text and controls on the map HUD.',
            value: c.drivingMode,
            defaultValue: false,
            onChanged: c.setDrivingMode,
            onReset: () => c.setDrivingMode(false)),
        ['large', 'hud']),
    e(
        'map.layers',
        SettingsSection.map,
        'Layers shown when the map opens',
        'Pick which extra layers are on at startup. Layers add dots or outlines only; they never change a verdict.',
        (ctx) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Layers shown when the map opens',
                  style: Theme.of(ctx).textTheme.titleSmall),
              Text(
                  'Pick which extra layers are on at startup. Layers add dots or outlines only; they never change a verdict.',
                  style: Theme.of(ctx).textTheme.bodySmall),
              sw(
                  'Spot-likelihood ring',
                  'Colours each curb dot with an estimate of how easy a spot is at your arrival time.',
                  env.v.layerLikelihood,
                  d.layerLikelihood,
                  (s, x) => s.copyWith(layerLikelihood: x)),
              sw(
                  'Special zones and bus lanes',
                  'Names the stadium and industrial zones and marks bus lanes (camera-enforced) where the data has them. Tap a zone for what it means.',
                  env.v.layerZones,
                  d.layerZones,
                  (s, x) => s.copyWith(layerZones: x)),
              sw(
                  'Street-work closures (marked !)',
                  'Dots for active street-work closures from NYC Open Data.',
                  env.v.layerClosures,
                  d.layerClosures,
                  (s, x) => s.copyWith(layerClosures: x)),
              sw(
                  'Paid meters (marked M)',
                  'Dots for paid meter zones near the map centre.',
                  env.v.layerMeters,
                  d.layerMeters,
                  (s, x) => s.copyWith(layerMeters: x)),
              sw(
                  'Garages (marked P)',
                  'Dots for nearby garages.',
                  env.v.layerGarages,
                  d.layerGarages,
                  (s, x) => s.copyWith(layerGarages: x)),
            ]),
        [
          'likelihood',
          'ace',
          'zones',
          'closures',
          'meters',
          'garages',
          'startup'
        ]),
    e(
        'map.density',
        SettingsSection.map,
        'Map detail',
        'Minimal draws fewer, smaller curb dots; Detailed draws larger ones.',
        (_) => choice<MapDensity>(
            'Map detail',
            'Minimal draws fewer, smaller curb dots; Detailed draws larger ones.',
            [for (final m in MapDensity.values) (m, m.label)],
            env.v.mapDensity,
            d.mapDensity,
            (s, x) => s.copyWith(mapDensity: x)),
        ['density', 'dots', 'clutter']),
    e(
        'map.kerb',
        SettingsSection.map,
        'Kerb lines (beta)',
        'Draws a coloured line along each block\'s kerb, plus a steady ring on your parked car. Dots stay as the tap targets. Never changes a verdict.',
        (_) => sw('Kerb lines (beta)', 'Draws a coloured line along each block\'s kerb, plus a steady ring on your parked car. Off by default until checked on more phones. Never changes a verdict.', env.v.kerbLines, d.kerbLines, (s, x) => s.copyWith(kerbLines: x)),
        ['kerb', 'curb', 'line', 'lines', 'pulse', 'map experience', 'beta']),
    e('map.language', SettingsSection.map, CurbL10n.t.languageTitle,
        CurbL10n.t.languageDescription, (_) => LanguagePicker(controller: c), [
      'language',
      'idioma',
      'english',
      'spanish',
      'translation',
      'translate'
    ]),
    e(
        'map.units',
        SettingsSection.map,
        'Units',
        'How curb lengths and distances are shown. Only the display changes, never the rules.',
        (_) => choice<UnitSystem>('Units', 'How curb lengths and distances are shown. Only the display changes, never the rules.', [for (final u in UnitSystem.values) (u, u.label)], env.v.units, d.units, (s, x) => s.copyWith(units: x)),
        ['feet', 'metres', 'meters', 'miles', 'distance', 'length']),
    e(
        'map.time',
        SettingsSection.map,
        'Time format',
        'Clock times in the app and in alerts.',
        (_) => choice<TimeFormat>(
            'Time format',
            'Clock times in the app and in alerts.',
            [for (final t in TimeFormat.values) (t, t.label)],
            env.v.timeFormat,
            d.timeFormat,
            (s, x) => s.copyWith(timeFormat: x)),
        ['clock', '12', '24', 'am', 'pm']),
    e(
        'map.list',
        SettingsSection.map,
        'List density',
        'Compact fits more rows on screen; Comfortable gives more space.',
        (_) => choice<ListDensity>(
            'List density',
            'Compact fits more rows on screen; Comfortable gives more space.',
            [for (final l in ListDensity.values) (l, l.label)],
            env.v.listDensity,
            d.listDensity,
            (s, x) => s.copyWith(listDensity: x)),
        ['compact', 'comfortable', 'rows', 'spacing']),
    e(
        'map.answer_pill',
        SettingsSection.map,
        'Answer pill',
        'Shows the nearest curb\'s answer above the map when no car is parked.',
        (_) => sw('Answer pill', 'Shows the nearest curb\'s answer above the map when no car is parked. Tap it for the full sheet. Never changes a verdict.', env.v.answerPill, d.answerPill, (s, x) => s.copyWith(answerPill: x)),
        ['pill', 'answer', 'nearest', 'banner']),
    e(
        'map.auto_driving',
        SettingsSection.map,
        'Driving layout in the car',
        'Use the big driving layout automatically while Android Auto or CarPlay is connected.',
        (_) => sw('Driving layout in the car', 'Use the big driving layout automatically while Android Auto or CarPlay is connected. Uses no extra GPS. The manual Driving mode switch still works on its own.', env.v.driveInCar, d.driveInCar, (s, x) => s.copyWith(driveInCar: x)),
        ['driving', 'car', 'auto', 'android auto', 'carplay', 'big']),
    e(
        'map.answer_size',
        SettingsSection.map,
        'Answer size',
        'How big the Yes / No word is on the sheet.',
        (_) => choice<AnswerSize>(
            'Answer size',
            'How big the Yes / No word is on the sheet. Huge helps in glare or on a dash mount.',
            [for (final l in AnswerSize.values) (l, l.label)],
            env.v.answerSize,
            d.answerSize,
            (s, x) => s.copyWith(answerSize: x)),
        ['big', 'large', 'huge', 'font', 'word', 'glare']),
    e(
        'map.action_side',
        SettingsSection.map,
        'Map buttons side',
        'Put the map buttons where your thumb reaches.',
        (_) => choice<ActionSide>(
            'Map buttons side',
            'Put the map buttons where your thumb reaches. Left suits left-handed use and wide phones held in the left hand.',
            [for (final l in ActionSide.values) (l, l.label)],
            env.v.actionSide,
            d.actionSide,
            (s, x) => s.copyWith(actionSide: x)),
        ['left', 'right', 'hand', 'thumb', 'buttons', 'one hand']),

    // ---------------- Accessibility ----------------
    e(
        'a11y.theme',
        SettingsSection.accessibility,
        'Theme',
        'Dark is the original look. "Day and night" is light by day and dark from sunset to sunrise (also switches the map). "Match phone" follows your phone setting.',
        (_) => choice<AppThemeMode>('Theme', 'Dark is the original look. "Day and night" is light by day and dark from sunset to sunrise (also switches the map). "Match phone" follows your phone setting.', [for (final t in AppThemeMode.values) (t, t.label)], env.v.themeMode, d.themeMode, (s, x) => s.copyWith(themeMode: x)),
        ['dark', 'light', 'night']),
    e(
        'a11y.contrast',
        SettingsSection.accessibility,
        'High contrast',
        'Stronger text colours, black or white surfaces and visible outlines.',
        (_) => sw(
            'High contrast',
            'Stronger text colours, black or white surfaces and visible outlines.',
            env.v.highContrast,
            d.highContrast,
            (s, x) => s.copyWith(highContrast: x)),
        ['contrast', 'vision']),
    e(
        'a11y.cvd',
        SettingsSection.accessibility,
        'Colour-blind-safe colours',
        'Verdict colours become blue, yellow and orange. Icons and words always accompany the colour.',
        (_) => sw('Colour-blind-safe colours', 'Verdict colours become blue, yellow and orange. Icons and words always accompany the colour.', env.v.colorBlindSafe, d.colorBlindSafe, (s, x) => s.copyWith(colorBlindSafe: x)),
        ['color', 'colour', 'blind', 'deuteranopia', 'protanopia', 'palette']),
    e(
        'a11y.text',
        SettingsSection.accessibility,
        'Text size',
        'Follow your phone\'s font size, or set your own from 0.85x to 1.6x.',
        (_) => _TextScaleSetting(env: env),
        ['font', 'size', 'scale', 'large']),
    e(
        'a11y.bold',
        SettingsSection.accessibility,
        'Bold text',
        'Makes all text heavier for easier reading.',
        (_) => sw('Bold text', 'Makes all text heavier for easier reading.',
            env.v.boldText, d.boldText, (s, x) => s.copyWith(boldText: x)),
        ['font', 'weight']),
    e(
        'a11y.findcarvoice',
        SettingsSection.accessibility,
        'Speak directions to the car',
        'While the Guide-me-to-the-car screen is open, say the distance and direction out loud when it changes (for example "Car about 40 metres ahead, slightly left"). The screen also announces changes to screen readers either way. Uses the speech rate above; nothing is sent anywhere.',
        (_) => sw('Speak directions to the car', 'Say the distance and direction out loud on the Guide-me-to-the-car screen.', env.v.findCarVoice, d.findCarVoice, (s, x) => s.copyWith(findCarVoice: x)),
        ['voice', 'speak', 'tts', 'walk back', 'compass']),
    e(
        'a11y.haptics',
        SettingsSection.accessibility,
        'Haptic feedback',
        'A short vibration when you park, end a session or flip sides.',
        (_) => sw(
            'Haptic feedback',
            'A short vibration when you park, end a session or flip sides.',
            env.v.haptics,
            d.haptics,
            (s, x) => s.copyWith(haptics: x)),
        ['vibration', 'buzz']),
    e(
        'a11y.motion',
        SettingsSection.accessibility,
        'Reduce motion',
        'Jump the map instead of animating it, and turn off other animations.',
        (_) => sw(
            'Reduce motion',
            'Jump the map instead of animating it, and turn off other animations.',
            env.v.reduceMotion,
            d.reduceMotion,
            (s, x) => s.copyWith(reduceMotion: x)),
        ['animation', 'vestibular']),
    e(
        'a11y.voice',
        SettingsSection.accessibility,
        'Voice readout',
        'Speak the verdict when you park.',
        (_) => SwitchSetting(
            title: 'Voice readout',
            description: 'Speak the verdict when you park.',
            value: c.voiceEnabled,
            defaultValue: false,
            onChanged: c.setVoiceEnabled,
            onReset: () => c.setVoiceEnabled(false)),
        ['speech', 'tts', 'talk', 'spoken']),
    e(
        'a11y.rate',
        SettingsSection.accessibility,
        'Voice speed',
        'How fast the voice readout speaks.',
        (_) => SliderSetting(
              title: 'Voice speed',
              description: 'How fast the voice readout speaks.',
              value: env.v.speechRate,
              min: AppSettings.minSpeechRate,
              max: AppSettings.maxSpeechRate,
              divisions: 15,
              format: (x) => '${(x / d.speechRate).toStringAsFixed(2)}x',
              onChanged: (x) => env.set((s) => s.copyWith(speechRate: x)),
              isDefault: env.v.speechRate == d.speechRate,
              onReset: () =>
                  env.set((s) => s.copyWith(speechRate: d.speechRate)),
            ),
        ['speech', 'tts', 'slow', 'fast']),

    // ---------------- Notifications ----------------
    e(
        'notif.permissions',
        SettingsSection.notifications,
        'Alert permissions and test',
        'Check that Android lets CurbWatch show alerts on time, and send yourself a test alert.',
        (_) => _PermissionsBlock(env: env),
        ['exact alarm', 'test', 'allow']),
    e(
        'notif.ticket',
        SettingsSection.notifications,
        'Ticket due reminders',
        'Reminders 14, 3 and 1 day before a scanned ticket\'s penalty date.',
        (_) => sw(
            'Ticket due reminders',
            'Reminders 14, 3 and 1 day before a scanned ticket\'s penalty date.',
            env.v.ticketReminders,
            d.ticketReminders,
            (s, x) => s.copyWith(ticketReminders: x)),
        ['summons', 'penalty', 'fine']),
    e(
        'notif.hearing',
        SettingsSection.notifications,
        'Hearing reminders',
        'Reminders the evening before and the morning of a dispute hearing.',
        (_) => sw(
            'Hearing reminders',
            'Reminders the evening before and the morning of a dispute hearing.',
            env.v.hearingReminders,
            d.hearingReminders,
            (s, x) => s.copyWith(hearingReminders: x)),
        ['dispute', 'court']),
    e(
        'notif.quiet',
        SettingsSection.notifications,
        'Quiet hours',
        'Holds back non-critical reminders (like "set your plan tonight") until quiet hours end (New York time). A reminder that would arrive too close to a move-by or deadline alert is skipped instead. Move-by and meter alerts still ring unless you switch that on below. "Park here?" prompts are not affected unless you switch that on below.',
        (_) => _QuietHoursSetting(env: env),
        ['night', 'sleep', 'do not disturb', 'silent']),

    // ---------------- Automation ----------------
    e(
        'auto.section',
        SettingsSection.automation,
        'Automation (optional)',
        'Detect parking from motion and watch your plate for new tickets. Everything is off until you turn it on.',
        (_) => AutomationSettingsSection(controller: c),
        ['motion', 'plate watch', 'park here', 'driving', 'activity']),

    // ---------------- Data and storage ----------------
    e(
        'data.pack',
        SettingsSection.data,
        'Map data pack',
        'Which curb data is installed, where it came from, and a check for a newer pack.',
        (_) => _PackBlock(env: env),
        ['pack', 'update', 'sync', 'nyc open data', 'demo', 'synthetic']),
    e(
        'data.storage',
        SettingsSection.data,
        'Storage used and caches',
        'How much space CurbWatch uses on this phone, and a button to clear temporary files such as old export zips.',
        (_) => _StorageBlock(env: env),
        ['cache', 'space', 'clear', 'temporary', 'size']),
    e(
        'data.backup',
        SettingsSection.data,
        'Back up settings',
        'Copy or paste your settings as text. Settings only: no plate, photos, tickets, locations or secrets are included.',
        (_) => _BackupBlock(env: env),
        ['export', 'import', 'copy', 'restore', 'json']),

    // ---------------- Privacy ----------------
    e(
        'privacy.consent',
        SettingsSection.privacy,
        'Plate lookup consent',
        'Allows sending your plate and state to data.cityofnewyork.us to look up open tickets. Nothing else is sent, and it goes nowhere else.',
        (_) => SwitchSetting(
              title: 'Plate lookup consent',
              description:
                  'Allows sending your plate and state to data.cityofnewyork.us to look up open tickets. Nothing else is sent, and it goes nowhere else.',
              value: c.plateLookupConsent,
              defaultValue: false,
              onChanged: c.setPlateLookupConsent,
              onReset: () => c.setPlateLookupConsent(false),
            ),
        ['plate', 'ticket lookup', 'consent', 'open data']),
    e(
        'privacy.parkrecord',
        SettingsSection.privacy,
        'Save a parking record',
        'On by default. Each time you park, the app saves what it read about your spot (street, side, verdict, rules in force, how accurate the location was) in your vault, so you can look back at it, for example when checking a ticket. Stays on this phone.',
        (_) => sw(
            'Save a parking record',
            'Each time you park, the app saves what it read about your spot (street, side, verdict, rules in force, how accurate the location was). Stays on this phone, is included in your export and erased with it, and is never sent anywhere. Turning it off does not delete records already saved; delete those in Vault > My spots.',
            env.v.parkRecord,
            d.parkRecord,
            (s, x) => s.copyWith(parkRecord: x)),
        [
          'record',
          'evidence',
          'snapshot',
          'ticket',
          'dispute',
          'history',
          'park',
          'vault'
        ]),
    e(
        'parking.autoside',
        SettingsSection.parking,
        'Guess the curb side from my driving direction',
        'On by default. When GPS cannot tell the two sides of a street apart, the app picks the curb on the right of the way you were driving, and says so. Flip is always one tap away.',
        (_) => sw('Guess the curb side from my driving direction', 'When GPS cannot tell the two sides of a street apart, the app picks the curb on the right of the way you were just driving and says so. It can be wrong on one-way streets where left-side parking is allowed. Flip is always one tap away. Uses only the phone\'s last known direction; nothing is stored or sent.', env.v.autoSide, d.autoSide, (s, x) => s.copyWith(autoSide: x)),
        [
          'side',
          'curb',
          'flip',
          'direction',
          'heading',
          'wrong side',
          'street'
        ]),
    e(
        'privacy.steps',
        SettingsSection.privacy,
        'Count my steps',
        'Off by default. Uses the phone\'s own step sensor; the app reads it when you open it and keeps only a number per day, on this phone. Needs the Physical activity permission. Included in your export and erased with Delete all my data; never sent anywhere.',
        (_) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              sw('Count my steps', 'Uses the phone\'s own step sensor. The app reads it when you open it and keeps only a number per day, on this phone (no places, no times). It asks for the Physical activity permission. Included in your export and erased with Delete all my data; never sent anywhere. The sensor counts by itself while the app is closed; steps are added to the day you next open the app, so a day you never open it shows nothing.', env.v.countSteps, d.countSteps, (s, x) => s.copyWith(countSteps: x)),
              if (env.v.countSteps)
                sw('Include my watch (Samsung Health)', 'Also reads today\'s steps from Health Connect, where Samsung Health puts the steps from your Galaxy Watch (and the phone), merged so nothing is counted twice. Turning this on shows the system\'s one-time "allow reading steps" sheet. In Samsung Health, open Settings, Health Connect, and let it share steps. Read on this phone only, kept as one number per day, never sent anywhere.', env.v.stepsFromWatch, d.stepsFromWatch, (s, x) => s.copyWith(stepsFromWatch: x)),
              if (env.v.countSteps)
                FutureBuilder<int>(
                    future: c.stepsToday(),
                    builder: (context, snap) => Padding(
                        padding: const EdgeInsets.only(left: 16, top: 2),
                        child: Text(snap.hasData ? 'Today so far: ${snap.data} steps (updates when you open the app)' : 'Reading...', key: const ValueKey('steps-today')))),
            ]),
        ['steps', 'walk', 'pedometer', 'activity', 'distance']),
    e(
        'privacy.geotag',
        SettingsSection.privacy,
        'Remember where photos were taken',
        'On by default. Photos you take with the camera in the app are tagged with where you were, so the vault can show where a sign, receipt or ticket was. The place stays on this phone with the photo and is never sent anywhere.',
        (_) => sw('Remember where photos were taken', 'Photos taken with the camera in the app are tagged with where you were (and the street, when the GPS is accurate), so the vault can show it. Stays on this phone with the photo, is included in your export and erased with it, and is never sent anywhere. Photos picked from your gallery are not tagged. Uses the location permission only if it is already allowed (it never asks while you are taking a photo); without it photos are simply saved without a place.', env.v.geotagPhotos, d.geotagPhotos, (s, x) => s.copyWith(geotagPhotos: x)),
        [
          'geotag',
          'location',
          'photo',
          'photos',
          'gps',
          'where',
          'camera',
          'tag'
        ]),
    e(
        'privacy.share',
        SettingsSection.privacy,
        'Help other drivers (share departures)',
        'Off by default. When on, leaving a block sends the CurbWatch server an anonymous block ID, and looking at a block asks it for recent reports. Nothing else is sent.',
        (_) => sw(
            'Help other drivers (share departures)',
            'Off by default. When on, ending a parking session sends the CurbWatch server only the ID of the block you left, with no plate, name or coordinates, and looking at a block asks the server for that block\'s recent reports. Only has an effect when this version of the app is connected to a CurbWatch server.',
            env.v.shareDepartures,
            d.shareDepartures,
            (s, x) => s.copyWith(shareDepartures: x)),
        [
          'share',
          'departure',
          'ping',
          'pulse',
          'crowd',
          'reports',
          'anonymous',
          'privacy'
        ]),
    e(
        'privacy.data',
        SettingsSection.privacy,
        'Your data: export or delete',
        'Take a copy of everything on this phone, or erase it all.',
        (_) =>
            (env.privacySection ?? (cc) => PrivacySection(controller: cc))(c),
        ['export my data', 'delete', 'erase', 'wipe', 'photos', 'encryption']),

    // ---------------- Diagnostics ----------------
    e(
        'diag.log',
        SettingsSection.diagnostics,
        'Diagnostic log',
        'Errors are logged on this phone only. Nothing is uploaded unless you share the file.',
        (_) => _DiagnosticsBlock(env: env),
        ['log', 'share', 'clear', 'crash', 'error', 'bug']),

    // ---------------- About ----------------
    e(
        'about.app',
        SettingsSection.about,
        'Bronx CurbWatch',
        'Offline-first NYC curb rules. Zero paywall. Version $kAppVersionName (build $kAppBuildNumber).',
        (ctx) => const _AboutBlock(), [
      'version',
      'build',
      'licences',
      'licenses',
      'credits',
      'sources',
      'limitations',
      'language',
      'english'
    ]),
  ];
}

// ======================================================================================================
// Small stateful settings
// ======================================================================================================

class _VehicleLengthSetting extends StatefulWidget {
  const _VehicleLengthSetting({required this.env});
  final HubEnv env;
  @override
  State<_VehicleLengthSetting> createState() => _VehicleLengthSettingState();
}

class _VehicleLengthSettingState extends State<_VehicleLengthSetting> {
  late final TextEditingController _t =
      TextEditingController(text: _show(widget.env.v.vehicleLengthOverrideFt));
  String? _error;
  static const _ftPerM = 3.28084;

  bool get _metric => DisplayFormat.units == UnitSystem.metric;
  late bool _shownMetric = _metric;
  String _show(double? ft) =>
      ft == null ? '' : (_metric ? (ft / _ftPerM) : ft).toStringAsFixed(1);

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  Future<void> _commit() async {
    final text = _t.text.trim().replaceAll(',', '.');
    if (text.isEmpty) {
      setState(() => _error = null);
      await widget.env.set((s) => s.copyWith(clearVehicleLength: true));
      return;
    }
    final ft = parseVehicleLengthFt(text, metric: _metric);
    if (ft == null) {
      setState(() => _error =
          'Enter a length between ${DisplayFormat.length(AppSettings.minVehicleFt, decimals: _metric ? 1 : 0)} and ${DisplayFormat.length(AppSettings.maxVehicleFt, decimals: _metric ? 1 : 0)}.');
      return;
    }
    setState(() => _error = null);
    await widget.env.set((s) => s.copyWith(vehicleLengthOverrideFt: ft));
    if (mounted) _t.text = _show(widget.env.v.vehicleLengthOverrideFt);
  }

  @override
  Widget build(BuildContext context) {
    if (_shownMetric != _metric) {
      // Units were switched elsewhere while this box is on screen (search shows both): re-express the stored length.
      _shownMetric = _metric;
      _t.text = _show(widget.env.v.vehicleLengthOverrideFt);
      _error = null;
    }
    final profileLen = widget.env.c.profile.lengthFeet;
    return SettingFrame(
      title: 'Vehicle length for curb fit',
      description:
          'Overrides the length used to check whether a curb is long enough (for example with a roof box or trailer hitch). Your locked profile is not changed. Leave empty to use the profile length (${DisplayFormat.length(profileLen)}).',
      isDefault: widget.env.v.vehicleLengthOverrideFt == null,
      onReset: () async {
        _t.clear();
        setState(() => _error = null);
        await widget.env.set((s) => s.copyWith(clearVehicleLength: true));
      },
      child: Focus(
        onFocusChange: (f) {
          if (!f) _commit();
        },
        child: TextField(
          controller: _t,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
              labelText: 'Length (${_metric ? 'm' : 'ft'})',
              errorText: _error,
              helperText: 'Empty = use profile'),
          onSubmitted: (_) => _commit(),
        ),
      ),
    );
  }
}

class _VehicleLabelSetting extends StatefulWidget {
  const _VehicleLabelSetting({required this.env});
  final HubEnv env;
  @override
  State<_VehicleLabelSetting> createState() => _VehicleLabelSettingState();
}

class _VehicleLabelSettingState extends State<_VehicleLabelSetting> {
  late final TextEditingController _t =
      TextEditingController(text: widget.env.v.vehicleLabel);

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SettingFrame(
        title: 'Vehicle nickname',
        description:
            'A short label shown on the map header, for example "Blue Civic". Stays on this phone; never use a plate here.',
        isDefault: widget.env.v.vehicleLabel.isEmpty,
        onReset: () async {
          _t.clear();
          await widget.env.set((s) => s.copyWith(vehicleLabel: ''));
        },
        child: TextField(
          controller: _t,
          maxLength: AppSettings.maxLabelLength,
          decoration: const InputDecoration(
              labelText: 'Nickname (optional)', counterText: ''),
          onChanged: (x) => widget.env.set((s) => s.copyWith(vehicleLabel: x)),
        ),
      );
}

class _TextScaleSetting extends StatelessWidget {
  const _TextScaleSetting({required this.env});
  final HubEnv env;
  @override
  Widget build(BuildContext context) {
    final scale = env.v.textScale;
    return SettingFrame(
      title: 'Text size',
      description:
          'Follow your phone\'s font size, or set your own from 0.85x to 1.6x.',
      isDefault: scale == null,
      onReset: () => env.set((s) => s.copyWith(clearTextScale: true)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Use my phone\'s text size'),
          value: scale == null,
          onChanged: (on) => env.set((s) => on
              ? s.copyWith(clearTextScale: true)
              : s.copyWith(textScale: 1.0)),
        ),
        if (scale != null)
          Row(children: [
            Expanded(
              child: Slider(
                value: scale,
                min: AppSettings.minTextScale,
                max: AppSettings.maxTextScale,
                divisions: 15,
                label: '${scale.toStringAsFixed(2)}x',
                semanticFormatterCallback: (x) =>
                    '${x.toStringAsFixed(2)} times',
                onChanged: (x) => env
                    .set((s) => s.copyWith(textScale: (x * 20).round() / 20)),
              ),
            ),
            ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 56),
                child: Text('${scale.toStringAsFixed(2)}x',
                    textAlign: TextAlign.end)),
          ]),
      ]),
    );
  }
}

class _QuietHoursSetting extends StatelessWidget {
  const _QuietHoursSetting({required this.env});
  final HubEnv env;

  Future<void> _pick(BuildContext context, bool start) async {
    final cur = start ? env.v.quietStartMin : env.v.quietEndMin;
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: cur ~/ 60, minute: cur % 60),
      builder: (ctx, child) => MediaQuery(
          data: MediaQuery.of(ctx).copyWith(
              alwaysUse24HourFormat:
                  DisplayFormat.timeFormat == TimeFormat.h24),
          child: child!),
    );
    if (t == null) return;
    final m = t.hour * 60 + t.minute;
    await env.set((s) =>
        start ? s.copyWith(quietStartMin: m) : s.copyWith(quietEndMin: m));
  }

  @override
  Widget build(BuildContext context) {
    final v = env.v;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SwitchSetting(
        title: 'Quiet hours',
        description:
            'Holds back non-critical reminders (like "set your plan tonight") until quiet hours end (New York time). A reminder that would arrive too close to a move-by or deadline alert is skipped instead. Move-by and meter alerts still ring unless you switch that on below. "Park here?" prompts are not affected unless you switch that on below.',
        value: v.quietHoursEnabled,
        defaultValue: false,
        onChanged: (x) => env.set((s) => s.copyWith(quietHoursEnabled: x)),
        onReset: () => env.set((s) => s.resetFields(AppSettings
            .fieldsBySection[SettingsSection.notifications]!
            .where((f) => f.startsWith('quiet')))),
      ),
      if (v.quietHoursEnabled) ...[
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton.icon(
              onPressed: () => _pick(context, true),
              icon: const Icon(Icons.bedtime_outlined),
              label: Text('From ${_hhmm(v.quietStartMin)}')),
          OutlinedButton.icon(
              onPressed: () => _pick(context, false),
              icon: const Icon(Icons.wb_sunny_outlined),
              label: Text('Until ${_hhmm(v.quietEndMin)}')),
        ]),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Also silence critical alerts'),
          subtitle: const Text(
              'Not recommended: move-by and meter alerts inside quiet hours will not be shown at all, and you could get a ticket or a tow.'),
          value: v.quietAppliesToCritical,
          onChanged: (x) =>
              env.set((s) => s.copyWith(quietAppliesToCritical: x)),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Also silence "Park here?" prompts'),
          subtitle: const Text(
              'Motion detection keeps working, but its "Park here?" notification is not shown during quiet hours. You can still start a session from the map.'),
          value: v.quietAppliesToPrompts,
          onChanged: (x) =>
              env.set((s) => s.copyWith(quietAppliesToPrompts: x)),
        ),
      ],
    ]);
  }
}

// ======================================================================================================
// Blocks that wrap existing behaviour
// ======================================================================================================

class _PermissionsBlock extends StatefulWidget {
  const _PermissionsBlock({required this.env});
  final HubEnv env;
  @override
  State<_PermissionsBlock> createState() => _PermissionsBlockState();
}

class _PermissionsBlockState extends State<_PermissionsBlock> {
  bool _busy = false;
  String _note = '';
  SessionController get c => widget.env.c;

  Future<void> _perms() async {
    setState(() => _busy = true);
    try {
      await c.alarms.requestPermissions();
      _note = c.alarms.exactAlarmsAllowed
          ? 'Notifications and exact alarms are allowed.'
          : 'Exact alarms are off: reminders may arrive a few minutes late. Enable "Alarms & reminders" for CurbWatch in Android settings.';
    } catch (e, st) {
      CrashLog.recordError('alert permissions', e, st);
      _note =
          'Could not check alert permissions. Open Android settings > Apps > CurbWatch > Notifications.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _test() async {
    try {
      await c.alarms.showNow('CurbWatch test alert',
          'If you can read this, move-your-car alerts will reach you.');
      if (mounted) setState(() => _note = 'Test alert sent.');
    } catch (e, st) {
      CrashLog.recordError('test alert', e, st);
      if (mounted)
        setState(() => _note =
            'Could not send a test alert. Check notification permission in Android settings.');
    }
  }

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Alert permissions and test',
            style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 4),
        Wrap(spacing: 8, runSpacing: 8, children: [
          FilledButton.tonalIcon(
              onPressed: _busy ? null : _perms,
              icon: const Icon(Icons.notifications_active_outlined),
              label: const Text('Check alert permissions')),
          OutlinedButton.icon(
              onPressed: _test,
              icon: const Icon(Icons.send_outlined),
              label: const Text('Send test alert')),
        ]),
        if (_note.isNotEmpty)
          Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Semantics(
                  liveRegion: true,
                  child: Text(_note,
                      style: Theme.of(context).textTheme.bodySmall))),
      ]);
}

class _PackBlock extends StatefulWidget {
  const _PackBlock({required this.env});
  final HubEnv env;
  @override
  State<_PackBlock> createState() => _PackBlockState();
}

class _PackBlockState extends State<_PackBlock> {
  bool _busy = false;
  String _note = '';

  Future<void> _update() async {
    setState(() {
      _busy = true;
      _note = 'Checking for a newer pack...';
    });
    try {
      final msg = await widget.env.c.syncPack(
          tempDir: () async =>
              (await (widget.env.cacheDir ?? getTemporaryDirectory)()).path);
      _note = msg;
    } catch (e, st) {
      CrashLog.recordError('pack update', e, st);
      _note = 'Update check failed. Your current data is unchanged.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.env.c;
    final info = c.packInfo;
    final synthetic = c.packIsSynthetic;
    final t = Theme.of(context).textTheme;
    return Card(
      color: synthetic
          ? CurbColors.restricted.withValues(alpha: 0.16)
          : CurbColors.surfaceHi,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(synthetic ? Icons.science_outlined : Icons.verified_outlined,
                color: synthetic ? CurbColors.restricted : CurbColors.allowed),
            const SizedBox(width: 8),
            Expanded(
                child: Text(
                    synthetic ? 'Demo data (synthetic)' : 'NYC Open Data',
                    style: const TextStyle(fontWeight: FontWeight.w700))),
          ]),
          const SizedBox(height: 6),
          if (synthetic)
            const Text(
                'This pack is a built-in demo. Verdicts are NOT based on real street signs. Sync a live pack before relying on them.'),
          Text('Pack built: ${info['built_at'] ?? 'unknown'}'),
          Text('Source: ${info['source'] ?? 'unknown'}'),
          Text('Schema: v${info['schema_version'] ?? '?'}'),
          const SizedBox(height: 4),
          Text(
              'Verdicts are a planning aid, not legal advice. Always read the posted sign.',
              style: t.bodySmall),
          const SizedBox(height: 8),
          OutlinedButton.icon(
              onPressed: _busy ? null : _update,
              icon: const Icon(Icons.system_update_alt),
              label: const Text('Check for map data update')),
          if (_note.isNotEmpty)
            Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Semantics(
                    liveRegion: true, child: Text(_note, style: t.bodySmall))),
        ]),
      ),
    );
  }
}

class _StorageBlock extends StatefulWidget {
  const _StorageBlock({required this.env});
  final HubEnv env;
  @override
  State<_StorageBlock> createState() => _StorageBlockState();
}

class _StorageBlockState extends State<_StorageBlock> {
  late Future<StorageReport> _report = _measure();
  String _note = '';

  Future<StorageReport> _measure() async {
    final probe = widget.env.storageProbe;
    if (probe != null) return probe();
    return measureStorage(
      support: await getApplicationSupportDirectory(),
      databases: Directory(await getDatabasesPath()),
      temp: await getTemporaryDirectory(),
    );
  }

  Future<void> _clear() async {
    try {
      final dir = await (widget.env.cacheDir ?? getTemporaryDirectory)();
      final freed = await clearDirectory(dir);
      _note =
          'Cleared ${StorageReport.human(freed)} of temporary files. Your data, photos and settings were not touched.';
    } catch (e, st) {
      CrashLog.recordError('clear caches', e, st);
      _note = 'Could not clear temporary files.';
    }
    if (mounted) setState(() => _report = _measure());
  }

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Storage used and caches',
            style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 4),
        FutureBuilder<StorageReport>(
          future: _report,
          builder: (context, snap) {
            if (!snap.hasData) return const Text('Measuring...');
            final r = snap.data!;
            return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                      'App data: ${StorageReport.human(r.dataBytes)} (curb data, vault, photos, log)',
                      key: const ValueKey('storage-data')),
                  Text('Temporary files: ${StorageReport.human(r.cacheBytes)}',
                      key: const ValueKey('storage-cache')),
                  Text('Total: ${StorageReport.human(r.total)}'),
                ]);
          },
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
            onPressed: _clear,
            icon: const Icon(Icons.cleaning_services_outlined),
            label: const Text('Clear temporary files')),
        if (_note.isNotEmpty)
          Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Semantics(
                  liveRegion: true,
                  child: Text(_note,
                      style: Theme.of(context).textTheme.bodySmall))),
      ]);
}

class _BackupBlock extends StatefulWidget {
  const _BackupBlock({required this.env});
  final HubEnv env;
  @override
  State<_BackupBlock> createState() => _BackupBlockState();
}

class _BackupBlockState extends State<_BackupBlock> {
  String _note = '';

  Future<void> _copy() async {
    await widget.env.c.settings.flush();
    final json = widget.env.c.settings.exportJson();
    await (widget.env.clipboardWrite ??
        (t) => Clipboard.setData(ClipboardData(text: t)))(json);
    if (mounted)
      setState(() => _note =
          'Settings copied. Paste them somewhere safe; they contain no plate or personal data.');
  }

  Future<void> _share() async {
    final json = widget.env.c.settings.exportJson();
    try {
      if (widget.env.shareText != null) {
        await widget.env.shareText!(json);
      } else {
        final dir = await getTemporaryDirectory();
        final f = File('${dir.path}/curbwatch_settings.json');
        await f.writeAsString(json, flush: true);
        await Share.shareXFiles([XFile(f.path, mimeType: 'application/json')],
            subject: 'CurbWatch settings');
      }
      if (mounted) setState(() => _note = 'Settings file ready to share.');
    } catch (e, st) {
      CrashLog.recordError('share settings', e, st);
      if (mounted) setState(() => _note = 'Could not share the settings file.');
    }
  }

  Future<void> _paste() async {
    final text = await (widget.env.clipboardRead ??
        () async => (await Clipboard.getData(Clipboard.kTextPlain))?.text)();
    if (text == null || text.trim().isEmpty) {
      if (mounted)
        setState(() =>
            _note = 'The clipboard is empty. Copy a settings export first.');
      return;
    }
    final r = await widget.env.c.settings.importJson(text);
    if (mounted) setState(() => _note = r.message);
  }

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Back up settings', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 4),
        const Text(
            'Copy or paste your settings as text. Settings only: no plate, photos, tickets, locations or secrets are included. Unknown or invalid values are ignored safely.'),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton.icon(
              onPressed: _copy,
              icon: const Icon(Icons.copy),
              label: const Text('Copy settings')),
          OutlinedButton.icon(
              onPressed: _share,
              icon: const Icon(Icons.ios_share),
              label: const Text('Share file')),
          OutlinedButton.icon(
              onPressed: _paste,
              icon: const Icon(Icons.content_paste),
              label: const Text('Import from clipboard')),
        ]),
        if (_note.isNotEmpty)
          Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Semantics(
                  liveRegion: true,
                  child: Text(_note,
                      key: const ValueKey('backup-note'),
                      style: Theme.of(context).textTheme.bodySmall))),
      ]);
}

class _DiagnosticsBlock extends StatefulWidget {
  const _DiagnosticsBlock({required this.env});
  final HubEnv env;
  @override
  State<_DiagnosticsBlock> createState() => _DiagnosticsBlockState();
}

class _DiagnosticsBlockState extends State<_DiagnosticsBlock> {
  String _note = '';
  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Diagnostic log', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: 4),
        const Text(
            'Errors are logged on this phone only. Nothing is uploaded unless you share the file. "Field test" is a guided checklist for testing on a real device.'),
        const SizedBox(height: 6),
        Wrap(spacing: 8, children: [
          OutlinedButton.icon(
            icon: const Icon(Icons.ios_share),
            label: const Text('Share log'),
            onPressed: () async {
              final ok = await CrashLog.share();
              if (mounted)
                setState(() =>
                    _note = ok ? 'Log ready to share.' : 'No errors logged.');
            },
          ),
          OutlinedButton.icon(
            key: const ValueKey('open-network-ledger'),
            icon: const Icon(Icons.swap_vert),
            label: const Text('Network activity'),
            onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const NetworkLedgerScreen())),
          ),
          OutlinedButton.icon(
            key: const ValueKey('open-field-test'),
            icon: const Icon(Icons.fact_check_outlined),
            label: const Text('Field test'),
            onPressed: () {
              final c = widget.env.c;
              Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                      builder: (_) => FieldTestScreen(
                            store: FieldTestStore(DbFieldKv(c.db)),
                            envFor: (ctx) => LiveProbeEnv.build(c, MediaQuery.of(ctx)),
                            osVersion: LiveProbeEnv.osVersion(),
                          )));
            },
          ),
          TextButton(
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: () async {
              await CrashLog.clear();
              if (mounted) setState(() => _note = 'Log cleared.');
            },
            child: const Text('Clear'),
          ),
        ]),
        if (_note.isNotEmpty)
          Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Semantics(
                  liveRegion: true,
                  child: Text(_note,
                      style: Theme.of(context).textTheme.bodySmall))),
      ]);
}

/// Honest limits, shown in About and reachable from the "limitations" link.
const List<String> kHonestLimitations = [
  'Verdicts are a planning aid, not legal advice. Always read the posted sign: a sign can be newer than the data, and the sign wins.',
  'The data comes from NYC Open Data and can lag the street. Demo data is synthetic and must not be relied on.',
  '"Spot odds" are estimates from the rules, time of day and past ticket activity. They are not live availability.',
  'Motion detection, background plate checks and alerts depend on Android and may be delayed or skipped to save battery.',
  'Walk times are straight-line distance times 1.3 at your chosen speed, not turn-by-turn routes.',
  'Photos are encrypted by the app; text in the vault is protected only by Android app isolation and your screen lock.',
];

class _AboutBlock extends StatelessWidget {
  const _AboutBlock();
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.info_outline),
          title: Text('Bronx CurbWatch'),
          subtitle: Text('Offline-first NYC curb rules. Zero paywall.')),
      Text('Version $kAppVersionName (build $kAppBuildNumber)',
          key: const ValueKey('about-version')),
      Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
              style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
              onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                      builder: (_) => const WhatsNewScreen())),
              icon: const Icon(Icons.new_releases_outlined),
              label: const Text('What\'s new'))),
      const SizedBox(height: 8),
      Text('Data sources and credits', style: t.titleSmall),
      const Text(
          'Curb rules, meters, permits, closures and ticket data: NYC Open Data (data.cityofnewyork.us), published by the City of New York.\n'
          'Driving and walking routes: NYC Planning LION street centerline and NYC DOT speed limits (NYC Open Data).\n'
          'Transit stops, stations and toll information: Metropolitan Transportation Authority (data.ny.gov and mta.info).\n'
          'Weather for route timing: National Weather Service (api.weather.gov), a US government service.\n'
          'Address search: NYC Planning Labs GeoSearch.\n'
          'Map tiles: OpenFreeMap, with data from OpenStreetMap contributors and OpenMapTiles. Map rendering: MapLibre.'),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        OutlinedButton.icon(
            onPressed: () => showLicensePage(
                context: context,
                applicationName: 'Bronx CurbWatch',
                applicationVersion: '$kAppVersionName+$kAppBuildNumber'),
            icon: const Icon(Icons.description_outlined),
            label: const Text('Open-source licences')),
        TextButton(
          style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
          onPressed: () => showDialog<void>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text('Honest limitations'),
              content: SingleChildScrollView(
                  child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                    for (final l in kHonestLimitations)
                      Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text('• $l'))
                  ])),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Close'))
              ],
            ),
          ),
          child: const Text('Read the honest limitations'),
        ),
      ]),
      const SizedBox(height: 8),
      ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.language),
          title: Text(CurbL10n.t.aboutLanguagesTitle),
          subtitle: Text(CurbL10n.t.aboutLanguagesBody)),
    ]);
  }
}
