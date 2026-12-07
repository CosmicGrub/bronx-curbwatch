// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../engine/rule_evaluator.dart';
import '../l10n/curb_l10n.dart';

/// One resolved colour set (surfaces, accent, verdict colours for shapes and for text).
class CurbPalette {
  const CurbPalette({
    required this.brightness,
    required this.ink,
    required this.surface,
    required this.surfaceHi,
    required this.accent,
    required this.allowed,
    required this.restricted,
    required this.forbidden,
    required this.allowedText,
    required this.restrictedText,
    required this.forbiddenText,
    required this.onSurface,
    this.colorBlind = false,
  });
  final Brightness brightness;
  final Color ink, surface, surfaceHi, accent, onSurface;
  final Color allowed, restricted, forbidden;
  final Color allowedText, restrictedText, forbiddenText;

  /// True for the colour-blind-safe verdict hues (so high contrast keeps those hues instead of green/red).
  final bool colorBlind;

  /// Every colour, for change detection (two palettes with equal signatures render identically).
  String get signature => [brightness.index, ink, surface, surfaceHi, accent, onSurface, allowed, restricted, forbidden, allowedText, restrictedText, forbiddenText].map((x) => x is Color ? x.toARGB32() : x).join('|');

  static Color _mix(Color a, Color b, double t) => Color.lerp(a, b, t)!;

  /// The original dark palette (exactly the colours the app shipped with).
  static const dark = CurbPalette(
    brightness: Brightness.dark,
    ink: Color(0xFF10151C),
    surface: Color(0xFF171E27),
    surfaceHi: Color(0xFF212A36),
    accent: Color(0xFF4DA3FF),
    allowed: Color(0xFF1E9E5A),
    restricted: Color(0xFFE6A100),
    forbidden: Color(0xFFD64545),
    allowedText: Color(0xFF3FD18A),
    restrictedText: Color(0xFFF2B63D),
    forbiddenText: Color(0xFFFF8585),
    onSurface: Color(0xFFE6E9EE),
  );

  static const light = CurbPalette(
    brightness: Brightness.light,
    ink: Color(0xFFF4F6F9),
    surface: Color(0xFFFAF8F3), // warm off-white: MASTERFILE section 30 forbids pure white; high-contrast keeps #FFF on purpose
    surfaceHi: Color(0xFFE6EBF1),
    accent: Color(0xFF0B5FBF),
    allowed: Color(0xFF1E9E5A),
    // Darker amber than the dark theme: the original E6A100 is only 2.2:1 on white (WCAG 1.4.11 needs 3:1 for icons).
    restricted: Color(0xFFAD7400),
    forbidden: Color(0xFFD64545),
    allowedText: Color(0xFF0B6B3A),
    restrictedText: Color(0xFF7A5200),
    forbiddenText: Color(0xFFA81F18),
    onSurface: Color(0xFF10151C),
  );

  /// Higher contrast: pure black / white surfaces and stronger text colours.
  CurbPalette highContrast() {
    final base = _highContrast();
    if (!colorBlind) return base;
    // Keep the colour-blind hues; only push the text colours further from the (now black or white) surface.
    final toward = brightness == Brightness.dark ? const Color(0xFFFFFFFF) : const Color(0xFF000000);
    final t = brightness == Brightness.dark ? 0.35 : 0.3;
    return CurbPalette(
      brightness: brightness, ink: base.ink, surface: base.surface, surfaceHi: base.surfaceHi, accent: base.accent, onSurface: base.onSurface,
      allowed: allowed, restricted: restricted, forbidden: forbidden,
      allowedText: _mix(allowedText, toward, t), restrictedText: _mix(restrictedText, toward, t), forbiddenText: _mix(forbiddenText, toward, t),
      colorBlind: true,
    );
  }

