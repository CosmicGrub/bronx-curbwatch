import 'dart:convert';

import 'road_graph.dart';
import 'router.dart';

enum TollPayment { ezpass, mail }

/// How much routing cares about tolls.
/// - [ignore]: fastest route, tolls are only shown.
/// - [balanced]: a toll is worth a detour of (price / value of your time).
/// - [avoid]: take a toll only if the toll-free way is more than about an hour longer.
enum TollMode { ignore, balanced, avoid }

class TollPrefs {
  TollPrefs({this.mode = TollMode.balanced, this.payment = TollPayment.ezpass, this.valueOfTimePerHour = 20});
  TollMode mode;
  TollPayment payment;

  /// Dollars an hour of your time is worth, used only in [TollMode.balanced].
  double valueOfTimePerHour;

  /// Seconds of driving that one dollar of toll is "worth" to the router.
  double get secondsPerDollar => switch (mode) {
        TollMode.ignore => 0,
        TollMode.balanced => 3600 / valueOfTimePerHour.clamp(5, 200),
        TollMode.avoid => 600,
      };
}

class TollCrossing {
  const TollCrossing({
    required this.id,
    required this.name,
    required this.hints,
    required this.boroughs,
    required this.entryBoroughs,
    required this.ezpass,
    required this.mail,
    required this.directionVerified,
  });
  final String id;
  final String name;
  final List<String> hints;
  final List<int> boroughs;

  /// When set, only entering the crossing from a segment in one of these boroughs is tolled (Verrazzano: Brooklyn side).
  final List<int>? entryBoroughs;
  final double ezpass, mail;
  final bool directionVerified;

  double price(TollPayment p) => p == TollPayment.ezpass ? ezpass : mail;
}

class CongestionPricing {
  const CongestionPricing({
    required this.ezpassPeak,
    required this.ezpassOvernight,
    required this.mailPeak,
    required this.mailOvernight,
    required this.weekdayPeak,
    required this.weekendPeak,
    required this.tunnelCredit,
    required this.creditCrossings,
  });
  final double ezpassPeak, ezpassOvernight, mailPeak, mailOvernight;
  final List<int> weekdayPeak, weekendPeak;
  final double tunnelCredit;
  final List<String> creditCrossings;

  bool isPeak(DateTime t) {
    final w = t.weekday >= DateTime.saturday ? weekendPeak : weekdayPeak;
    return t.hour >= w[0] && t.hour < w[1];
  }

  double charge(DateTime t, TollPayment p) {
    final peak = isPeak(t);
    return p == TollPayment.ezpass ? (peak ? ezpassPeak : ezpassOvernight) : (peak ? mailPeak : mailOvernight);
  }
}

class TollTable {
  TollTable({required this.crossings, required this.congestion, required this.verifiedOn, required this.ratesEffective});
  final List<TollCrossing> crossings;
  final CongestionPricing congestion;
  final String verifiedOn, ratesEffective;

  factory TollTable.fromJsonString(String s) {
    final j = jsonDecode(s) as Map<String, Object?>;
    final c = j['congestion'] as Map<String, Object?>;
    List<int> ints(Object? o) => [for (final v in (o as List)) (v as num).toInt()];
    return TollTable(
      verifiedOn: j['verifiedOn'] as String,
      ratesEffective: j['ratesEffective'] as String,
      crossings: [
        for (final m in (j['mta'] as List).cast<Map<String, Object?>>())
          TollCrossing(
            id: m['id'] as String,
            name: m['name'] as String,
            hints: [for (final h in (m['hints'] as List)) h as String],
            boroughs: ints(m['boroughs']),
            entryBoroughs: m['entryBoroughs'] == null ? null : ints(m['entryBoroughs']),
            ezpass: (m['ezpass'] as num).toDouble(),
            mail: (m['mail'] as num).toDouble(),
            directionVerified: m['directionVerified'] as bool,
          ),
      ],
      congestion: CongestionPricing(
        ezpassPeak: (c['ezpassPeak'] as num).toDouble(),
        ezpassOvernight: (c['ezpassOvernight'] as num).toDouble(),
        mailPeak: (c['mailPeak'] as num).toDouble(),
        mailOvernight: (c['mailOvernight'] as num).toDouble(),
        weekdayPeak: ints(c['weekdayPeakHours']),
        weekendPeak: ints(c['weekendPeakHours']),
        tunnelCredit: (c['tunnelCreditEzpassPeak'] as num).toDouble(),
        creditCrossings: [for (final v in (c['tunnelCreditCrossings'] as List)) v as String],
      ),
    );
  }
}

