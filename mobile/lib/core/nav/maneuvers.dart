import 'nav_geo.dart';
import 'nav_strings.dart';
import 'road_graph.dart';
import 'router.dart';
import 'street_names.dart';

enum TurnKind { depart, straight, slightRight, right, sharpRight, uTurn, sharpLeft, left, slightLeft, ramp, arrive, keepLeft, keepRight }

/// One instruction: what to do at [at], and how far it is from the previous instruction.
class NavStep {
  const NavStep({
    required this.kind,
    required this.street,
    required this.at,
    required this.geomIndex,
    required this.alongM,
    required this.legM,
    required this.legS,
  });

  final TurnKind kind;

  /// Street you end up on after the manoeuvre (speakable form, e.g. "East 149th Street"); "the ramp" for ramps.
  final String street;
  final LatLngPoint at;

  /// Index into [RoutePlan.geometry] where the manoeuvre happens.
  final int geomIndex;

  /// Distance from the route start to the manoeuvre.
  final double alongM;

  /// Length of the stretch that FOLLOWS this manoeuvre, up to the next one.
  final double legM;
  final double legS;
}

class Maneuvers {
  const Maneuvers._();

  /// Marker stored in [NavStep.street] for a ramp. It is data, not display text: [NavText] swaps it for the word in the
  /// active language, so a step built once can be spoken in any language.
  static const rampStreet = 'the ramp';

  static TurnKind kindFor(double angle) {
    final a = angle.abs();
    if (a < 25) return TurnKind.straight;
    if (a < 55) return angle > 0 ? TurnKind.slightRight : TurnKind.slightLeft;
    if (a < 135) return angle > 0 ? TurnKind.right : TurnKind.left;
    if (a < 165) return angle > 0 ? TurnKind.sharpRight : TurnKind.sharpLeft;
    return TurnKind.uTurn;
  }

  /// Fork test at the junction where the route goes from edge [a] onto edge [b]. Returns -1 when the chosen branch is the LEFT
  /// of two near-parallel ways, +1 when it is the RIGHT one, 0 when it is not a fork. A fork needs another legal way out
  /// that leaves within [forkGapDeg] of the chosen branch, with both branches close to straight ahead; an ordinary
  /// grid crossing (branches about 90 degrees apart) never qualifies. The graph only lists legal directions, so a wrong-way
  /// branch cannot make a false fork. Left exits on NYC expressways are the reason: an unprompted driver takes the wrong one.
  static int forkSide(RoadGraph g, int a, int b) {
    const forkGapDeg = 35.0;
    const aheadDeg = 60.0;
    final node = g.eTo[a];
    final angB = turnAngle(g.eEndBearing[a], g.eStartBearing[b]);
    if (angB.abs() >= aheadDeg) return 0;
    final bIsRamp = g.segs[g.eSeg[b]].rwType == 9;
    final bKey = g.nameKeyOfIdx(g.segs[g.eSeg[b]].nameIdx);
    double? nearest;
    var onLeft = false, onRight = false;
    for (final f in g.outEdges[node]) {
      if (f == b) continue;
      if (g.eTo[f] == g.eFrom[a]) continue; // the way back
      if (g.eTo[f] == g.eTo[b]) continue; // a duplicate of the same way
      // An exit ramp beside the road you stay on is not a fork (passing every exit would be noise; taking one is its own
      // "take the ramp" step). Only ways of the same kind compete: road against road, ramp against ramp.
      if ((g.segs[g.eSeg[f]].rwType == 9) != bIsRamp) continue;
      // A second carriageway or service lane of the very road we are on (same name) is not a different way to go.
      if (g.nameKeyOfIdx(g.segs[g.eSeg[f]].nameIdx) == bKey) continue;
      final angF = turnAngle(g.eEndBearing[a], g.eStartBearing[f]);
      if (angF.abs() >= aheadDeg) continue;
      if ((angB - angF).abs() >= forkGapDeg) continue;
      if ((angB - angF).abs() < 1) return 0; // same bearing: left and right cannot be told apart, so say nothing
      if (angF < angB) {
        onLeft = true;
      } else {
        onRight = true;
      }
      if (nearest == null || (angB - angF).abs() < (angB - nearest).abs()) nearest = angF;
    }
    if (nearest == null) return 0;
    if (onLeft && onRight) return 0; // the middle road of three: straight on, not "keep"
    return angB < nearest ? -1 : 1;
  }

