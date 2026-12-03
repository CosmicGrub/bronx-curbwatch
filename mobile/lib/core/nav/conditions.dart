import 'dart:convert';
import 'dart:typed_data';
import 'clearance.dart';
import 'nav_geo.dart';
import 'road_graph.dart';
import 'router.dart';
import 'street_names.dart';
import 'tolls.dart';
import 'vehicle_profile.dart';

enum WeatherKind { clear, rain, heavyRain, snow, ice, fog }

/// Hour-of-week congestion from the live DOT speed feed (built by tools/nav/build_speed_profile.py).
///
/// Honest limits: the feed has only arterial and highway sensor links, so a borough-wide factor is applied to every street,
/// damped on small ones; Bronx coverage is about two dozen links.
class TrafficModel {
  TrafficModel(this._table);

  /// borough(1..5) -> day-of-week (0 Sunday..6 Saturday) -> 24 hourly factors (null = no data).
  final Map<int, Map<int, List<double?>>> _table;

  static TrafficModel empty() => TrafficModel(const {});

  static TrafficModel fromJsonString(String s) {
    final j = jsonDecode(s) as Map<String, Object?>;
    final out = <int, Map<int, List<double?>>>{};
    (j['boroughs'] as Map).forEach((b, days) {
      final m = <int, List<double?>>{};
      (days as Map).forEach((d, hrs) {
        m[int.parse(d as String)] = [for (final v in (hrs as List)) v == null ? null : (v as num).toDouble()];
      });
      out[int.parse(b as String)] = m;
    });
    return TrafficModel(out);
  }

  bool get isEmpty => _table.isEmpty;

  /// Congestion factor (>= 1) for a borough at a moment, interpolated between hours.
  double factor(int borough, DateTime when) {
    final days = _table[borough];
    if (days == null) return 1.0;
    final dow = when.weekday % 7; // Dart: Mon=1..Sun=7 -> 0=Sunday
    final hrs = days[dow];
    if (hrs == null) return 1.0;
    final h = when.hour;
    final a = hrs[h] ?? 1.0;
    final b = hrs[(h + 1) % 24] ?? a;
    final t = when.minute / 60.0;
    return a + (b - a) * t;
  }

  /// How much of the borough factor a segment feels: highways fully, big avenues mostly, side streets about half.
  static double sensitivity(RoadSeg seg) {
    final rw = seg.rwType;
    if (rw == 2 || rw == 3 || rw == 4 || rw == 9) return 1.0;
    if (seg.lanes >= 3) return 0.9;
    if (seg.lanes == 2) return 0.65;
    return 0.45;
  }
}

/// Manhattan Central Business District toll zone: south of and including 60th Street (toll $9 peak for cars per the MTA page
/// read 2026-12-02). The line is fitted from the city's own 60th Street segments, so it follows the street grid.
class CongestionZone {
  CongestionZone._(this._ax, this._ay, this._bx, this._by);

  final double _ax, _ay, _bx, _by;

  /// Null when 60th Street cannot be found in the data.
  static CongestionZone? fromGraph(RoadGraph g) {
    final pts = <LatLngPoint>[];
    for (var s = 0; s < g.segCount; s++) {
      final seg = g.segs[s];
      if (seg.borough != 1) continue;
      final k = g.keyOf(s);
      if (k == 'E 60 ST' || k == 'W 60 ST') {
        final la = seg.lat, lo = seg.lng;
        for (var i = 0; i < la.length; i++) {
          pts.add(LatLngPoint(la[i], lo[i]));
        }
      }
    }
    if (pts.length < 4) return null;
    // least-squares line lat = m*lng + c through the 60th Street points
    final n = pts.length;
    final mx = pts.fold<double>(0, (a, p) => a + p.lng) / n, my = pts.fold<double>(0, (a, p) => a + p.lat) / n;
    var sxx = 0.0, sxy = 0.0;
    for (final p in pts) {
      sxx += (p.lng - mx) * (p.lng - mx);
      sxy += (p.lng - mx) * (p.lat - my);
    }
    if (sxx == 0) return null;
    final m = sxy / sxx;
    return CongestionZone._(mx, my, mx + 0.01, my + m * 0.01);
  }

