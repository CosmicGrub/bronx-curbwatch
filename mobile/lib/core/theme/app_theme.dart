// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../engine/rule_evaluator.dart';

class CurbColors {
  CurbColors._();
  static const allowed = Color(0xFF1E9E5A);
  static const restricted = Color(0xFFE6A100);
  static const forbidden = Color(0xFFD64545);
  static const ink = Color(0xFF10151C);
  static const surface = Color(0xFF171E27);
  static const surfaceHi = Color(0xFF212A36);
  static const accent = Color(0xFF4DA3FF);

  static Color forVerdict(Verdict v) => switch (v) {
        Verdict.allowed => allowed,
        Verdict.restricted => restricted,
        Verdict.forbidden => forbidden,
      };

  /// Hex form for MapLibre expressions.
  static String hexForVerdict(Verdict v) {
    final c = forVerdict(v);
    return '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  }

  static IconData iconForVerdict(Verdict v) => switch (v) {
        Verdict.allowed => Icons.check_circle,
        Verdict.restricted => Icons.schedule,
        Verdict.forbidden => Icons.block,
      };

  static String labelForVerdict(Verdict v) => switch (v) {
        Verdict.allowed => 'Legal',
        Verdict.restricted => 'Restricted soon',
        Verdict.forbidden => 'No parking',
      };
}

ThemeData buildAppTheme() {
  final scheme = ColorScheme.fromSeed(seedColor: CurbColors.accent, brightness: Brightness.dark).copyWith(
    surface: CurbColors.surface,
    primary: CurbColors.accent,
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: CurbColors.ink,
    appBarTheme: const AppBarTheme(backgroundColor: CurbColors.ink, elevation: 0, centerTitle: false),
    cardTheme: CardThemeData(color: CurbColors.surface, elevation: 0, margin: EdgeInsets.zero, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
    bottomSheetTheme: const BottomSheetThemeData(backgroundColor: CurbColors.surface, showDragHandle: true, modalBackgroundColor: CurbColors.surface),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(minimumSize: const Size(48, 48), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)))),
    outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)))),
    chipTheme: ChipThemeData(backgroundColor: CurbColors.surfaceHi, side: BorderSide.none, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20))),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: CurbColors.surfaceHi,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}
