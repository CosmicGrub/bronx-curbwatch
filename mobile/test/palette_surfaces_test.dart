// MASTERFILE section 30: no pure white / pure black surfaces in the normal themes. High contrast keeps them on purpose.
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/core/theme/app_theme.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

bool _pure(Color c) => c.toARGB32() == 0xFFFFFFFF || c.toARGB32() == 0xFF000000;

void main() {
  final normal = <String, CurbPalette>{
    'dark': CurbPalette.dark,
    'light': CurbPalette.light,
    'dark colour-blind': CurbPalette.dark.colorBlindSafe(),
    'light colour-blind': CurbPalette.light.colorBlindSafe(),
  };
  final all = <String, CurbPalette>{
    ...normal,
    'dark high contrast': CurbPalette.dark.highContrast(),
    'light high contrast': CurbPalette.light.highContrast(),
    'dark colour-blind + high contrast': CurbPalette.dark.colorBlindSafe().highContrast(),
    'light colour-blind + high contrast': CurbPalette.light.colorBlindSafe().highContrast(),
  };

  normal.forEach((name, p) {
    test('$name: no pure #FFFFFF / #000000 surface, ink or raised surface', () {
      for (final c in [p.surface, p.surfaceHi, p.ink]) {
        expect(_pure(c), isFalse, reason: '$name has a pure white/black surface: ${c.toARGB32().toRadixString(16)}');
      }
    });
  });

  test('the light palette surface is the warm off-white', () {
    expect(CurbPalette.light.surface.toARGB32(), 0xFFFAF8F3);
  });

  all.forEach((name, p) {
    test('$name: body and verdict text are AA (4.5:1) on surface, ink and raised surface', () {
      for (final bg in [p.surface, p.ink, p.surfaceHi]) {
        for (final fg in [p.onSurface, p.allowedText, p.restrictedText, p.forbiddenText]) {
          expect(_contrast(fg, bg), greaterThanOrEqualTo(4.5), reason: '$name: ${fg.toARGB32().toRadixString(16)} on ${bg.toARGB32().toRadixString(16)}');
        }
      }
    });
    test('$name: accent is at least 3:1 on the surface (non-text UI)', () {
      expect(_contrast(p.accent, p.surface), greaterThanOrEqualTo(3.0));
    });
  });
}
