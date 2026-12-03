import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/models/data_freshness.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the "old pack" badge and the "Not sure: old pack" verdict switch at the same age', () {
    expect(kPackOldDays, packStaleAfter.inDays);
  });
}
