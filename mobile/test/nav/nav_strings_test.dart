import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/core/l10n/curb_locales.dart';
import 'package:bronx_curbwatch/core/nav/geocoder.dart';
import 'package:bronx_curbwatch/core/nav/maneuvers.dart';
import 'package:bronx_curbwatch/core/nav/nav_geo.dart';
import 'package:bronx_curbwatch/core/nav/nav_session.dart';
import 'package:bronx_curbwatch/core/nav/nav_strings.dart';
import 'package:bronx_curbwatch/core/nav/road_graph.dart';
import 'package:bronx_curbwatch/core/nav/router.dart';

NavStep step(TurnKind k, String street) => NavStep(kind: k, street: street, at: const LatLngPoint(40.85, -73.9), geomIndex: 0, alongM: 100, legM: 50, legS: 5);

void main() {
  final langs = [for (final l in CurbLocales.all) if (CurbLocales.isShipped(l) && l.tag != 'en') l];

  group('English is byte-identical to the original hard-coded text', () {
    test('every instruction', () {
      const st = 'East 149th Street';
      final want = {
        TurnKind.depart: ['Start driving', 'Head out on $st'],
        TurnKind.straight: ['Continue straight', 'Continue onto $st'],
        TurnKind.slightRight: ['Bear right', 'Bear right onto $st'],
        TurnKind.slightLeft: ['Bear left', 'Bear left onto $st'],
        TurnKind.right: ['Turn right', 'Turn right onto $st'],
        TurnKind.left: ['Turn left', 'Turn left onto $st'],
        TurnKind.sharpRight: ['Make a sharp right', 'Make a sharp right onto $st'],
        TurnKind.sharpLeft: ['Make a sharp left', 'Make a sharp left onto $st'],
        TurnKind.uTurn: ['Make a U-turn', 'Make a U-turn'],
        TurnKind.ramp: ['Take the ramp', 'Take the ramp to $st'],
        TurnKind.keepLeft: ['Keep left', 'Keep left onto $st'],
        TurnKind.keepRight: ['Keep right', 'Keep right onto $st'],
        TurnKind.arrive: ['You have arrived', 'You have arrived'],
      };
      for (final e in want.entries) {
        expect(NavText.instruction(step(e.key, '')), e.value[0], reason: '${e.key} bare');
        expect(NavText.instruction(step(e.key, st)), e.value[1], reason: '${e.key} street');
      }
      expect(NavText.instruction(step(TurnKind.depart, ''), walking: true), 'Start walking');
      expect(NavText.instruction(step(TurnKind.straight, Maneuvers.rampStreet)), 'Continue onto the ramp');
    });

    test('announcements, then-lines, departure, reroute, distances, durations', () {
      final left = step(TurnKind.left, 'East 149th Street');
      expect(NavText.announcement(left, 300), 'In 0.2 mi, turn left onto East 149th Street');
      expect(NavText.announcement(left, 30), 'Turn left onto East 149th Street');
      expect(NavText.announcement(step(TurnKind.arrive, ''), 100), 'In 350 ft, you have arrived');
      expect(NavText.announcement(step(TurnKind.arrive, ''), 20), 'You have arrived');
      expect(NavText.thenLine(left), 'Then turn left onto east 149th street', reason: 'English has always lower-cased the whole phrase');
      expect(NavText.departure(step(TurnKind.depart, 'Grand Concourse'), left), 'Head out on Grand Concourse, then in 350 ft, turn left onto east 149th street');
      expect(NavText.departure(step(TurnKind.depart, 'Grand Concourse'), null), 'Head out on Grand Concourse');
      expect(NavText.rerouted(null), 'Rerouting. ');
      expect(NavText.rerouted(left), 'Rerouting. In 350 ft, turn left onto East 149th Street');
      expect(NavText.distance(30), '100 ft');
      expect(NavText.distance(2), '10 ft');
      expect(NavText.distance(200), '0.1 mi');
      expect(NavText.distance(1609), '1.0 mi');
      expect(NavText.distance(40000), '25 mi');
      expect(NavText.duration(30), '<1 min');
      expect(NavText.duration(600), '10 min');
      expect(NavText.duration(3900), '1 h 5 min');
    });

    test('notices, errors, notification text and toll labels', () {
      final e = NavStrings.english;
      expect(e.rerouting, 'Rerouting');
      expect(e.noRouteFound, 'No route found');
      expect(e.noRoadNearby, 'No road nearby: head to a street');
      expect(e.noRouteFromHere, 'No route from here');
      expect(e.errTurnOnLocation, 'Turn on location to get directions from where you are.');
      expect(e.errNoDriveRoute('X'), 'No driving route found to X.');
      expect(e.errNoWalkRoute('X'), startsWith('No walking route to X. A river or highway may be in the way (Staten Island'));
      expect(e.notificationTitle, 'Navigation active');
      expect(e.notificationText, 'Using your location for turn-by-turn guidance.');
      expect(e.notificationChannel, 'Navigation guidance');
      expect(e.tollItemLabel('Congestion toll (peak)'), 'Congestion toll (peak)');
      expect(e.tollItemLabel('Tunnel credit'), 'Tunnel credit');
      expect(e.tollItemLabel('Triborough Bridge'), 'Triborough Bridge');
      expect(e.tollsTotal(r'$6.94', e.payEzpass), r'Tolls $6.94 (E-ZPass)');
      expect(e.cheaperWay('no tolls', 'about the same time'), 'Cheaper way: no tolls, about the same time');
      expect(e.summaryArrive('12 min · 4.2 mi', '3:05 PM'), '12 min · 4.2 mi · arrive 3:05 PM');
      expect(e.arriveEtaStreet('3:05 PM', 'Grand Concourse'), 'Arrive 3:05 PM · Grand Concourse');
      expect(e.speedLimitSemantics(25), 'Speed limit 25 miles per hour');
    });
  });

  group('one NavText turn and one arrival per language', () {
    final english = NavStrings.english;
    for (final l in langs) {
      test(l.tag, () {
        final st = NavStrings.forTag(l.tag);
        final left = step(TurnKind.left, 'East 149th Street');
        final turn = NavText.instruction(left, strings: st);
        expect(turn, contains('East 149th Street'), reason: 'street names are data and pass through');
        expect(turn, isNot(NavText.instruction(left, strings: english)));
        final ann = NavText.announcement(left, 300, strings: st);
        expect(ann, contains(NavText.distance(300, strings: st)));
        expect(ann, contains('East 149th Street'), reason: 'only the first letter is lower-cased, the street keeps its capitals');
        expect(ann, isNot(NavText.announcement(left, 300, strings: english)));
        final arrive = NavText.instruction(step(TurnKind.arrive, ''), strings: st);
        expect(arrive, isNot('You have arrived'));
        expect(NavText.announcement(step(TurnKind.arrive, ''), 20, strings: st), arrive);
        expect(NavText.announcement(step(TurnKind.arrive, ''), 200, strings: st), isNot(arrive));
        expect(NavText.thenLine(left, strings: st), contains('East 149th Street'));
        expect(NavText.departure(step(TurnKind.depart, 'Grand Concourse'), left, strings: st), allOf(contains('Grand Concourse'), contains('East 149th Street')));
        expect(NavText.instruction(step(TurnKind.ramp, Maneuvers.rampStreet), strings: st), isNot(contains('the ramp')));
        expect(NavText.instruction(step(TurnKind.straight, Maneuvers.rampStreet), strings: st), contains(st.theRamp));
        expect(NavText.duration(3900, strings: st), contains('5'));
        expect(NavText.duration(30, strings: st), isNotEmpty);
      });
    }

    test('every instruction kind is non-empty, translated and carries the street', () {
      for (final l in langs) {
        final st = NavStrings.forTag(l.tag);
        for (final k in TurnKind.values) {
          final bare = st.turn(k, '');
          final named = st.turn(k, 'Grand Concourse');
          expect(bare.trim(), isNotEmpty, reason: '${l.tag} $k');
          expect(bare, isNot(english.turn(k, '')), reason: '${l.tag} $k is still English');
          if (k != TurnKind.uTurn && k != TurnKind.arrive) expect(named, contains('Grand Concourse'), reason: '${l.tag} $k');
        }
        expect(st.turn(TurnKind.depart, '', walking: true), isNot(st.turn(TurnKind.depart, '')), reason: '${l.tag} walking vs driving');
      }
    });

    test('plural and number forms render correctly', () {
      final ru = NavStrings.forTag('ru');
      expect(ru.feet(10), '10 футов');
      expect(ru.feet(22), '22 фута');
      expect(ru.feet(150), '150 футов');
      expect(ru.milesWhole(21), '21 миля');
      expect(ru.milesWhole(12), '12 миль');
      expect(ru.speedLimitSemantics(25), contains('25 миль'));
      expect(ru.speedLimitSemantics(22), contains('22 мили'));
      expect(NavStrings.forTag('es').feet(1), '1 pie');
      expect(NavStrings.forTag('es').speedLimitSemantics(25), contains('25 millas'));
      expect(NavStrings.forTag('fr').milesWhole(1), '1 mille');
      expect(NavStrings.forTag('zh-Hans').feet(300), '300 英尺');
      expect(NavStrings.forTag('ko').milesDecimal('0.3'), '0.3마일');
    });

    test('toll labels created in English are shown in the language, crossing names are not touched', () {
      for (final l in langs) {
        final st = NavStrings.forTag(l.tag);
        expect(st.tollItemLabel('Congestion toll (peak)'), isNot('Congestion toll (peak)'), reason: l.tag);
        expect(st.tollItemLabel('Congestion toll (overnight)'), isNot(st.tollItemLabel('Congestion toll (peak)')), reason: l.tag);
        expect(st.tollItemLabel('Tunnel credit'), isNot('Tunnel credit'), reason: l.tag);
        expect(st.tollItemLabel('Verrazzano-Narrows Bridge'), 'Verrazzano-Narrows Bridge');
      }
    });

    test('foreground notification text follows the language', () {
      for (final l in langs) {
        final st = NavStrings.forTag(l.tag);
        if (l.tag != 'fr') expect(st.notificationTitle, isNot(english.notificationTitle), reason: l.tag); // French "Navigation active" is correct as is
        expect(st.notificationText, isNot(english.notificationText), reason: l.tag);
        expect(st.notificationChannel, isNot(english.notificationChannel), reason: l.tag);
      }
    });
  });

  group('a real drive is spoken with the same strings the screen shows', () {
    late RoadGraph g;
    late Geocoder geo;
    late Router router;
    setUpAll(() {
      g = RoadGraph.fromBytes(File('assets/nav/nyc_roads.cwg').readAsBytesSync());
      geo = Geocoder(g);
      router = Router(g);
    });

    List<String> driveSaying(NavStrings? strings) {
      final a = geo.snapFor(geo.search('E 149 St & Grand Concourse').first)!;
      final b = geo.snapFor(geo.search('E 188 St & Grand Concourse').first)!;
      final said = <String>[];
      final s = NavSession(graph: g, router: router, speak: said.add, strings: strings);
      expect(s.start(a, b), isTrue);
      final geom = s.plan!.geometry;
      // walk the geometry in 25 m hops
      var carry = 0.0;
      void feed(LatLngPoint p) => s.onPosition(p.lat, p.lng, speedMps: 11, accuracyM: 5);
      feed(geom.first);
      for (var i = 1; i < geom.length && s.state != NavState.arrived; i++) {
        var from = geom[i - 1];
        var d = metersBetween(from.lat, from.lng, geom[i].lat, geom[i].lng);
        while (carry + d >= 25 && s.state != NavState.arrived) {
          final t = (25 - carry) / d;
          from = LatLngPoint(from.lat + (geom[i].lat - from.lat) * t, from.lng + (geom[i].lng - from.lng) * t);
          feed(from);
          d = metersBetween(from.lat, from.lng, geom[i].lat, geom[i].lng);
          carry = 0;
        }
        carry += d;
      }
      if (s.state != NavState.arrived) feed(geom.last);
      expect(s.state, NavState.arrived);
      return said;
    }

    test('English default is unchanged', () {
      final said = driveSaying(null);
      expect(said.first, startsWith('Head out'));
      expect(said.last, 'You have arrived');
      expect(driveSaying(NavStrings.english), said);
    });

    for (final l in langs) {
      test('${l.tag}: first prompt, turns and the arrival are in the language', () {
        final st = NavStrings.forTag(l.tag);
        final said = driveSaying(st);
        expect(said.last, st.youHaveArrived);
        expect(said.first, isNot(startsWith('Head out')));
        expect(said.length, greaterThan(3));
        for (final t in said) {
          for (final en in const ['Turn left', 'Turn right', 'Continue', 'Head out', 'You have arrived', 'In ']) {
            expect(t, isNot(contains(en)), reason: '${l.tag}: "$t" still has English "$en"');
          }
        }
      });
    }
  });

  group('no hard-coded English sentences in the mapped navigation sources', () {
    const sources = [
      'lib/core/nav/maneuvers.dart',
      'lib/core/nav/nav_session.dart',
      'lib/core/nav/foreground_location.dart',
      'lib/core/nav/nav_strings.dart',
      'lib/features/nav/nav_screen.dart',
      'lib/features/nav/nav_controller.dart',
    ];
    // The ramp marker is data (swapped for a translated word at display time), the one English literal allowed.
    String code(String path) => [
          for (final line in File(path).readAsLinesSync())
            if (!line.trimLeft().startsWith('//') && !line.contains("static const rampStreet = 'the ramp';")) line.replaceFirst(RegExp(r'\s//\s.*$'), ''),
        ].join('\n');

    test('no English navigation text from the ARB appears as a literal', () {
      final en = RegExp(r'"(nav\w+)": "((?:[^"\\]|\\.)*)"');
      final values = [for (final m in en.allMatches(File('lib/l10n/app_en.arb').readAsStringSync())) m.group(2)!];
      expect(values.length, greaterThan(60));
      for (final path in sources) {
        final src = code(path);
        for (final v in values) {
          // fragments between ICU placeholders and plural wrappers, long enough to be words rather than punctuation
          for (final frag in v.split(RegExp(r'\{[^}]*\}|\{|\}|plural,|other|=1')).map((f) => f.trim()).where((f) => f.length >= 3)) {
            expect(src.contains("'$frag'") || src.contains('"$frag"') || src.contains("'$frag ") || src.contains(" $frag'") || (frag.length > 8 && RegExp('(?<![A-Za-z])${RegExp.escape(frag)}(?![A-Za-z])').hasMatch(src)), isFalse,
                reason: '$path still contains the English text "$frag"');
          }
        }
      }
    });

    test('no capitalised multi-word English string literal remains', () {
      final literal = RegExp(r'''(['"])([A-Z][a-z]+ [^'"]*)\1''');
      for (final path in sources) {
        for (final m in literal.allMatches(code(path))) {
          fail('$path: hard-coded English text "${m.group(2)}"');
        }
      }
    });
  });
}
