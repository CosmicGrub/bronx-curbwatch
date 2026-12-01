import 'package:bronx_curbwatch/core/sync/nyc_open_data.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('street names normalise across datasets', () {
    expect(ClosureMatcher.normalize('EAST  153 STREET'), 'E 153 ST');
    expect(ClosureMatcher.normalize('E 153 ST'), 'E 153 ST');
    expect(ClosureMatcher.normalize('East 153rd St.'), 'E 153 ST');
    expect(ClosureMatcher.normalize('GRANT AVENUE'), ClosureMatcher.normalize('Grant Ave'));
  });

  final rows = [
    {
      'the_geom': {'type': 'MultiLineString', 'coordinates': [[[-73.90, 40.80], [-73.902, 40.802]]]},
      'onstreetname': 'GRANT AVENUE', 'fromstreetname': 'EAST  162 STREET', 'tostreetname': 'EAST  163 STREET',
      'work_start_date': '2026-11-09T00:00:00.000', 'work_end_date': '2026-12-16T00:00:00.000', 'purpose': 'OCCUPANCY OF ROADWAY AS STIPULATED',
    },
    {'onstreetname': 'BAD', 'work_start_date': 'x'}, // dropped
  ];

  test('closures parse, classify and match by street + distance + date', () {
    final cs = NycOpenData.parseClosures(rows);
    expect(cs, hasLength(1));
    expect(cs.first.fromStreet, 'EAST 162 STREET');
    expect(cs.first.impact, ClosureImpact.roadway);
    final now = DateTime.utc(2026, 12, 1, 9);
    final hit = ClosureMatcher.affecting(segmentStreet: 'GRANT AVE', lat: 40.801, lng: -73.901, closures: cs, wallNow: now);
    expect(hit, hasLength(1));
    expect(ClosureMatcher.affecting(segmentStreet: 'GRANT AVE', lat: 40.85, lng: -73.90, closures: cs, wallNow: now), isEmpty); // too far
    expect(ClosureMatcher.affecting(segmentStreet: 'JEROME AVE', lat: 40.801, lng: -73.901, closures: cs, wallNow: now), isEmpty); // other street
    expect(ClosureMatcher.affecting(segmentStreet: 'GRANT AVE', lat: 40.801, lng: -73.901, closures: cs, wallNow: DateTime.utc(2027, 2, 1)), isEmpty); // expired
  });

  test('sidewalk-only closures are classified as low impact', () {
    final c = NycOpenData.parseClosures([
      {
        'the_geom': {'coordinates': [[[-73.9, 40.8]]]}, 'onstreetname': 'X ST',
        'work_start_date': '2026-11-01T00:00:00.000', 'work_end_date': '2026-12-31T00:00:00.000', 'purpose': 'OCCUPANCY OF SIDEWALK AS STIPULATED',
      }
    ]).single;
    expect(c.impact, ClosureImpact.sidewalkOnly);
  });

  test('plate sanitising blocks query injection and parses summonses', () {
    expect(NycOpenData.sanitizePlate("abc-123' OR '1'='1"), '');
    expect(NycOpenData.sanitizePlate('abc 123'), 'ABC123');
    final s = NycOpenData.parseSummonses([
      {'summons_number': '1', 'violation': 'NO PARKING-STREET CLEANING', 'issue_date': '10/05/2026', 'fine_amount': '65', 'amount_due': '65', 'violation_status': 'OPEN'},
      {'summons_number': '2', 'issue_date': '10/05/2018', 'amount_due': '0'},
    ]);
    expect(s.first.isOpen, isTrue);
    expect(s.first.issued, DateTime.utc(2026, 10, 5));
    expect(s.last.isOpen, isFalse);
  });
}