  /// Turn a route into spoken-style steps. Consecutive pieces of the same street merge into one leg; a change of street name
  /// while going straight gives "Continue onto ...".
  static List<NavStep> build(RoadGraph g, RoutePlan plan, {double secondsPerMeter = 0}) {
    final edges = plan.edges;
    if (edges.isEmpty) return const [];
    final steps = <NavStep>[];

    String nameFor(int e) {
      final s = g.segs[g.eSeg[e]];
      final raw = g.names[s.nameIdx];
      return StreetNames.isRamp(raw, rwType: s.rwType) ? rampStreet : StreetNames.speak(raw);
    }

    final starts = plan.edgeGeomStart;

    steps.add(_mk(plan, TurnKind.depart, nameFor(edges.first), 0, 0));
    for (var i = 1; i < edges.length; i++) {
      final a = edges[i - 1], b = edges[i];
      final angle = turnAngle(g.eEndBearing[a], g.eStartBearing[b]);
      final sa = g.segs[g.eSeg[a]], sb = g.segs[g.eSeg[b]];
      final same = sa.nameIdx == sb.nameIdx || g.nameKeyOfIdx(sa.nameIdx) == g.nameKeyOfIdx(sb.nameIdx);
      final rampEntry = StreetNames.isRamp(g.names[sb.nameIdx], rwType: sb.rwType) && !StreetNames.isRamp(g.names[sa.nameIdx], rwType: sa.rwType);
      final kind = kindFor(angle);
      // Only where the road changes name: staying on the same road past a side road or exit needs no cue.
      final fork = (!same && !rampEntry) ? forkSide(g, a, b) : 0;
      if (fork != 0 && (kind == TurnKind.straight || kind == TurnKind.slightLeft || kind == TurnKind.slightRight)) {
        steps.add(_mk(plan, fork < 0 ? TurnKind.keepLeft : TurnKind.keepRight, nameFor(b), starts[i], 0));
        continue;
      }
      final bothRamps = StreetNames.isRamp(g.names[sb.nameIdx], rwType: sb.rwType) && StreetNames.isRamp(g.names[sa.nameIdx], rwType: sa.rwType);
      if (bothRamps && (kind == TurnKind.straight || kind == TurnKind.slightLeft || kind == TurnKind.slightRight)) continue;
      if (same && kind == TurnKind.straight) continue; // still the same street
      if (!same && kind == TurnKind.straight && !rampEntry) {
        steps.add(_mk(plan, TurnKind.straight, nameFor(b), starts[i], 0));
        continue;
      }
      // staying on the same street through a bend that is not a real turn
      if (same && (kind == TurnKind.slightLeft || kind == TurnKind.slightRight)) continue;
      if (rampEntry) {
        // "Take the ramp to X": name the first ordinary street after the ramp, so the driver knows which one it is.
        var to = '';
        for (var j = i; j < edges.length; j++) {
          final sj = g.segs[g.eSeg[edges[j]]];
          if (!StreetNames.isRamp(g.names[sj.nameIdx], rwType: sj.rwType)) {
            to = StreetNames.speak(g.names[sj.nameIdx]);
            break;
          }
        }
        steps.add(_mk(plan, TurnKind.ramp, to, starts[i], 0));
        continue;
      }
      steps.add(_mk(plan, kind, nameFor(b), starts[i], 0));
    }
    steps.add(_mk(plan, TurnKind.arrive, '', plan.geometry.length - 1, 0));

    // fill in leg lengths
    final out = <NavStep>[];
    final total = plan.distanceM;
    for (var i = 0; i < steps.length; i++) {
      final s = steps[i];
      final nextAlong = i + 1 < steps.length ? steps[i + 1].alongM : total;
      final leg = (nextAlong - s.alongM).clamp(0.0, double.infinity);
      out.add(NavStep(
        kind: s.kind,
        street: s.street,
        at: s.at,
        geomIndex: s.geomIndex,
        alongM: s.alongM,
        legM: leg,
        legS: total > 0 ? plan.timeS * leg / total : 0,
      ));
    }
    return out;
  }

