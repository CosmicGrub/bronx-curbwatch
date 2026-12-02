import 'dart:typed_data';

import 'road_graph.dart';
import 'router.dart';

/// What is being driven. Cars route exactly as before; trucks add NYC truck-network rules and a vertical-clearance check.
enum VehicleKind { car, truck }

/// The vehicle the route is for. Holds dimensions only; never a plate or any other identifier.
///
/// Honest limits: only [heightFt] is enforced (against known structure clearances). [lengthFt] and [weightTons] are kept so
/// the screen can show them, but no length, width or weight limit is checked: the city's weight and width limits are free
/// text on the truck-route data and are not enforced here.
class VehicleProfile {
  const VehicleProfile._(this.kind, this.heightFt, this.lengthFt, this.weightTons, this.marginFt);

  /// The default: a passenger car. Routing is unchanged.
  static const VehicleProfile car = VehicleProfile._(VehicleKind.car, null, null, null, 0);

  /// New York State's legal maximum vehicle height is 13 ft 6 in.
  static const double legalMaxHeightFt = 13.5;

  /// A truck. [heightFt] is the full height with any roof gear or load (the number that has to clear a bridge).
  /// [marginFt] is added to it before comparing with a clearance (default 6 in), because posted and measured values
  /// disagree and road surfaces get resurfaced.
  factory VehicleProfile.truck({required double heightFt, double? lengthFt, double? weightTons, double marginFt = 0.5}) {
    if (!(heightFt >= 6 && heightFt <= 16)) {
      throw ArgumentError.value(heightFt, 'heightFt', 'truck height must be between 6 and 16 feet');
    }
    if (marginFt < 0 || marginFt > 3) throw ArgumentError.value(marginFt, 'marginFt', 'margin must be between 0 and 3 feet');
    return VehicleProfile._(VehicleKind.truck, heightFt, lengthFt, weightTons, marginFt);
  }

  final VehicleKind kind;
  final double? heightFt;
  final double? lengthFt;
  final double? weightTons;
  final double marginFt;

  bool get isTruck => kind == VehicleKind.truck;

  /// A structure with a clearance below this (feet) is treated as impassable. Null for a car.
  double? get requiredClearanceFt => isTruck ? heightFt! + marginFt : null;

  String label() => isTruck ? 'Truck ${_ftIn(heightFt!)}' : 'Car';

  static String _ftIn(double ft) {
    var f = ft.floor();
    var i = ((ft - f) * 12).round();
    if (i == 12) {
      f += 1;
      i = 0;
    }
    return "$f'$i\"";
  }

  @override
  bool operator ==(Object other) =>
      other is VehicleProfile && other.kind == kind && other.heightFt == heightFt && other.lengthFt == lengthFt && other.weightTons == weightTons && other.marginFt == marginFt;

  @override
  int get hashCode => Object.hash(kind, heightFt, lengthFt, weightTons, marginFt);
}

/// How well a vehicle route honours the rules that apply to it.
enum VehicleRouteStatus {
  /// Every rule that applies was kept (always the case for a car that has a route).
  honoured,

  /// A route exists but it leaves the designated truck network somewhere other than the first and last stretch. It still
  /// clears every KNOWN low structure. The caller must show [VehicleRouteResult.notes].
  offNetwork,

  /// The only ways there pass under a structure whose known clearance is below the truck's height. No plan is returned.
  noClearRoute,

  /// No route at all.
  noRoute,
}

class VehicleRouteResult {
  const VehicleRouteResult({required this.plan, required this.status, this.notes = const [], this.offNetworkM = 0, this.blockers = const []});
  final RoutePlan? plan;
  final VehicleRouteStatus status;

  /// Plain-language lines for the driver.
  final List<String> notes;

  /// Metres driven on streets that are not designated truck routes (excluding nothing: the whole route).
  final double offNetworkM;

  /// Names of the low structures that make [VehicleRouteStatus.noClearRoute].
  final List<String> blockers;

  bool get honoured => status == VehicleRouteStatus.honoured;
  bool get hasPlan => plan != null;
}

/// Per-trip facts the truck rules need: which boroughs the trip starts and ends in, and the non-route streets near the origin and
/// destination where a truck may legally leave the network (NYC rule: leave the truck route at the nearest intersection to
/// the destination, and return by the most direct way).
class TruckTripRules {
  TruckTripRules(this.endBoroughs, this.zone);

  /// Boroughs (1..5) where the trip begins or ends. Local and limited-local routes may only be used in these; elsewhere only
  /// through routes may be used.
  final Set<int> endBoroughs;

  /// Segments of non-designated streets within [zoneM] of the origin or destination.
  final Set<int> zone;

  static const double zoneM = 3000;

  static TruckTripRules forTrip(RoadGraph g, NodeSegs nodeSegs, Snap from, Snap to) {
    final boros = <int>{g.segs[from.seg].borough, g.segs[to.seg].borough};
    final zone = <int>{};
    for (final s in [from, to]) {
      zone.add(s.seg);
      if (g.segs[s.seg].truckRoute == 0) _grow(g, nodeSegs, s.seg, zone);
    }
    return TruckTripRules(boros, zone);
  }

  /// Breadth-first over undirected adjacency, only through non-designated segments, up to [zoneM] of cumulative length.
  static void _grow(RoadGraph g, NodeSegs ns, int start, Set<int> out) {
    final dist = <int, double>{start: 0};
    final queue = <int>[start];
    for (var qi = 0; qi < queue.length; qi++) {
      final s = queue[qi];
      final d = dist[s]!;
      for (final node in ns.endsOf(s)) {
        for (final n in ns.segsAt(node)) {
          if (dist.containsKey(n) || g.segs[n].truckRoute != 0) continue;
          final nd = d + g.segs[n].lengthM;
          if (nd > zoneM) continue;
          dist[n] = nd;
          out.add(n);
          queue.add(n);
        }
      }
    }
  }
}

/// Segment adjacency by shared end node, undirected (the graph itself only lists outgoing edges per node).
class NodeSegs {
  NodeSegs(RoadGraph g)
      : _ends = Int32List(g.segCount * 2)..fillRange(0, g.segCount * 2, -1),
        _at = List.generate(g.nodeCount, (_) => <int>[]) {
    for (var e = 0; e < g.edgeCount; e++) {
      final s = g.eSeg[e];
      for (final n in [g.eFrom[e], g.eTo[e]]) {
        if (_ends[s * 2] == n || _ends[s * 2 + 1] == n) continue;
        _ends[_ends[s * 2] < 0 ? s * 2 : s * 2 + 1] = n;
        _at[n].add(s);
      }
    }
  }
  final Int32List _ends;
  final List<List<int>> _at;

  Iterable<int> endsOf(int seg) sync* {
    if (_ends[seg * 2] >= 0) yield _ends[seg * 2];
    if (_ends[seg * 2 + 1] >= 0) yield _ends[seg * 2 + 1];
  }

  List<int> segsAt(int node) => _at[node];
}