  /// true when the point is on or south of the 60th Street line (Manhattan only; callers check the borough).
  bool contains(double lat, double lng) {
    final cross = (_bx - _ax) * (lat - _ay) - (_by - _ay) * (lng - _ax);
    return cross <= 0.0000015; // south of the line (cross < 0), plus about 15 m so 60th itself counts
  }
}

/// Everything that changes what a route costs: time of day, weather, closures, and the driver's own choices. One instance is
/// shared with the [Router] through [timeFactor] and [blocked], so changing a field changes the next route.
class RouteConditions {
  RouteConditions({required this.graph, TrafficModel? traffic, this.zone, TollTable? tollTable})
      : traffic = traffic ?? TrafficModel.empty(),
        tolls = tollTable == null ? null : TollIndex(graph, tollTable);

  final RoadGraph graph;
  TrafficModel traffic;
  final CongestionZone? zone;

  /// Toll crossings matched to street segments; null when no toll table was loaded (tolls are then not priced or avoided).
  final TollIndex? tolls;
  final TollPrefs tollPrefs = TollPrefs();

  WeatherKind weather = WeatherKind.clear;

  /// True when the forecast could not be fetched. The route then carries no weather adjustment, and the preview says so
  /// instead of implying the weather is clear.
  bool weatherUnchecked = false;
  bool useTraffic = true;

  /// The vehicle being routed. A car (default) leaves every cost and rule exactly as it was; a truck adds the truck-network
  /// rules and the clearance check below, and is routed through [route] (not the bare router) so the outcome can say honestly
  /// what could not be honoured.
  VehicleProfile vehicle = VehicleProfile.car;

  /// Posted and measured clearances; matched to street segments the first time a truck is routed. Null or empty = no height check.
  ClearanceTable clearanceTable = ClearanceTable.empty;
  ClearanceIndex? _clearIndex;
  ClearanceTable? _clearIndexOf;
  NodeSegs? _nodeSegs;
  TruckTripRules? _trip;
  bool _relaxNetwork = false, _relaxClearance = false;
  Uint8List? _parkway; // 0 unknown, 1 no, 2 yes

  /// Segment indexes closed for construction right now.
  Set<int> closedSegs = <int>{};

  /// Weather multipliers on drive time. These are ASSUMPTIONS, not measurements: the 4 wet days in the DOT data were within
  /// noise. They only nudge route choice and the ETA; field data should replace them.
  static const Map<WeatherKind, double> weatherFactor = {
    WeatherKind.clear: 1.0,
    WeatherKind.rain: 1.05,
    WeatherKind.heavyRain: 1.15,
    WeatherKind.snow: 1.25,
    WeatherKind.ice: 1.5,
    WeatherKind.fog: 1.05,
  };

  double timeFactor(RoadSeg seg, int segIndex, DateTime? when) {
    var f = 1.0;
    if (useTraffic && when != null && !traffic.isEmpty) {
      final tf = traffic.factor(seg.borough, when);
      f *= 1.0 + (tf - 1.0) * TrafficModel.sensitivity(seg);
    }
    final w = weatherFactor[weather] ?? 1.0;
    if (w != 1.0) {
      f *= w;
      // in snow and ice, streets with no plow priority are cleared last: avoid them when there is a choice
      if ((weather == WeatherKind.snow || weather == WeatherKind.ice) && seg.snowClass == 0 && seg.rwType == 1) f *= 1.25;
    }
    if (vehicle.isTruck && seg.truckRoute == 0) f *= _relaxNetwork ? 6.0 : 3.0; // keep off non-network streets whenever there is a choice
    return f;
  }

  final Map<int, bool> _tolledCache = {};

