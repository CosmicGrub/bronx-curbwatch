import 'dart:async';

import 'package:bronx_curbwatch/core/l10n/curb_l10n.dart';
import 'package:bronx_curbwatch/core/l10n/curb_locales.dart';
import 'package:bronx_curbwatch/core/location/pinpoint_engine.dart';
import 'package:flutter_test/flutter_test.dart';

PinpointSample s(double lat, double lng, double acc, DateTime t, {double? h}) =>
    PinpointSample(lat: lat, lng: lng, accuracyM: acc, time: t, headingDeg: h);

void main() {
  final now = DateTime.utc(2026, 12, 1, 12);

  test('one tight fresh reading is exact', () {
    final r = PinpointEngine.best([s(40.82, -73.91, 5, now)], now)!;
    expect(r.quality, PinpointQuality.exact);
    expect(r.accuracyM, 5);
    expect(r.zoom, 18.5);
  });

  test('picks the tight readings and weights them over a loose one', () {
    final r = PinpointEngine.best([
      s(40.8200, -73.9100, 4, now),
      s(40.8200, -73.9100, 5, now),
      s(40.8300, -73.9200, 60, now), // loose reading far away must not drag the answer
    ], now)!;
    expect((r.lat - 40.82).abs() < 1e-4, isTrue);
    expect(r.samples, 2);
    expect(r.accuracyM, greaterThanOrEqualTo(2.8)); // never claims much better than the best single reading
  });

  test('an old cached position is flagged stale, never live', () {
    final old = now.subtract(const Duration(hours: 3));
    final r = PinpointEngine.best([s(40.82, -73.91, 4, old)], now)!;
    expect(r.isStale, isTrue);
    expect(PinpointEngine.describe(r), contains('older position'));
  });

  test('a fresh reading beats a better but old one', () {
    final old = now.subtract(const Duration(minutes: 10));
    final r = PinpointEngine.best([s(40.80, -73.90, 3, old), s(40.82, -73.91, 12, now)], now)!;
    expect((r.lat - 40.82).abs() < 1e-6, isTrue);
    expect(r.quality, PinpointQuality.good);
  });

  test('invalid readings are ignored', () {
    expect(PinpointEngine.best([s(0, 0, 5, now), s(double.nan, -73.9, 5, now), s(40.8, -73.9, -1, now), s(95, -73.9, 5, now)], now), isNull);
  });

  test('quality bands and zoom follow accuracy', () {
    expect(PinpointEngine.qualityFor(8, ageSeconds: 1), PinpointQuality.exact);
    expect(PinpointEngine.qualityFor(20, ageSeconds: 1), PinpointQuality.good);
    expect(PinpointEngine.qualityFor(50, ageSeconds: 1), PinpointQuality.rough);
    expect(PinpointEngine.qualityFor(51, ageSeconds: 1), PinpointQuality.poor);
    expect(PinpointEngine.qualityFor(5, ageSeconds: 61), PinpointQuality.stale);
    expect(PinpointEngine.zoomForAccuracy(30), 17);
    expect(PinpointEngine.zoomForAccuracy(200), 16);
  });

  test('heading comes from the newest moving sample', () {
    final r = PinpointEngine.best([s(40.82, -73.91, 6, now.subtract(const Duration(seconds: 3)), h: 90), s(40.82, -73.91, 6, now, h: 270)], now)!;
    expect(r.headingDeg, 270);
  });

  test('gather stops early once a sample is accurate enough', () async {
    final c = StreamController<PinpointSample>();
    final f = PinpointEngine.gather(c.stream, limit: const Duration(seconds: 5));
    c.add(s(40.82, -73.91, 40, now));
    c.add(s(40.82, -73.91, 6, now));
    c.add(s(40.82, -73.91, 3, now)); // arrives after the target was met
    final out = await f.timeout(const Duration(seconds: 2));
    expect(out.length, greaterThanOrEqualTo(2));
    await c.close();
  });

  test('gather returns what it has at the time limit', () async {
    final c = StreamController<PinpointSample>();
    final f = PinpointEngine.gather(c.stream, limit: const Duration(milliseconds: 150));
    c.add(s(40.82, -73.91, 35, now));
    final out = await f;
    expect(out.single.accuracyM, 35);
    await c.close();
  });

  test('failure messages are plain and distinct', () {
    final all = PinpointFailure.values.map(PinpointEngine.describeFailure).toSet();
    expect(all.length, PinpointFailure.values.length);
  });

  group('messages (typed, translated, numbers stay right)', () {
    PinpointResult res(double acc, {int age = 1, PinpointQuality? q}) => PinpointResult(
        lat: 40.82, lng: -73.91, accuracyM: acc, quality: q ?? PinpointEngine.qualityFor(acc, ageSeconds: age), ageSeconds: age, samples: 1);

    test('messageFor carries the kind and whole numbers, not text', () {
      expect(PinpointEngine.messageFor(res(5)), const PinpointMessage(PinpointMessageKind.here, ft: 16, m: 5));
      expect(PinpointEngine.messageFor(res(20)).kind, PinpointMessageKind.here);
      expect(PinpointEngine.messageFor(res(35)), const PinpointMessage(PinpointMessageKind.rough, ft: 115, m: 35));
      expect(PinpointEngine.messageFor(res(80)), const PinpointMessage(PinpointMessageKind.weak, ft: 262, m: 80));
      expect(PinpointEngine.messageFor(res(5, age: 125)), const PinpointMessage(PinpointMessageKind.stale, seconds: 125));
      expect(PinpointEngine.failureMessage(PinpointFailure.noFix).kind, PinpointMessageKind.failNoFix);
    });

    test('English wording is exactly what the app said before translations', () {
      CurbL10n.configure('');
      expect(PinpointEngine.describe(res(5)), 'You are here, within about 16 ft (5 m).');
      expect(PinpointEngine.describe(res(35)), 'Rough position, within about 115 ft (35 m). Move into the open and tap again for a better fix.');
      expect(PinpointEngine.describe(res(80)), 'Weak signal: the position could be off by 262 ft (80 m). Move into the open and tap again.');
      expect(PinpointEngine.describe(res(5, age: 125)), 'This is an older position (125s old), not your live location. Tap again once the signal returns.');
      expect(PinpointEngine.describeFailure(PinpointFailure.serviceOff), 'Location is turned off on this phone. Turn it on, then tap the locate button.');
      expect(const PinpointMessage(PinpointMessageKind.finding).text(CurbL10n.t), 'Finding your exact position…');
      expect(const PinpointMessage(PinpointMessageKind.followOn).text(CurbL10n.t), 'Following your position. Drag the map to stop.');
      expect(const PinpointMessage(PinpointMessageKind.followOff).text(CurbL10n.t), 'Stopped following your position.');
    });

    final shipped = [for (final l in CurbLocales.all) if (CurbLocales.isShipped(l) && l.tag != 'en') l];
    test('every shipped language renders every message with the right numbers and no leftover placeholders', () {
      expect(shipped.length, 6);
      final msgs = [
        for (final k in PinpointMessageKind.values) PinpointMessage(k, ft: 262, m: 80, seconds: 125),
      ];
      for (final l in shipped) {
        final t = CurbL10n.forTag(l.tag);
        final seen = <String>{};
        for (final m in msgs) {
          final out = m.text(t);
          expect(out.trim(), isNotEmpty, reason: '${l.tag} ${m.kind}');
          expect(out, isNot(contains('{')), reason: '${l.tag} ${m.kind} has an unfilled placeholder');
          expect(out, isNot(contains('}')), reason: '${l.tag} ${m.kind}');
          expect(out, isNot(m.text(CurbL10n.forTag('en'))), reason: '${l.tag} ${m.kind} is still English');
          if (m.kind == PinpointMessageKind.here || m.kind == PinpointMessageKind.rough || m.kind == PinpointMessageKind.weak) {
            expect(out, contains('262'), reason: '${l.tag} ${m.kind} feet');
            expect(out, contains('80'), reason: '${l.tag} ${m.kind} metres');
          }
          if (m.kind == PinpointMessageKind.stale) expect(out, contains('125'), reason: '${l.tag} seconds');
          seen.add(out);
        }
        expect(seen.length, msgs.length, reason: '${l.tag}: every message is distinct');
      }
    });

    test('describe follows the app language when none is passed', () {
      CurbL10n.configure('es');
      addTearDown(() => CurbL10n.configure(''));
      expect(PinpointEngine.describe(res(5)), contains('16 pies'));
      expect(PinpointEngine.describe(res(5), l: CurbL10n.forTag('en')), contains('16 ft'));
    });
  });
}
