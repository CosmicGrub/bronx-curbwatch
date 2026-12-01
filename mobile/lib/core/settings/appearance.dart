import 'dart:ui' show PlatformDispatcher;
// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../l10n/curb_l10n.dart';
import '../theme/app_theme.dart';
import '../theme/sun.dart';
import 'app_settings.dart';
import 'display_format.dart';

/// Holds the settings that change how the whole app looks, so [CurbWatchMaterialApp] (created before the database is
/// open) can rebuild live when the user changes them. [SettingsController] pushes into it on every change.
class AppearanceNotifier extends ValueNotifier<AppSettings> {
  AppearanceNotifier([super.value = AppSettings.defaults]);

  /// The app-wide instance used by the real app; tests create their own.
  static final AppearanceNotifier instance = AppearanceNotifier();

  /// Day and night flipped with no settings change: tell listeners (the app and the map) to re-read the palette.
  void notifyAppearanceChanged() => notifyListeners();
}

/// Resolves the palette for [s] on a phone that is currently [platformBrightness]. [now] only matters for the sunset-to-sunrise mode.
CurbPalette paletteFor(AppSettings s, Brightness platformBrightness, {DateTime? now}) {
  final b = switch (s.themeMode) {
    AppThemeMode.auto => SunClock.isNight((now ?? DateTime.now()).toUtc()) ? Brightness.dark : Brightness.light,
    AppThemeMode.system => platformBrightness,
    AppThemeMode.light => Brightness.light,
    AppThemeMode.dark => Brightness.dark,
  };
  var p = b == Brightness.dark ? CurbPalette.dark : CurbPalette.light;
  if (s.colorBlindSafe) p = p.colorBlindSafe();
  if (s.highContrast) p = p.highContrast();
  return p;
}

/// Applies the text, bold and motion overrides on top of the phone's own accessibility settings.
MediaQueryData applyAccessibility(MediaQueryData m, AppSettings s) => m.copyWith(
      textScaler: s.textScale == null ? m.textScaler : TextScaler.linear(s.textScale!),
      boldText: s.boldText || m.boldText,
      disableAnimations: s.reduceMotion || m.disableAnimations,
      highContrast: s.highContrast || m.highContrast,
    );

/// Pushes every non-widget side effect of a settings change (formatters, haptics).
void applyGlobalSettings(AppSettings s, {DateTime? now}) {
  // Set the palette HERE too (not only when MaterialApp rebuilds next frame) so a map redraw triggered by the same
  // settings change never paints with the previous palette.
  CurbColors.palette = paletteFor(s, PlatformDispatcher.instance.platformBrightness, now: now);
  DisplayFormat.configure(s);
  CurbL10n.configure(s.langOverride);
  AppHaptics.configure(s);
}