/// Which street segments belong to which toll crossing, found by name and borough.
class TollIndex {
  TollIndex(this.graph, this.table) : _segCrossing = List<int>.filled(graph.segCount, -1) {
    // match once per distinct street name, then per segment by borough
    final byName = <int, List<int>>{};
    for (var n = 0; n < graph.names.length; n++) {
      final up = graph.names[n].toUpperCase();
      for (var c = 0; c < table.crossings.length; c++) {
        if (table.crossings[c].hints.any(up.contains)) (byName[n] ??= []).add(c);
      }
    }
    for (var s = 0; s < graph.segCount; s++) {
      final cands = byName[graph.nameIdxOf(s)];
      if (cands == null) continue;
      final b = graph.segs[s].borough;
      for (final c in cands) {
        if (table.crossings[c].boroughs.contains(b)) {
          _segCrossing[s] = c;
          break;
        }
      }
    }
  }

  final RoadGraph graph;
  final TollTable table;
  final List<int> _segCrossing;

  /// Index into [TollTable.crossings] for a segment, or -1.
  int crossingOf(int seg) => _segCrossing[seg];

  /// The crossing entered when driving from edge [from] onto edge [to] (so the toll is paid once, on the way in), else -1.
  /// [from] is -1 at the start of a route: you are already on it, nothing is charged.
  int entered(int from, int to) {
    if (from < 0) return -1;
    final c = _segCrossing[graph.eSeg[to]];
    if (c < 0 || _segCrossing[graph.eSeg[from]] == c) return -1;
    final x = table.crossings[c];
    if (x.entryBoroughs != null && !x.entryBoroughs!.contains(graph.segs[graph.eSeg[to]].borough)) return -1;
    return c;
  }

  int get matchedSegments => _segCrossing.where((c) => c >= 0).length;

  Map<String, int> countsById() {
    final m = <String, int>{};
    for (final c in _segCrossing) {
      if (c >= 0) m[table.crossings[c].id] = (m[table.crossings[c].id] ?? 0) + 1;
    }
    return m;
  }
}

class TollItem {
  const TollItem(this.label, this.dollars, {this.credit = false});
  final String label;
  final double dollars;
  final bool credit;
}

/// What a route costs in tolls, for display.
class TollQuote {
  const TollQuote(this.items, {this.congestionCharged = false});
  final List<TollItem> items;
  final bool congestionCharged;
  double get total => items.fold<double>(0, (a, i) => a + i.dollars);
  bool get hasTolls => items.any((i) => !i.credit);
  static const none = TollQuote([]);

  String get totalText => '\$${total.toStringAsFixed(2)}';
}

/// Prices a finished route. Congestion charge: once per day per car (a second entry the same day is free, and you may already
/// have paid today, which the app cannot know). Time of entry is taken as the departure time.
TollQuote quoteRoute({
  required RoutePlan plan,
  required TollIndex index,
  required bool Function(int seg) inCongestionZone,
  required DateTime when,
  required TollPayment payment,
}) {
  final items = <TollItem>[];
  final used = <String>{};
  var prev = -1;
  var cbd = false;
  for (final e in plan.edges) {
    final c = index.entered(prev, e);
    if (c >= 0) {
      final x = index.table.crossings[c];
      items.add(TollItem(x.name, x.price(payment)));
      used.add(x.id);
    }
    final seg = index.graph.eSeg[e];
    if (!cbd && prev >= 0 && inCongestionZone(seg) && !inCongestionZone(index.graph.eSeg[prev])) {
      cbd = true;
      final cp = index.table.congestion;
      items.add(TollItem('Congestion toll (${cp.isPeak(when) ? 'peak' : 'overnight'})', cp.charge(when, payment)));
    }
    prev = e;
  }
  if (cbd && payment == TollPayment.ezpass && index.table.congestion.isPeak(when) && used.any(index.table.congestion.creditCrossings.contains)) {
    items.add(TollItem('Tunnel credit', -index.table.congestion.tunnelCredit, credit: true));
  }
  return TollQuote(items, congestionCharged: cbd);
}