  /// True when driving this segment enters the tolled part of the congestion zone (inside the zone and not an exempt road).
  bool tolled(int segIndex) => _tolledCache.putIfAbsent(segIndex, () {
        final z = zone;
        if (z == null || graph.segs[segIndex].borough != 1 || _exemptFromToll(segIndex)) return false;
        final mid = graph.pointOnSeg(segIndex, graph.polyLengthM(segIndex) / 2);
        return z.contains(mid.lat, mid.lng);
      });

  final Map<int, bool> _tollExempt = {};
  bool _exemptFromToll(int segIndex) => _tollExempt.putIfAbsent(segIndex, () {
        // the FDR Drive and West Side Highway are not tolled for traffic that stays on them
        final k = graph.keyOf(segIndex);
        return k.startsWith('FDR') || k.contains('HENRY HUDSON') || k.startsWith('WEST ST') || k.startsWith('W ST') || k.contains('JOE DIMAGGIO') || k.contains('BATTERY PARK UNDERPASS');
      });

  bool blocked(RoadSeg seg, int segIndex) {
    if (closedSegs.contains(segIndex)) return true;
    return vehicle.isTruck && _truckBlocked(seg, segIndex);
  }

  /// The clearance index for the current table, built on first use.
  ClearanceIndex? get clearances {
    if (clearanceTable.records.isEmpty) return null;
    if (_clearIndex == null || !identical(_clearIndexOf, clearanceTable)) {
      _clearIndex = ClearanceIndex.build(graph, clearanceTable);
      _clearIndexOf = clearanceTable;
    }
    return _clearIndex;
  }

  bool _isParkway(RoadSeg seg, int segIndex) {
    final c = _parkway ??= Uint8List(graph.segCount);
    var v = c[segIndex];
    if (v == 0) {
      final k = ' ${graph.keyOf(segIndex)} ';
      v = (k.contains(' PKWY ') || k.contains(' PARKWAY ')) ? 2 : 1;
      c[segIndex] = v;
    }
    return v == 2;
  }

  /// Truck rules for one segment. Height is checked always (unless the caller is only diagnosing); the network rules can be relaxed.
  bool _truckBlocked(RoadSeg seg, int segIndex) {
    final need = vehicle.requiredClearanceFt;
    if (!_relaxClearance && need != null && (clearances?.blocks(segIndex, need) ?? false)) return true;
    if (_relaxNetwork) return false;
    final code = seg.truckRoute;
    final trip = _trip;
    if (code != 0) {
      // local and limited-local routes serve trips that begin or end in that borough; passing through needs a through route
      return code != 3 && trip != null && !trip.endBoroughs.contains(seg.borough);
    }
    if (_isParkway(seg, segIndex)) return true; // trucks and commercial vehicles are barred from parkways
    return trip != null && !trip.zone.contains(segIndex);
  }

