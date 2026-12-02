import 'nav_geo.dart';
import 'road_graph.dart';
import 'router.dart';
import 'street_names.dart';

enum TurnKind { depart, straight, slightRight, right, sharpRight, uTurn, sharpLeft, left, slightLeft, ramp, arrive }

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

  static TurnKind kindFor(double angle) {
    final a = angle.abs();
    if (a < 25) return TurnKind.straight;
    if (a < 55) return angle > 0 ? TurnKind.slightRight : TurnKind.slightLeft;
    if (a < 135) return angle > 0 ? TurnKind.right : TurnKind.left;
    if (a < 165) return angle > 0 ? TurnKind.sharpRight : TurnKind.sharpLeft;
    return TurnKind.uTurn;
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
      return StreetNames.isRamp(raw, rwType: s.rwType) ? 'the ramp' : StreetNames.speak(raw);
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

/// Wording and distance formatting (US units: feet under a tenth of a mile, then miles).
class NavText {
  const NavText._();

  static String distance(double m) {
    final ft = m / 0.3048;
    if (ft < 528) {
      final r = ft < 100 ? (ft / 10).round() * 10 : (ft / 50).round() * 50;
      return '${r < 10 ? 10 : r} ft';
    }
    final mi = m / 1609.344;
    return mi < 10 ? '${mi.toStringAsFixed(1)} mi' : '${mi.round()} mi';
  }

  static String duration(double s) {
    if (s < 45) return '<1 min';
    final min = (s / 60).round();
    if (min < 60) return '$min min';
    return '${min ~/ 60} h ${min % 60} min';
  }

  /// Short imperative: "Turn left onto East 149th Street".
  static String instruction(NavStep s, {bool walking = false}) {
    final onto = s.street.isEmpty ? '' : ' onto ${s.street}';
    switch (s.kind) {
      case TurnKind.depart:
        return s.street.isEmpty ? (walking ? 'Start walking' : 'Start driving') : 'Head out on ${s.street}';
      case TurnKind.straight:
        return s.street.isEmpty ? 'Continue straight' : 'Continue onto ${s.street}';
      case TurnKind.slightRight:
        return 'Bear right$onto';
      case TurnKind.slightLeft:
        return 'Bear left$onto';
      case TurnKind.right:
        return 'Turn right$onto';
      case TurnKind.left:
        return 'Turn left$onto';
      case TurnKind.sharpRight:
        return 'Make a sharp right$onto';
      case TurnKind.sharpLeft:
        return 'Make a sharp left$onto';
      case TurnKind.uTurn:
        return 'Make a U-turn';
      case TurnKind.ramp:
        return s.street.isEmpty ? 'Take the ramp' : 'Take the ramp to ${s.street}';
      case TurnKind.arrive:
        return 'You have arrived';
    }
  }

  /// "In 300 ft, turn left onto ...".
  static String announcement(NavStep s, double distM, {bool walking = false}) {
    final base = instruction(s, walking: walking);
    if (s.kind == TurnKind.arrive) return distM < 30 ? base : 'In ${distance(distM)}, ${base.toLowerCase()}';
    final lower = base[0].toLowerCase() + base.substring(1);
    return distM < 40 ? base : 'In ${distance(distM)}, $lower';
  }
}
