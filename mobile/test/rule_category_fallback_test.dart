import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/core/models/curb_models.dart';

void main() {
  test('an unknown rule category never becomes unrestricted', () {
    expect(RuleCategory.fromDb('SOMETHING_NEW'), RuleCategory.noParking);
    expect(RuleCategory.fromDb(''), RuleCategory.noParking);
    for (final c in RuleCategory.values) {
      expect(RuleCategory.fromDb(c.dbName), c);
    }
  });
}
