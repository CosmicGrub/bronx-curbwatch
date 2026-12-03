import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Per-curb database work in destination ranking: one permits read per curb, shared by the verdict and the permit count.
void main() {
  test('estimate() reads permits once and hands them to evaluateSegment', () {
    final d = File('lib/core/session/discovery_controller.dart').readAsStringSync();
    final body = d.substring(d.indexOf('Future<ArrivalEstimate> estimate('), d.indexOf('class DiscoveryController'));
    expect(RegExp(r'permitsFor\(').allMatches(body).length, 1);
    expect(body.contains('permits: permits'), isTrue);
    final s = File('lib/core/session/session_controller.dart').readAsStringSync();
    expect(s.contains('permits ?? await db.permitsFor('), isTrue);
  });
}