  CurbPalette _highContrast() => brightness == Brightness.dark
      ? CurbPalette(
          brightness: brightness, ink: const Color(0xFF000000), surface: const Color(0xFF0B0B0B), surfaceHi: const Color(0xFF1E1E1E),
          accent: const Color(0xFF8CC4FF), allowed: allowed, restricted: restricted, forbidden: forbidden,
          allowedText: const Color(0xFF6BF0AE), restrictedText: const Color(0xFFFFD36B), forbiddenText: const Color(0xFFFFB0B0), onSurface: const Color(0xFFFFFFFF))
      : CurbPalette(
          brightness: brightness, ink: const Color(0xFFFFFFFF), surface: const Color(0xFFFFFFFF), surfaceHi: const Color(0xFFE0E0E0),
          accent: const Color(0xFF003C8F), allowed: allowed, restricted: restricted, forbidden: forbidden,
          allowedText: const Color(0xFF004D26), restrictedText: const Color(0xFF5A3B00), forbiddenText: const Color(0xFF8C0000), onSurface: const Color(0xFF000000));

  /// Colour-blind-safe verdict colours (Okabe-Ito blue / yellow / vermillion: differ in lightness as well as hue).
  /// Verdicts still always carry an icon and a word, so colour is never the only signal.
  CurbPalette colorBlindSafe() => brightness == Brightness.dark
      ? CurbPalette(
          brightness: brightness, ink: ink, surface: surface, surfaceHi: surfaceHi, accent: accent, onSurface: onSurface,
          allowed: const Color(0xFF0072B2), restricted: const Color(0xFFF0E442), forbidden: const Color(0xFFD55E00),
          allowedText: const Color(0xFF56B4E9), restrictedText: const Color(0xFFF0E442), forbiddenText: const Color(0xFFFF9A5C), colorBlind: true)
      : CurbPalette(
          brightness: brightness, ink: ink, surface: surface, surfaceHi: surfaceHi, accent: accent, onSurface: onSurface,
          allowed: const Color(0xFF0072B2), restricted: const Color(0xFF9E8E00), forbidden: const Color(0xFFD55E00),
          allowedText: const Color(0xFF005A8C), restrictedText: const Color(0xFF6B5F00), forbiddenText: const Color(0xFF9A3F00), colorBlind: true);
}

class CurbColors {
  CurbColors._();

  /// The palette in force. [CurbWatchMaterialApp] sets it from the user's settings (default: the original dark one).
  static CurbPalette palette = CurbPalette.dark;

  static Color get allowed => palette.allowed;
  static Color get restricted => palette.restricted;
  static Color get forbidden => palette.forbidden;
  static Color get ink => palette.ink;
  static Color get surface => palette.surface;
  static Color get surfaceHi => palette.surfaceHi;
  static Color get accent => palette.accent;

  static Color forVerdict(Verdict v) => switch (v) {
        Verdict.allowed => allowed,
        Verdict.restricted => restricted,
        Verdict.forbidden => forbidden,
      };

  /// Lighter variants of the verdict colours for TEXT on the dark surfaces (WCAG AA, at least 4.5:1 on [surface], [ink]
  /// and on a 14-22% tint of the verdict colour; checked in test/accessibility_test.dart). The base colours stay for
  /// icons, map fills and large shapes, where 3:1 is enough. Meaning is never carried by colour alone: every verdict
  /// also has an icon ([iconForVerdict]) and a word ([labelForVerdict]).
  static Color get allowedText => palette.allowedText;
  static Color get restrictedText => palette.restrictedText;
  static Color get forbiddenText => palette.forbiddenText;

  static Color textForVerdict(Verdict v) => switch (v) {
        Verdict.allowed => allowedText,
        Verdict.restricted => restrictedText,
        Verdict.forbidden => forbiddenText,
      };

