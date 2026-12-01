import 'dart:ui' show PlatformDispatcher;
// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../l10n/curb_l10n.dart';
import '../theme/app_theme.dart';
import 'app_settings.dart';
import 'display_format.dart';

/// Holds the settings that change how the whole app looks, so [CurbWatchMaterialApp] (created before the database is
/// open) can rebuild live when the user changes them. [SettingsController] pushes into it on every change.
class AppearanceNotifier extends ValueNotifier<AppSettings> {
  AppearanceNotifier([super.value = AppSettings.defaults]);

  /// The app-wide instance used by the real app; tests create their own.
  static final AppearanceNotifier instance = AppearanceNotifier();
}

/// Resolves the palette for [s] on a phone that is currently [platformBrightness].
CurbPalette paletteFor(AppSettings s, Brightness platformBrightness) {
  final b = switch (s.themeMode) {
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
void applyGlobalSettings(AppSettings s) {
  // Set the palette HERE too (not only when MaterialApp rebuilds next frame) so a map redraw triggered by the same
  // settings change never paints with the previous palette.
  CurbColors.palette = paletteFor(s, PlatformDispatcher.instance.platformBrightness);
  DisplayFormat.configure(s);
  CurbL10n.configure(s.langOverride);
  AppHaptics.configure(s);
}
