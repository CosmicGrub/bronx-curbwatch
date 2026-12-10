import 'package:bronx_curbwatch/web/web_prefs.dart';
import 'package:flutter_test/flutter_test.dart';

WebPrefs _p(String? r) => WebPrefs.parse(r, sizes: 3, sides: 2, vehicles: 5, missions: 4);

void main() {
  test('round trip', () {
    const a = WebPrefs(answerPill: false, answerSize: 2, actionSide: 1, vehicle: 3, mission: 2);
    final b = _p('{"answerPill":false,"answerSize":2,"actionSide":1,"vehicle":3,"mission":2}');
    expect(b.toJson(), a.toJson());
  });
  test('nothing, garbage, wrong types and out-of-range values all fall back to defaults', () {
    const d = WebPrefs();
    for (final r in [null, '', 'nope', '[]', '{"answerSize":99,"vehicle":-1,"mission":"x","answerPill":"y"}']) {
      expect(_p(r).toJson(), d.toJson(), reason: '$r');
    }
  });
  test('one bad field does not discard the good ones', () {
    final p = _p('{"answerSize":1,"vehicle":99}');
    expect(p.answerSize, 1);
    expect(p.vehicle, 0);
  });
}
