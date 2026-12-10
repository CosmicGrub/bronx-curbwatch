import 'package:bronx_curbwatch/core/ui/adaptive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'dart:io';
import 'dart:ui';

void main() {
  halfFold();
  test('side pane only on wide, tall-enough windows', () {
    expect(useSidePane(const Size(344, 882)), isFalse, reason: 'Fold 5 cover screen');
    expect(useSidePane(const Size(412, 915)), isFalse, reason: 'phone');
    expect(useSidePane(const Size(915, 412)), isFalse, reason: 'phone landscape is too short');
    expect(useSidePane(const Size(690, 841)), isTrue, reason: 'Fold 5 open');
    expect(useSidePane(const Size(750, 1200)), isTrue, reason: 'Tab S9 FE portrait');
    expect(useSidePane(const Size(1200, 750)), isTrue, reason: 'Tab S9 FE landscape');
  });

  test('inspector uses the side pane with a labelled close, and keeps the sheet for phones', () {
    final s = File('lib/features/map/curb_inspector_sheet.dart').readAsStringSync();
    expect(s, contains('useSidePane(MediaQuery.sizeOf(context))'));
    expect(s, contains("tooltip: 'Close'"));
    expect(s, contains('showModalBottomSheet'));
  });
}

void halfFold() {
  test('half-folded: sheets are limited to the area below a horizontal fold', () {
    const win = Size(690, 841);
    DisplayFeature f(Rect r, DisplayFeatureState s, [DisplayFeatureType t = DisplayFeatureType.hinge]) =>
        DisplayFeature(bounds: r, type: t, state: s);
    expect(belowHorizontalFold(win, [f(const Rect.fromLTWH(0, 400, 690, 0.5), DisplayFeatureState.postureHalfOpened)]), closeTo(441, 1));
    expect(belowHorizontalFold(win, [f(const Rect.fromLTWH(0, 400, 690, 0.5), DisplayFeatureState.postureFlat)]), isNull, reason: 'flat');
    expect(belowHorizontalFold(win, [f(const Rect.fromLTWH(340, 0, 0.5, 841), DisplayFeatureState.postureHalfOpened)]), isNull, reason: 'vertical hinge: book posture keeps the side pane');
    expect(belowHorizontalFold(win, [f(const Rect.fromLTWH(0, 760, 690, 0.5), DisplayFeatureState.postureHalfOpened)]), isNull, reason: 'too little room below');
    expect(belowHorizontalFold(win, const []), isNull);
    expect(leftPaneWidth([f(const Rect.fromLTWH(345, 0, 0.5, 841), DisplayFeatureState.postureFlat)]), 345, reason: 'stops at the crease');
    expect(leftPaneWidth(const []), 460);
    expect(leftPaneWidth([f(const Rect.fromLTWH(600, 0, 0.5, 841), DisplayFeatureState.postureFlat)]), 460);
  });
}
