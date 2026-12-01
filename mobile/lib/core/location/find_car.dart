// ignore_for_file: deprecated_member_use, curly_braces_in_flow_control_structures
import 'walk_back.dart';

/// How close the person is to the car. Drives how fast the phone pulses and how often it speaks.
enum ProximityBand {
  far(Duration(seconds: 6)),
  near(Duration(seconds: 3)),
  close(Duration(milliseconds: 1500)),
  arrived(null);

  const ProximityBand(this.pulse);

  /// Time between haptic pulses, or null for none (you are there).
  final Duration? pulse;

  static ProximityBand of(double distanceM) {
    if (distanceM < 15) return arrived;
    if (distanceM < 60) return close;
    if (distanceM < 150) return near;
    return far;
  }
}

/// Pure maths and wording for "guide me to the car". No platform calls, so everything here is unit-tested.
class FindCar {
  FindCar._();

  /// How far to turn from the way you are facing to face the car, in degrees from -180 (left) to +180 (right).
  static double relativeTurn(double bearingToCar, double heading) {
    var d = (bearingToCar - heading) % 360;
    if (d > 180) d -= 360;
    if (d <= -180) d += 360;
    return d;
  }

  /// Plain words for [turn] (as from [relativeTurn]).
  static String turnWords(double turn) {
    final a = turn.abs();
    final side = turn < 0 ? 'left' : 'right';
    if (a < 20) return 'straight ahead';
    if (a < 60) return 'slightly $side';
    if (a < 120) return 'to your $side';
    if (a < 160) return 'behind you to the $side';
    return 'behind you, turn around';
  }

  /// The sentence shown and spoken. When the heading is unknown (standing still) it uses the compass letter instead.
  static String phrase(WalkBack w, {double? heading}) {
    if (w.distanceM < 15) return 'You are at your car.';
    if (heading == null)
      return 'Car about ${w.distanceText} to the ${w.compass}. Start walking and the arrow will turn to point at it.';
    return 'Car about ${w.distanceText}, ${turnWords(relativeTurn(w.bearing, heading))}.';
  }

  /// Honest wording for how sure the phone is of its own position.
  static String accuracyText(double? accuracyM) {
    if (accuracyM == null) return 'Position accuracy unknown.';
    final m = accuracyM.round();
    if (accuracyM <= 15) return 'Your position is good (about $m m).';
    if (accuracyM <= 40)
      return 'Your position is rough (about $m m); trust the arrow less in the last few steps.';
    return 'Your position is poor (about $m m, probably between tall buildings or indoors); the arrow may point the wrong way.';
  }

  /// When to leave so you are back at the car by [due]: walking time plus a buffer.
  static DateTime leaveBy(DateTime due, int walkMinutes, {int bufferMin = 5}) =>
      due.subtract(Duration(minutes: walkMinutes + bufferMin));
}

/// Decides when to speak or announce, so a screen reader or the voice is not flooded: on a band change, or when the distance
/// has changed by at least 25 percent (and 15 m), and never more often than every [minGap].
class AnnounceGate {
  AnnounceGate({this.minGap = const Duration(seconds: 8)});
  final Duration minGap;
  ProximityBand? _band;
  double? _lastDist;
  DateTime? _lastAt;

  bool shouldAnnounce(double distanceM, DateTime now) {
    final band = ProximityBand.of(distanceM);
    final first = _band == null;
    final bandChanged = !first && band != _band;
    final moved = _lastDist != null &&
        (distanceM - _lastDist!).abs() >= 15 &&
        (distanceM - _lastDist!).abs() / (_lastDist! == 0 ? 1 : _lastDist!) >=
            0.25;
    final gapOk = _lastAt == null || now.difference(_lastAt!) >= minGap;
    final say = first ||
        ((bandChanged || moved) && gapOk) ||
        (bandChanged && band == ProximityBand.arrived);
    if (say) {
      _band = band;
      _lastDist = distanceM;
      _lastAt = now;
    } else {
      _band ??= band;
    }
    return say;
  }
}

/// A level, row or section read from the text in a parking photo ("LEVEL 3", "P2", "Row C", "Section B"). Heuristic, so the
/// person always sees what was read and can ignore it. Returns null when nothing convincing is found.
class GarageNote {
  GarageNote._();

  static final _level = RegExp(
      r'\b(?:level|lvl|floor|deck)\s*[:#-]?\s*([A-Z]?\d{1,2}[A-Z]?|[A-C])\b',
      caseSensitive: false);
  static final _p = RegExp(r'\bP\s?-?\s?(\d{1,2})\b');
  // A bare letter only counts after "row" or "section" and only as a capital (as printed on signs); other words need a number,
  // so ordinary text like "zone a" or "spot a car" gives nothing.
  static final _row = RegExp(r'\b(?:(?:[Rr][Oo][Ww]|[Ss][Ee][Cc][Tt][Ii][Oo][Nn])\s*[:#-]?\s*(\d{1,3}[A-Za-z]?|[A-Z])|(?:[Zz][Oo][Nn][Ee]|[Bb][Aa][Yy]|[Ss][Pp][Aa][Cc][Ee]|[Ss][Pp][Oo][Tt])\s*[:#-]?\s*(\d{1,3}[A-Za-z]?))\b');

  static String? parse(String text) {
    final t = text.replaceAll('\n', ' ');
    final parts = <String>[];
    final l = _level.firstMatch(t);
    if (l != null) {
      parts.add('Level ${l.group(1)!.toUpperCase()}');
    } else {
      final p = _p.firstMatch(t);
      if (p != null) parts.add('Level P${p.group(1)}');
    }
    final r = _row.firstMatch(t);
    if (r != null) {
      final word =
          RegExp(r'(row|section|zone|bay|space|spot)', caseSensitive: false)
              .firstMatch(r.group(0)!)!
              .group(1)!
              .toLowerCase();
      parts.add(
          '${word[0].toUpperCase()}${word.substring(1)} ${(r.group(1) ?? r.group(2))!.toUpperCase()}');
    }
    return parts.isEmpty ? null : parts.join(', ');
  }
}