  /// Routes the current [vehicle]. For a car this is exactly `router.route(...)`. For a truck it tries, in order: (1) designated
  /// truck routes plus the non-network streets next to the origin and destination, clearing every known low structure;
  /// (2) the same height rule but allowed onto non-network streets, reported as [VehicleRouteStatus.offNetwork]; (3) nothing,
  /// reported as [VehicleRouteStatus.noClearRoute] (the only ways are under a known low structure) or [VehicleRouteStatus.noRoute].
  /// Never returns a plan that passes under a structure known to be too low.
  VehicleRouteResult route(Router router, Snap from, Snap to, {double? heading, double speedMps = 0, DateTime? when}) {
    if (!vehicle.isTruck) {
      final p = router.route(from, to, heading: heading, speedMps: speedMps, when: when);
      return VehicleRouteResult(plan: p, status: p == null ? VehicleRouteStatus.noRoute : VehicleRouteStatus.honoured);
    }
    final ns = _nodeSegs ??= NodeSegs(graph);
    _trip = TruckTripRules.forTrip(graph, ns, from, to);
    try {
      _relaxNetwork = false;
      _relaxClearance = false;
      final strict = router.route(from, to, heading: heading, speedMps: speedMps, when: when);
      if (strict != null && _legalPattern(strict)) {
        return VehicleRouteResult(plan: strict, status: VehicleRouteStatus.honoured, offNetworkM: _offNetworkM(strict), notes: _clearanceNotes(strict));
      }
      _relaxNetwork = true;
      final off = router.route(from, to, heading: heading, speedMps: speedMps, when: when);
      if (off != null) {
        final m = _offNetworkM(off);
        return VehicleRouteResult(
            plan: off,
            status: VehicleRouteStatus.offNetwork,
            offNetworkM: m,
            notes: [
              'Could not keep this route on designated NYC truck routes: about ${(m / 1609.344).toStringAsFixed(1)} mi is on streets that are not truck routes. '
                  'Check posted signs and carry your trip paperwork.',
              ..._clearanceNotes(off),
            ]);
      }
      _relaxClearance = true;
      final low = router.route(from, to, heading: heading, speedMps: speedMps, when: when);
      if (low != null) {
        final names = _lowStructures(low);
        return VehicleRouteResult(
            plan: null,
            status: VehicleRouteStatus.noClearRoute,
            blockers: names,
            notes: [
              'No route found that clears ${vehicle.label()} under the known low structures'
                  '${names.isEmpty ? '' : ' (${names.take(3).join(', ')})'}. Not routing under them.',
            ]);
      }
      return const VehicleRouteResult(plan: null, status: VehicleRouteStatus.noRoute, notes: ['No route found.']);
    } finally {
      _relaxNetwork = false;
      _relaxClearance = false;
      _trip = null;
    }
  }

  /// Designated-network pattern: any non-route streets only before the first and after the last designated segment.
  bool _legalPattern(RoutePlan plan) {
    var state = 0; // 0 leading off-network, 1 on network, 2 trailing off-network
    for (final e in plan.edges) {
      final onNet = graph.segs[graph.eSeg[e]].truckRoute != 0;
      if (onNet) {
        if (state == 2) return false;
        state = 1;
      } else if (state == 1) {
        state = 2;
      }
    }
    return true;
  }

  double _offNetworkM(RoutePlan plan) {
    var m = 0.0;
    for (final e in plan.edges) {
      if (graph.segs[graph.eSeg[e]].truckRoute == 0) m += graph.edgeLengthM(e);
    }
    return m;
  }

  List<String> _lowStructures(RoutePlan plan) {
    final need = vehicle.requiredClearanceFt, idx = clearances;
    final out = <String>[];
    if (need == null || idx == null) return out;
    for (final e in plan.edges) {
      final s = graph.eSeg[e];
      if (idx.blocks(s, need)) {
        final r = idx.recordsOf(s).where((r) => r.heightFt < need).toList()..sort((a, b) => a.heightFt.compareTo(b.heightFt));
        final label = '${StreetNames.speak(graph.nameOf(s))} ${r.first.heightFt.toStringAsFixed(1)} ft';
        if (!out.contains(label)) out.add(label);
      }
    }
    return out;
  }

  /// A reminder attached to every truck route: clearances are guidance, not a guarantee.
  List<String> _clearanceNotes(RoutePlan plan) {
    final idx = clearances;
    if (idx == null) return const ['No clearance data loaded: bridge heights were NOT checked.'];
    return const ['Clearances checked against known data only (many are missing or out of date). Watch posted signs.'];
  }

  /// Dollars charged when driving from edge [a] onto edge [b]: a bridge or tunnel toll on the way in, or the congestion toll
  /// when crossing into the zone. Tunnel credits are left out here (they only matter for the price shown).
  double tollDollars(int a, int b, DateTime? when) {
    final t = tolls;
    if (t == null) return 0;
    var d = 0.0;
    final c = t.entered(a, b);
    if (c >= 0) d += t.table.crossings[c].price(tollPrefs.payment);
    if (a >= 0 && tolled(graph.eSeg[b]) && !tolled(graph.eSeg[a])) {
      d += t.table.congestion.charge(when ?? DateTime.now(), tollPrefs.payment);
    }
    return d;
  }

