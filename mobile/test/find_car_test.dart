import 'package:bronx_curbwatch/core/location/find_car.dart';
import 'package:bronx_curbwatch/core/location/tow_pound.dart';
import 'package:bronx_curbwatch/core/location/walk_back.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('relative turn and words', () {
    test('wraps correctly around north', () {
      expect(FindCar.relativeTurn(10, 350), closeTo(20, 1e-9));
      expect(FindCar.relativeTurn(350, 10), closeTo(-20, 1e-9));
      expect(FindCar.relativeTurn(90, 90), 0);
      expect(FindCar.relativeTurn(0, 180).abs(), closeTo(180, 1e-9));
    });
    test('plain words by angle', () {
      expect(FindCar.turnWords(0), 'straight ahead');
      expect(FindCar.turnWords(-40), 'slightly left');
      expect(FindCar.turnWords(40), 'slightly right');
      expect(FindCar.turnWords(90), 'to your right');
      expect(FindCar.turnWords(-90), 'to your left');
      expect(FindCar.turnWords(140), 'behind you to the right');
      expect(FindCar.turnWords(179), 'behind you, turn around');
    });
    test('phrase uses compass letter when heading is unknown, and says arrived', () {
      const w = WalkBack(distanceM: 200, bearing: 45);
      expect(FindCar.phrase(w), contains('NE'));
      expect(FindCar.phrase(w), contains('Start walking'));
      expect(FindCar.phrase(w, heading: 45), contains('straight ahead'));
      expect(FindCar.phrase(const WalkBack(distanceM: 5, bearing: 0)), 'You are at your car.');
    });
  });

  group('proximity and announcements', () {
    test('bands', () {
      expect(ProximityBand.of(500), ProximityBand.far);
      expect(ProximityBand.of(100), ProximityBand.near);
      expect(ProximityBand.of(30), ProximityBand.close);
      expect(ProximityBand.of(5), ProximityBand.arrived);
      expect(ProximityBand.arrived.pulse, isNull);
      expect(ProximityBand.close.pulse!, lessThan(ProximityBand.far.pulse!));
    });
    test('gate speaks first, on band change, and not more often than the gap', () {
      final g = AnnounceGate();
      final t0 = DateTime(2026, 12, 1, 8);
      expect(g.shouldAnnounce(400, t0), isTrue);
      expect(g.shouldAnnounce(395, t0.add(const Duration(seconds: 2))), isFalse);
      expect(g.shouldAnnounce(140, t0.add(const Duration(seconds: 3))), isFalse);
      expect(g.shouldAnnounce(50, t0.add(const Duration(seconds: 30))), isTrue);
    });
    test('arriving is always announced even inside the gap', () {
      final g = AnnounceGate();
      final t0 = DateTime(2026, 12, 1, 8);
      g.shouldAnnounce(40, t0);
      expect(g.shouldAnnounce(8, t0.add(const Duration(seconds: 1))), isTrue);
    });
  });

  test('accuracy wording is honest', () {
    expect(FindCar.accuracyText(null), contains('unknown'));
    expect(FindCar.accuracyText(8), contains('good'));
    expect(FindCar.accuracyText(25), contains('rough'));
    expect(FindCar.accuracyText(80), contains('poor'));
    expect(FindCar.accuracyText(80), contains('wrong way'));
  });

  test('leave-by subtracts walking time and the buffer', () {
    final due = DateTime(2026, 12, 1, 8, 0);
    expect(FindCar.leaveBy(due, 7), DateTime(2026, 12, 1, 7, 48));
    expect(FindCar.leaveBy(due, 7, bufferMin: 0), DateTime(2026, 12, 1, 7, 53));
  });

  group('garage note from sign text', () {
    test('level and row', () {
      expect(GarageNote.parse('WELCOME\nLEVEL 3\nROW C'), 'Level 3, Row C');
      expect(GarageNote.parse('Level B2 Section D'), 'Level B2, Section D');
      expect(GarageNote.parse('P2 EXIT'), 'Level P2');
      expect(GarageNote.parse('floor 4'), 'Level 4');
    });
    test('ordinary words do not become a label', () {
      expect(GarageNote.parse('zone a no parking'), isNull);
      expect(GarageNote.parse('find a spot a car can use'), isNull);
      expect(GarageNote.parse('SPOT 12'), 'Spot 12');
      expect(GarageNote.parse('Zone 4'), 'Zone 4');
    });
    test('nothing convincing returns null', () {
      expect(GarageNote.parse('Joe\'s Pizza 718-555-0100'), isNull);
      expect(GarageNote.parse(''), isNull);
    });
  });

  test('Bronx tow pound matches the official page and is dated', () {
    expect(TowPound.bronx.address, '2444 Exterior Street, Bronx, NY 10468');
    expect(TowPound.verified, matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
    expect(TowPound.findTowedUri.host, 'portal.311.nyc.gov');
    expect(TowPound.nypdTowPoundsUri.host, endsWith('nyc.gov'));
    expect(TowPound.notes.any((n) => n.contains('59th')), isTrue);
  });
}
