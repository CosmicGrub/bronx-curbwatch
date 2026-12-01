import 'package:bronx_curbwatch/features/map/experience/draw_signature.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('first drawing always counts as changed', () {
    expect(DrawSignature().changed(['a', 1]), isTrue);
  });
  test('identical picture is skipped (no blink)', () {
    final s = DrawSignature()..record(['a', 1, null]);
    expect(s.changed(['a', 1, null]), isFalse);
  });
  test('any difference redraws', () {
    final s = DrawSignature()..record(['a', 1]);
    expect(s.changed(['a', 2]), isTrue);
    expect(s.changed(['a']), isTrue);
  });
  test('style reload forgets the drawing', () {
    final s = DrawSignature()..record(['a']);
    s.reset();
    expect(s.changed(['a']), isTrue);
  });
  test('parts cannot be confused by concatenation', () {
    final s = DrawSignature()..record(['ab', 'c']);
    expect(s.changed(['a', 'bc']), isTrue);
  });
}
