// ignore_for_file: deprecated_member_use
import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/engine/spot_likelihood.dart';
import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/session/arrival_plan.dart';
import 'package:bronx_curbwatch/features/map/garage_fallback_card.dart';
import 'package:bronx_curbwatch/features/map/likelihood_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

Widget host(Widget w) => MaterialApp(home: Scaffold(body: SingleChildScrollView(child: w)));

void main() {
  testWidgets('ArrivalChips: tapping presets updates the plan', (t) async {
    final plan = ArrivalPlan();
    await t.pumpWidget(host(ArrivalChips(plan: plan, nowWall: () => wed(12))));
    await t.tap(find.text('+30 min'));
    await t.pump();
    expect(plan.offsetMin, 30);
    await t.tap(find.text('+1 h'));
    await t.pump();
    expect(plan.offsetMin, 60);
    await t.tap(find.text('Now'));
    await t.pump();
    expect(plan.isNow, isTrue);
  });

  testWidgets('ArrivalChips: a custom time is shown on the Custom chip', (t) async {
    final plan = ArrivalPlan();
    await t.pumpWidget(host(ArrivalChips(plan: plan, nowWall: () => wed(12))));
    plan.setCustom(wed(18, 30));
    await t.pump();
    expect(find.text('6:30 PM'), findsOneWidget);
    expect(find.text('Custom'), findsNothing);
  });

  testWidgets('LikelihoodPill reads as an estimate for screen readers', (t) async {
    const l = SpotLikelihood(score: 72, label: LikelihoodLabel.easy, reasons: []);
    await t.pumpWidget(host(const LikelihoodPill(likelihood: l)));
    expect(find.text('Easy 72'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('Estimate, not live availability')), findsOneWidget);
  });

  testWidgets('GarageFallbackCard lists garages, offers reservation search and claims no prices', (t) async {
    const g = Garage(garageId: 'g1', name: 'Grand Concourse Garage', address: null, lat: 40.83, lng: -73.92, maxHeightFt: 7.0, suvSurcharge: null, capacity: null);
    final fits = [GarageFit(garage: g, distanceM: 240, heightOk: true, suvSurchargeLikely: false)];
    await t.pumpWidget(host(GarageFallbackCard(garages: fits, lat: 40.83, lng: -73.92, reason: 'Curb parking is restricted here.')));
    expect(find.text('Grand Concourse Garage'), findsOneWidget);
    expect(find.textContaining('240 m'), findsOneWidget);
    expect(find.text('Find reservable parking'), findsOneWidget);
    expect(find.textContaining(r'$'), findsNothing);
    expect(find.textContaining('no prices'), findsOneWidget);
    await t.tap(find.text('Find reservable parking'));
    await t.pumpAndSettle();
    expect(find.text('SpotHero'), findsOneWidget);
    expect(find.text('ParkWhiz'), findsOneWidget);
  });

  testWidgets('GarageFallbackCard with no garages still offers the reservation search', (t) async {
    await t.pumpWidget(host(const GarageFallbackCard(garages: [], lat: 40.83, lng: -73.92)));
    expect(find.textContaining('No garages on file'), findsOneWidget);
    expect(find.text('Find reservable parking'), findsOneWidget);
  });
}
