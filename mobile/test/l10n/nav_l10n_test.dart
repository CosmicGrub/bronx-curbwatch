import 'dart:convert';
import 'dart:io';

import 'package:bronx_curbwatch/core/l10n/curb_locales.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _arb(String name) => jsonDecode(File('lib/l10n/$name.arb').readAsStringSync()) as Map<String, dynamic>;

String _stem(CurbLocale l) => switch (l.tag) {
      'zh-Hans' => 'app_zh',
      'zh-Hant' => 'app_zh_Hant',
      _ => 'app_${l.tag.replaceAll('-', '_')}',
    };

/// Argument names used by a message, including the plural selector.
Set<String> _args(String msg) => {for (final m in RegExp(r'(?<![\w=])\{(\w+)(?:\}|,)').allMatches(msg)) m.group(1)!};

/// Plural categories written in the first `{x, plural, ...}` of a message.
Set<String> _pluralCats(String msg) {
  final i = msg.indexOf(', plural,');
  if (i < 0) return {};
  final cats = <String>{};
  var depth = 0;
  final body = msg.substring(i + ', plural,'.length);
  final head = StringBuffer();
  for (var k = 0; k < body.length; k++) {
    final ch = body[k];
    if (ch == '{') {
      if (depth == 0) {
        cats.add(head.toString().trim());
        head.clear();
      }
      depth++;
    } else if (ch == '}') {
      depth--;
      if (depth < 0) break;
    } else if (depth == 0) {
      head.write(ch);
    }
  }
  return cats;
}

bool _balanced(String s) {
  var d = 0;
  for (final c in s.codeUnits) {
    if (c == 0x7B) d++;
    if (c == 0x7D) d--;
    if (d < 0) return false;
  }
  return d == 0;
}

void main() {
  final en = _arb('app_en');
  final navKeys = [for (final k in en.keys) if (k.startsWith('nav') && !k.startsWith('@')) k];
  final shipped = [for (final l in CurbLocales.all) if (CurbLocales.isShipped(l) && l.tag != 'en') l];
  const need = {
    'ru': {'one', 'few', 'many', 'other'},
    'es': {'one', 'other'},
    'fr': {'one', 'other'},
    'ko': {'other'},
    'zh': {'other'},
  };

  test('the navigation text is extracted: dozens of nav keys exist in English', () {
    expect(navKeys.length, greaterThan(80));
    expect(shipped.map((l) => l.tag).toSet(), {'es', 'fr', 'ko', 'ru', 'zh-Hans', 'zh-Hant'});
  });

  test('every nav key with a placeholder declares its type in the English metadata', () {
    for (final k in navKeys) {
      final args = _args(en[k] as String);
      final ph = ((en['@$k'] as Map?)?['placeholders'] as Map?) ?? {};
      expect(ph.keys.toSet(), args, reason: k);
      for (final a in args) {
        final ty = (ph[a] as Map)['type'];
        expect(ty, anyOf('int', 'String'), reason: '$k.$a');
        if (_pluralCats(en[k] as String).isNotEmpty) {
          // a plural selector must be an int
          expect(ty == 'int' || !(en[k] as String).contains('{$a, plural'), isTrue, reason: '$k.$a');
        }
      }
    }
  });

  for (final l in shipped) {
    group('${l.tag} nav text', () {
      final a = _arb(_stem(l));
      final lang = l.locale.languageCode;

      test('has every nav key, as a non-empty string, and no stray metadata', () {
        for (final k in navKeys) {
          expect(a[k], isA<String>(), reason: '${l.tag} lacks $k');
          expect((a[k] as String).trim(), isNotEmpty, reason: '${l.tag} empty $k');
          expect(a.containsKey('@$k'), isFalse, reason: 'translations carry no metadata (English owns it): $k');
        }
      });

      test('placeholders match English exactly, braces are balanced, digits are Western', () {
        for (final k in navKeys) {
          final v = a[k] as String;
          expect(_args(v), _args(en[k] as String), reason: '${l.tag}.$k');
          expect(_balanced(v), isTrue, reason: '${l.tag}.$k braces');
          expect(RegExp('[٠-٩۰-۹০-৯०-९]').hasMatch(v), isFalse, reason: '${l.tag}.$k');
          expect(v.contains('TODO'), isFalse, reason: '${l.tag}.$k');
        }
      });

      test('plural forms are valid: English plurals stay plurals, `other` exists, required categories are written', () {
        for (final k in navKeys) {
          final enCats = _pluralCats(en[k] as String);
          final cats = _pluralCats(a[k] as String);
          if (enCats.isEmpty) {
            expect(cats, isEmpty, reason: '${l.tag}.$k should not be a plural');
            continue;
          }
          expect(cats, contains('other'), reason: '${l.tag}.$k');
          expect(cats.difference({'zero', 'one', 'two', 'few', 'many', 'other'}).where((c) => !c.startsWith('=')), isEmpty, reason: '${l.tag}.$k bad category $cats');
          // es and fr write `=1` for the singular (same numbers as `one` for the whole counts used here: 1, never 0 or 21).
          final have = lang == 'es' || lang == 'fr' ? {...cats, if (cats.contains('=1')) 'one'} : cats;
          expect(have.containsAll(need[lang]!), isTrue, reason: '${l.tag}.$k needs $lang categories ${need[lang]}, has $cats');
        }
      });

      test('turn text is really translated (not English left in place)', () {
        for (final k in navKeys) {
          if (const {'navPayEzpass', 'navExtraTime'}.contains(k)) continue; // brand name and "+{duration}"
          if (a[k] == en[k]) {
            // allowed only for short unit-style strings that are the same word in that language
            expect((en[k] as String).length, lessThan(25), reason: '${l.tag}.$k is identical to English');
          }
        }
        for (final k in ['navTurnLeft', 'navTurnRight', 'navYouHaveArrived', 'navAnnounceAhead', 'navDrivingDisclaimer', 'navNoRoadNearby']) {
          expect(a[k], isNot(en[k]), reason: '${l.tag}.$k');
        }
      });

      test('is flagged as machine translation pending native review, never reviewed or certified', () {
        final rows = File('../tools/i18n/REVIEW_STATUS.csv').readAsLinesSync().where((r) => r.contains('lib/l10n/${_stem(l)}.arb'));
        expect(rows, isNotEmpty);
        for (final r in rows) {
          expect(r.split(',').any((c) => c == 'machine'), isTrue, reason: r);
          expect(r.contains('reviewed') && !r.contains('safety_strings_reviewed'), isFalse, reason: r);
        }
        expect(l.badge, isNot(LangBadge.original));
        expect((a['englishGovernsNote'] as String).length, greaterThan(10));
      });
    });
  }

  test('English safety flags: every instruction, disclaimer and distance is marked x-safety', () {
    for (final k in navKeys) {
      if (RegExp(r'^nav(Turn|Bear|Sharp|UTurn|TakeRamp|YouHave|Start(Walking|Driving)|HeadOut|Continue|Announce|SpokenDepart|SpokenRerou|Dist|DrivingDis|WalkingDis|SpeedCameras|SpeedLimit|NoRoadNearby|ErrTurnOn|ErrNotNear|TollRates)').hasMatch(k)) {
        expect((en['@$k'] as Map?)?['x-safety'], true, reason: k);
      }
    }
  });
}