  static NavStep _mk(RoutePlan plan, TurnKind kind, String street, int geomIndexHint, int unused) {
    final idx = geomIndexHint.clamp(0, plan.geometry.length - 1);
    return NavStep(
      kind: kind,
      street: street,
      at: plan.geometry[idx],
      geomIndex: idx,
      alongM: plan.cumulativeM[idx],
      legM: 0,
      legS: 0,
    );
  }
}

/// Wording and distance formatting (US units: feet under a tenth of a mile, then miles). All words come from [NavStrings]
/// (English unless another language is injected), so the screen and the voice read the same text.
class NavText {
  const NavText._();

  static String distance(double m, {NavStrings? strings}) {
    final st = strings ?? NavStrings.english;
    final ft = m / 0.3048;
    if (ft < 528) {
      final r = ft < 100 ? (ft / 10).round() * 10 : (ft / 50).round() * 50;
      return st.feet(r < 10 ? 10 : r);
    }
    final mi = m / 1609.344;
    return mi < 10 ? st.milesDecimal(mi.toStringAsFixed(1)) : st.milesWhole(mi.round());
  }

  static String duration(double s, {NavStrings? strings}) {
    final st = strings ?? NavStrings.english;
    if (s < 45) return st.underMinute;
    final min = (s / 60).round();
    if (min < 60) return st.minutes(min);
    return st.hoursMinutes(min ~/ 60, min % 60);
  }

  /// A street as shown or spoken: the ramp marker becomes "the ramp" in the active language, names pass through.
  static String street(String s, {NavStrings? strings}) => s == Maneuvers.rampStreet ? (strings ?? NavStrings.english).theRamp : s;

  /// Short imperative: "Turn left onto East 149th Street".
  static String instruction(NavStep s, {bool walking = false, NavStrings? strings}) {
    final st = strings ?? NavStrings.english;
    return st.turn(s.kind, street(s.street, strings: st), walking: walking);
  }

  /// "In 300 ft, turn left onto ...".
  static String announcement(NavStep s, double distM, {bool walking = false, NavStrings? strings}) {
    final st = strings ?? NavStrings.english;
    final base = instruction(s, walking: walking, strings: st);
    final near = s.kind == TurnKind.arrive ? 30 : 40;
    return distM < near ? base : st.announceAhead(distance(distM, strings: st), st.lowerFirst(base, keep: street(s.street, strings: st)));
  }

  /// "Then turn left onto ..." (second line of the guidance card).
  static String thenLine(NavStep s, {bool walking = false, NavStrings? strings}) {
    final st = strings ?? NavStrings.english;
    return st.then(st.lead(instruction(s, walking: walking, strings: st), keep: street(s.street, strings: st)));
  }

  /// First spoken prompt: the departure instruction, then the first turn when there is one.
  static String departure(NavStep first, NavStep? next, {bool walking = false, NavStrings? strings}) {
    final st = strings ?? NavStrings.english;
    final head = instruction(first, walking: walking, strings: st);
    if (next == null) return head;
    return st.spokenDepartThen(head, st.lead(announcement(next, next.alongM, walking: walking, strings: st), keep: street(next.street, strings: st)));
  }

  /// Spoken after an off-route reroute: "Rerouting. In 300 ft, turn left ...".
  static String rerouted(NavStep? next, {bool walking = false, NavStrings? strings}) {
    final st = strings ?? NavStrings.english;
    return st.spokenRerouting(next == null ? '' : announcement(next, next.alongM, walking: walking, strings: st));
  }
}