  /// Hex form for MapLibre expressions.
  static String hexForVerdict(Verdict v) {
    final c = forVerdict(v);
    return '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  }

  // ---- The four answers a person sees (yes, yes but, not sure, no) --------------------------------
  // Each has its own icon SHAPE and its own word; colour is the third cue. "Not sure" is neutral, never the caution amber.
  static Color get unsure => Color.lerp(palette.onSurface, palette.surface, 0.3)!;
  static Color get unsureText => palette.onSurface;

  static Color colorForAnswer(Answer a) => switch (a) {
        Answer.yes => allowed,
        Answer.limits => restricted,
        Answer.unsure => unsure,
        Answer.no => forbidden,
      };

  static Color textForAnswer(Answer a) => switch (a) {
        Answer.yes => allowedText,
        Answer.limits => restrictedText,
        Answer.unsure => unsureText,
        Answer.no => forbiddenText,
      };

  static IconData iconForAnswer(Answer a) => switch (a) {
        Answer.yes => Icons.check_circle,
        Answer.limits => Icons.hourglass_bottom,
        Answer.unsure => Icons.help,
        Answer.no => Icons.block,
      };

  /// The big word: Yes, Yes but, Not sure, No.
  static String wordForAnswer(Answer a) => switch (a) {
        Answer.yes => CurbL10n.t.verdictAnswerYes,
        Answer.limits => CurbL10n.t.verdictAnswerYesBut,
        Answer.unsure => CurbL10n.t.verdictAnswerUnsure,
        Answer.no => CurbL10n.t.verdictAnswerNo,
      };

  /// The same vocabulary as a label for lists and spoken text (Yes, Yes with limits, Not sure, No).
  static String labelForAnswer(Answer a) => switch (a) {
        Answer.yes => CurbL10n.t.verdictLabelAllowed,
        Answer.limits => CurbL10n.t.verdictLabelRestricted,
        Answer.unsure => CurbL10n.t.verdictLabelUnsure,
        Answer.no => CurbL10n.t.verdictLabelForbidden,
      };

  static IconData iconForVerdict(Verdict v) => switch (v) {
        Verdict.allowed => Icons.check_circle,
        Verdict.restricted => Icons.schedule,
        Verdict.forbidden => Icons.block,
      };

  static String labelForVerdict(Verdict v) => switch (v) {
        Verdict.allowed => CurbL10n.t.verdictLabelAllowed,
        Verdict.restricted => CurbL10n.t.verdictLabelRestricted,
        Verdict.forbidden => CurbL10n.t.verdictLabelForbidden,
      };
}

/// Page transition that shows the new page at once (used when the user turns on Reduce motion).
class NoTransitionsBuilder extends PageTransitionsBuilder {
  const NoTransitionsBuilder();
  @override
  Widget buildTransitions<T>(PageRoute<T> route, BuildContext context, Animation<double> animation, Animation<double> secondaryAnimation, Widget child) => child;
}

/// [reduceMotion] removes the animations the app controls (page, sheet and expansion transitions). Flutter's own
/// `MediaQuery.disableAnimations` only follows the phone's setting, not ours, so it is not enough on its own.
ThemeData buildAppTheme({CurbPalette? palette, bool highContrast = false, bool compact = false, bool reduceMotion = false}) {
  final p = palette ?? CurbPalette.dark;
  final scheme = ColorScheme.fromSeed(seedColor: p.accent, brightness: p.brightness).copyWith(
    surface: p.surface,
    primary: p.accent,
    onSurface: highContrast ? p.onSurface : null,
  );
  final border = highContrast ? BorderSide(color: p.onSurface, width: 1.5) : BorderSide.none;
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: p.ink,
    visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
    materialTapTargetSize: MaterialTapTargetSize.padded,
    appBarTheme: AppBarTheme(backgroundColor: p.ink, elevation: 0, centerTitle: false),
    cardTheme: CardThemeData(color: p.surface, elevation: 0, margin: EdgeInsets.zero, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: border)),
    bottomSheetTheme: BottomSheetThemeData(backgroundColor: p.surface, showDragHandle: true, modalBackgroundColor: p.surface),
    expansionTileTheme: ExpansionTileThemeData(expansionAnimationStyle: reduceMotion ? AnimationStyle.noAnimation : null),
    pageTransitionsTheme: reduceMotion
        ? const PageTransitionsTheme(builders: {
            TargetPlatform.android: NoTransitionsBuilder(),
            TargetPlatform.iOS: NoTransitionsBuilder(),
            TargetPlatform.linux: NoTransitionsBuilder(),
            TargetPlatform.macOS: NoTransitionsBuilder(),
            TargetPlatform.windows: NoTransitionsBuilder(),
            TargetPlatform.fuchsia: NoTransitionsBuilder(),
          })
        : null,
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(minimumSize: const Size(48, 48), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)))),
    outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48), side: highContrast ? BorderSide(color: p.onSurface, width: 1.5) : null, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)))),
    chipTheme: ChipThemeData(backgroundColor: p.surfaceHi, side: highContrast ? BorderSide(color: p.onSurface) : BorderSide.none, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20))),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.surfaceHi,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: border),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}
