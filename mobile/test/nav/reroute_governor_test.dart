import 'package:bronx_curbwatch/core/nav/reroute_governor.dart';
import 'package:flutter_test/flutter_test.dart';

RerouteGovernor _g() => RerouteGovernor(baseM: 35, hardM: 80);
final _t0 = DateTime(2026, 12, 3, 12);
DateTime _at(int s) => _t0.add(Duration(seconds: s));

void main() {
  test('on the route: never off', () {
    final g = _g();
    for (var i = 0; i < 10; i++) {
      expect(g.offRoute(now: _at(i), crossM: 12, accuracyM: 8, speedMps: 12), isFalse);
    }
  });

  test('a single stray fix just past the threshold does not reroute (needs 3 moving-away fixes)', () {
    final g = _g();
    expect(g.offRoute(now: _at(0), crossM: 50, accuracyM: 8, speedMps: 12), isFalse);
    expect(g.offRoute(now: _at(1), crossM: 20, accuracyM: 8, speedMps: 12), isFalse, reason: 'back on the road clears it');
    expect(g.offRoute(now: _at(2), crossM: 50, accuracyM: 8, speedMps: 12), isFalse);
  });

  test('three consecutive suspect fixes that do not shrink confirm a deviation', () {
    final g = _g();
    expect(g.offRoute(now: _at(0), crossM: 45, accuracyM: 8, speedMps: 12), isFalse);
    expect(g.offRoute(now: _at(1), crossM: 55, accuracyM: 8, speedMps: 12), isFalse);
    expect(g.offRoute(now: _at(2), crossM: 66, accuracyM: 8, speedMps: 12), isTrue);
  });

  test('suspect fixes that shrink (converging back to the road) never confirm', () {
    final g = _g();
    for (final c in [70.0, 58.0, 47.0, 40.0]) {
      expect(g.offRoute(now: _at(0), crossM: c, accuracyM: 8, speedMps: 12), isFalse);
    }
  });

  test('beyond the hard threshold reroutes at once, even with poor-ish accuracy scaling', () {
    final g = _g();
    expect(g.offRoute(now: _at(0), crossM: 95, accuracyM: 8, speedMps: 12), isTrue);
    final g2 = _g();
    expect(g2.offRoute(now: _at(0), crossM: 95, accuracyM: 40, speedMps: 12), isFalse, reason: 'hard threshold grows to 3 x accuracy = 120 m');
  });

  test('accuracy worse than 60 m is ignored and clears suspicion', () {
    final g = _g();
    g.offRoute(now: _at(0), crossM: 45, accuracyM: 8, speedMps: 12);
    expect(g.offRoute(now: _at(1), crossM: 500, accuracyM: 90, speedMps: 12), isFalse);
    expect(g.offRoute(now: _at(2), crossM: 55, accuracyM: 8, speedMps: 12), isFalse, reason: 'suspicion restarted');
  });

  test('a stopped car is never suspect, but a huge jump still counts', () {
    final g = _g();
    for (var i = 0; i < 8; i++) {
      expect(g.offRoute(now: _at(i), crossM: 60, accuracyM: 8, speedMps: 0.2), isFalse);
    }
    expect(g.offRoute(now: _at(9), crossM: 150, accuracyM: 8, speedMps: 0.2), isTrue);
  });

  test('unknown speed is not treated as stopped', () {
    final g = _g();
    g.offRoute(now: _at(0), crossM: 45, accuracyM: 8);
    g.offRoute(now: _at(1), crossM: 55, accuracyM: 8);
    expect(g.offRoute(now: _at(2), crossM: 66, accuracyM: 8), isTrue);
  });

  test('threshold grows with speed (a fast car 40 m off is within one second of lane-width wander)', () {
    final g = _g();
    // speed 30 m/s -> thr = 45 m: 40 m is not even suspect
    for (var i = 0; i < 5; i++) {
      expect(g.offRoute(now: _at(i), crossM: 40, accuracyM: 5, speedMps: 30), isFalse);
    }
  });

  test('after a reroute, 20 s of hold: suspect fixes cannot reroute, a hard deviation can', () {
    final g = _g();
    g.rerouted(_at(0));
    for (var i = 1; i <= 4; i++) {
      expect(g.offRoute(now: _at(i * 3), crossM: 40.0 + i * 8, accuracyM: 8, speedMps: 12), isFalse);
    }
    expect(g.offRoute(now: _at(13), crossM: 100, accuracyM: 8, speedMps: 12), isTrue);
    final g2 = _g()..rerouted(_at(0));
    var fired = false;
    for (var i = 0; i < 6; i++) {
      fired = g2.offRoute(now: _at(21 + i), crossM: 50.0 + i * 5, accuracyM: 8, speedMps: 12) || fired;
    }
    expect(fired, isTrue, reason: 'after the hold, normal confirmation works again');
  });

  test('three reroutes inside two minutes freeze soft reroutes; only a hard deviation acts; the window clears', () {
    final g = _g();
    g.rerouted(_at(0));
    g.rerouted(_at(30));
    g.rerouted(_at(60));
    expect(g.frozenAt(_at(70)), isTrue);
    var fired = false;
    for (var i = 0; i < 6; i++) {
      fired = g.offRoute(now: _at(85 + i), crossM: 50.0 + i * 5, accuracyM: 8, speedMps: 12) || fired;
    }
    expect(fired, isFalse, reason: 'frozen: soft deviations do not reroute');
    expect(g.offRoute(now: _at(92), crossM: 120, accuracyM: 8, speedMps: 12), isTrue);
    expect(g.frozenAt(_at(200)), isFalse, reason: 'two minutes after the first reroute the window has cleared');
  });

  test('walking profile: slow walking (1.4 m/s) is not "stopped"', () {
    final g = RerouteGovernor(baseM: 22, hardM: 50, stoppedBelowMps: 0.3);
    expect(g.offRoute(now: _at(0), crossM: 30, accuracyM: 5, speedMps: 1.4), isFalse);
    expect(g.offRoute(now: _at(2), crossM: 36, accuracyM: 5, speedMps: 1.4), isFalse);
    expect(g.offRoute(now: _at(4), crossM: 42, accuracyM: 5, speedMps: 1.4), isTrue);
  });
}