  double extraCost(int a, int b, DateTime? when) {
    final spd = tollPrefs.secondsPerDollar;
    if (spd == 0) return 0;
    final d = tollDollars(a, b, when);
    return d == 0 ? 0 : d * spd;
  }

  /// What a finished route costs in tolls (display only).
  TollQuote quote(RoutePlan plan, DateTime when) {
    final t = tolls;
    if (t == null) return TollQuote.none;
    return quoteRoute(plan: plan, index: t, inCongestionZone: tolled, when: when, payment: tollPrefs.payment);
  }

  /// A router that reads these conditions on every route.
  Router makeRouter() => Router(graph, timeFactor: timeFactor, blocked: blocked, extraCost: extraCost);

  /// Short human line describing what is being factored in, for the preview card.
  String describe(DateTime when) {
    final parts = <String>[];
    if (useTraffic && !traffic.isEmpty) parts.add('typical traffic for this hour');
    if (weatherUnchecked) {
      parts.add('weather not checked');
    } else if (weather != WeatherKind.clear) {
      parts.add(_weatherName(weather));
    }
    if (closedSegs.isNotEmpty) parts.add('${closedSegs.length} closed blocks avoided');
    if (tolls != null && tollPrefs.mode == TollMode.avoid) parts.add('avoiding tolls where possible');
    if (vehicle.isTruck) parts.add('${vehicle.label()}: truck routes, known low bridges avoided');
    return parts.join(' · ');
  }

  static String _weatherName(WeatherKind k) => switch (k) {
        WeatherKind.clear => '',
        WeatherKind.rain => 'rain',
        WeatherKind.heavyRain => 'heavy rain',
        WeatherKind.snow => 'snow',
        WeatherKind.ice => 'icy conditions',
        WeatherKind.fog => 'fog',
      };

  /// Matches closure lines to segments: a segment closes when a closure vertex lies within [tolM] metres of it AND the street
  /// names agree (so a closure on a cross street does not close the avenue it touches).
  static Set<int> matchClosures(RoadGraph g, Iterable<ClosureLine> closures, {double tolM = 20}) {
    final out = <int>{};
    for (final c in closures) {
      final key = StreetNames.key(c.street);
      final pts = <LatLngPoint>[];
      for (var i = 0; i < c.points.length; i++) {
        pts.add(c.points[i]);
        if (i + 1 < c.points.length) {
          pts.add(LatLngPoint((c.points[i].lat + c.points[i + 1].lat) / 2, (c.points[i].lng + c.points[i + 1].lng) / 2));
        }
      }
      for (final p in pts) {
        final s = g.snap(p.lat, p.lng, maxM: tolM);
        if (s != null && g.keyOf(s.seg) == key) out.add(s.seg);
      }
    }
    return out;
  }
}

/// One closed stretch of street from the city's construction-closure feed.
class ClosureLine {
  const ClosureLine({required this.street, required this.points, this.purpose = '', this.endsOn});
  final String street;
  final List<LatLngPoint> points;
  final String purpose;
  final DateTime? endsOn;

  static ClosureLine? fromJson(Map<String, Object?> j) {
    final name = j['onstreetname'];
    final geom = j['the_geom'];
    if (name is! String || geom is! Map) return null;
    final coords = geom['coordinates'];
    if (coords is! List) return null;
    final pts = <LatLngPoint>[];
    for (final part in coords) {
      if (part is! List) continue;
      for (final c in part) {
        if (c is List && c.length >= 2 && c[0] is num && c[1] is num) {
          pts.add(LatLngPoint((c[1] as num).toDouble(), (c[0] as num).toDouble()));
        }
      }
    }
    if (pts.isEmpty) return null;
    return ClosureLine(
        street: name,
        points: pts,
        purpose: (j['purpose'] as String?) ?? '',
        endsOn: DateTime.tryParse((j['work_end_date'] as String?) ?? ''));
  }
}
