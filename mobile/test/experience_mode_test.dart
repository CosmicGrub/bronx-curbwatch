// ignore_for_file: deprecated_member_use
import 'dart:convert';
import 'dart:io';

import 'package:bronx_curbwatch/core/engine/rule_evaluator.dart';
import 'package:bronx_curbwatch/core/engine/spot_likelihood.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:bronx_curbwatch/core/notifications/prompt_notifier.dart';
import 'package:bronx_curbwatch/core/session/arrival_plan.dart';
import 'package:bronx_curbwatch/core/session/discovery_controller.dart';
import 'package:bronx_curbwatch/core/session/experience_mode.dart';
import 'package:bronx_curbwatch/core/session/walking_only.dart';
import 'package:bronx_curbwatch/core/settings/app_settings.dart';
import 'package:bronx_curbwatch/core/settings/display_format.dart';
import 'package:bronx_curbwatch/core/sync/geosearch.dart';
import 'package:bronx_curbwatch/core/transit/transit_context.dart';
import 'package:bronx_curbwatch/core/transit/transit_models.dart';
import 'package:bronx_curbwatch/features/map/bronx_map_screen.dart';
import 'package:bronx_curbwatch/features/map/discovery_panel.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'fake_session.dart';
import 'helpers.dart';

final _walkWord = RegExp(r'walk', caseSensitive: false);

const _geoBody =
    '{"features":[{"geometry":{"coordinates":[-73.9265,40.8288]},"properties":{"label":"YANKEE STADIUM, Bronx, NY, USA","name":"YANKEE STADIUM","borough":"Bronx"}}]}';

DiscoveryController _discovery() => DiscoveryController(
      geo: GeoSearchClient(client: MockClient((r) async => http.Response(_geoBody, 200))),
      arrival: ArrivalPlan(),
      nowWall: () => wed(12),
      nearSegments: (lat, lng, r, n) async => [(segment: seg(id: 'A'), distanceM: 120.0)],
      estimate: (s, at) async => ArrivalEstimate(
        verdict: RuleEvaluator.evaluate(EvalInput(
            segment: seg(id: s.segmentId),
            rules: const [],
            profile: VehicleProfile.civilianDefault,
            mission: Mission.parkUnattended,
            now: at,
            overrides: quiet(at))),
        likelihood: SpotLikelihood(score: 80, label: SpotLikelihood.labelFor(80), reasons: const []),
        arrival: at,
      ),
      garagesNear: (lat, lng) async => const [],
      visibleSegments: () => [seg(id: 'A')],
    );

void main() {
  group('ExperienceModeController', () {
    test('starts on foot and walking is allowed', () {
      final c = ExperienceModeController();
      expect(c.mode, ExperienceMode.onFoot);
      expect(c.walkingAllowed, isTrue);
      c.dispose();
    });

    test('connect switches to onWheels immediately', () {
      fakeAsync((fa) {
        final c = ExperienceModeController();
        var n = 0;
        c.addListener(() => n++);
        c.carConnected(true);
        expect(c.mode, ExperienceMode.onWheels);
        expect(c.walkingAllowed, isFalse);
        expect(n, 1);
        c.carConnected(true); // duplicate: no extra notification
        expect(n, 1);
        c.dispose();
      });
    });

    test('disconnect stays onWheels for the 10 s default grace, then switches to onFoot', () {
      fakeAsync((fa) {
        final c = ExperienceModeController();
        var n = 0;
        c.addListener(() => n++);
        c.carConnected(true);
        c.carConnected(false);
        expect(c.mode, ExperienceMode.onWheels);
        expect(c.inGrace, isTrue);
        fa.elapse(const Duration(seconds: 9, milliseconds: 999));
        expect(c.mode, ExperienceMode.onWheels);
        expect(c.walkingAllowed, isFalse);
        fa.elapse(const Duration(milliseconds: 1));
        expect(c.mode, ExperienceMode.onFoot);
        expect(c.walkingAllowed, isTrue);
        expect(c.inGrace, isFalse);
        expect(n, 2); // wheels, then foot
        c.dispose();
      });
    });

    test('grace is injectable', () {
      fakeAsync((fa) {
        final c = ExperienceModeController(disconnectGrace: const Duration(seconds: 2));
        c.carConnected(true);
        c.carConnected(false);
        fa.elapse(const Duration(seconds: 1, milliseconds: 999));
        expect(c.mode, ExperienceMode.onWheels);
        fa.elapse(const Duration(milliseconds: 1));
        expect(c.mode, ExperienceMode.onFoot);
        c.dispose();
      });
    });

    test('a reconnect inside the grace cancels the switch for good', () {
      fakeAsync((fa) {
        final c = ExperienceModeController();
        var n = 0;
        c.addListener(() => n++);
        c.carConnected(true);
        c.carConnected(false);
        fa.elapse(const Duration(seconds: 6));
        c.carConnected(true);
        expect(c.inGrace, isFalse);
        fa.elapse(const Duration(minutes: 5));
        expect(c.mode, ExperienceMode.onWheels);
        expect(n, 1); // never flickered
        // and a later disconnect gets a full, fresh grace
        c.carConnected(false);
        fa.elapse(const Duration(seconds: 9));
        expect(c.mode, ExperienceMode.onWheels);
        fa.elapse(const Duration(seconds: 1));
        expect(c.mode, ExperienceMode.onFoot);
        c.dispose();
      });
    });

    test('a second disconnect does not restart the countdown', () {
      fakeAsync((fa) {
        final c = ExperienceModeController();
        c.carConnected(true);
        c.carConnected(false);
        fa.elapse(const Duration(seconds: 8));
        c.carConnected(false);
        fa.elapse(const Duration(seconds: 2));
        expect(c.mode, ExperienceMode.onFoot);
        c.dispose();
      });
    });

    test('a disconnect while never connected is a no-op (no timer, no change)', () {
      fakeAsync((fa) {
        final c = ExperienceModeController();
        var n = 0;
        c.addListener(() => n++);
        c.carConnected(false);
        expect(c.inGrace, isFalse);
        expect(fa.pendingTimers, isEmpty);
        expect(n, 0);
        c.dispose();
      });
    });

    test('dispose cancels a pending switch', () {
      fakeAsync((fa) {
        final c = ExperienceModeController();
        c.carConnected(true);
        c.carConnected(false);
        c.dispose();
        expect(fa.pendingTimers, isEmpty);
      });
    });

    test('driving layout follows the car unless Auto driving is off; the manual switch always works', () async {
      final s = fakeSession();
      expect(s.driving, isFalse);
      s.experience.carConnected(true);
      expect(s.driving, isTrue);
      await s.settings.update((v) => v.copyWith(driveInCar: false));
      expect(s.driving, isFalse);
      await s.setDrivingMode(true);
      expect(s.driving, isTrue);
      s.dispose();
    });

    test('SessionController owns an experience controller and disposes it', () {
      final s = fakeSession();
      expect(s.experience.walkingAllowed, isTrue);
      s.experience.carConnected(true);
      expect(s.experience.walkingAllowed, isFalse);
      s.dispose();
    });
  });

  group('DriveText.distance', () {
    tearDown(DisplayFormat.reset);
    test('feet under a quarter mile, miles above', () {
      expect(DriveText.distance(120), '390 ft');
      expect(DriveText.distance(300), '980 ft');
      expect(DriveText.distance(1000), '0.6 mi');
      expect(DriveText.distance(0), '0 ft');
      expect(DriveText.distance(double.nan), '0 ft');
    });
    test('metric users get metres and kilometres', () {
      DisplayFormat.configure(AppSettings.defaults.copyWith(units: UnitSystem.metric));
      expect(DriveText.distance(120), '120 m');
      expect(DriveText.distance(1500), '1.5 km');
    });
    test('never says walk', () {
      for (final m in [0.0, 50.0, 500.0, 5000.0]) {
        expect(_walkWord.hasMatch(DriveText.distance(m)), isFalse);
      }
    });
  });

  group('transit notes', () {
    TransitNote station() => TransitContext.compute(
          lat: 40.8288,
          lng: -73.9265,
          stations: const [
            TransitStation(complexId: 'c1', name: '161 St-Yankee Stadium', kind: 'subway', lat: 40.8279, lng: -73.9258, routes: ['4', 'B', 'D'], ada: 0),
          ],
          entrances: const [],
          busStops: const [],
          busLanes: const [],
          ace: const [],
          metersPerMinute: 80,
        ).firstWhere((n) => n.kind == TransitNoteKind.station);

    test('station note: walk time on foot, none on wheels', () {
      final n = station();
      expect(n.textFor(walkingAllowed: true), contains('min walk'));
      final w = n.textFor(walkingAllowed: false);
      expect(_walkWord.hasMatch(w), isFalse);
      expect(w, contains('161 St-Yankee Stadium'));
      expect(w, endsWith('away.'));
    });
  });

  group('prompt text', () {
    test('driving variant of the nearest-legal line names a distance, never walking', () {
      final w = PromptText.nearestLegalLine(street: 'Grand Concourse', walkLabel: '~3 min walk', likelihoodLabel: 'Easy');
      final d = PromptText.nearestLegalLineDriving(street: 'Grand Concourse', distanceText: '390 ft', likelihoodLabel: 'Easy');
      expect(w, contains('walk'));
      expect(d, contains('390 ft'));
      expect(_walkWord.hasMatch(d), isFalse);
    });
  });

  group('discovery panel', () {
    Future<void> pumpPanel(WidgetTester t, SessionControllerHandle h) async {
      t.view.physicalSize = const Size(400, 900);
      t.view.devicePixelRatio = 1.0;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Align(alignment: Alignment.bottomLeft, child: DiscoveryPanel(controller: h.session, discovery: h.discovery, onRecentre: (_, __) {})),
        ),
      ));
      await t.runAsync(() => h.discovery.search('Yankee Stadium'));
      await t.pump();
    }

    testWidgets('on foot: "~N min walk" and the walk-time note are shown', (t) async {
      final h = SessionControllerHandle();
      addTearDown(h.dispose);
      await pumpPanel(t, h);
      expect(find.textContaining('min walk'), findsOneWidget);
      expect(find.textContaining('Walk times are approximate'), findsOneWidget);
    });

    testWidgets('on wheels: driving distance, no walking text anywhere; back on foot after the grace', (t) async {
      final h = SessionControllerHandle();
      addTearDown(h.dispose);
      await pumpPanel(t, h);
      h.session.experience.carConnected(true);
      await t.pump();
      expect(find.textContaining(_walkWord), findsNothing);
      expect(find.textContaining('away'), findsOneWidget); // "Allowed · 390 ft away"
      expect(find.textContaining('Distances are straight-line'), findsOneWidget);
      h.session.experience.carConnected(false);
      await t.pump(const Duration(seconds: 11));
      expect(find.textContaining('min walk'), findsOneWidget);
    });
  });

  group('parked-car strip', () {
    Future<SessionControllerHandle> pumpStrip(WidgetTester t) async {
      // The strip reads GPS only while the app is resumed (production guard): say so.
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final h = SessionControllerHandle();
      // Phone is about 300 m north of the car.
      await t.pumpWidget(MaterialApp(
        home: Scaffold(
          body: CarDistanceStrip(
            controller: h.session,
            carLat: 40.8288,
            carLng: -73.9265,
            metersPerMinute: 80,
            readPosition: () async => (lat: 40.8315, lng: -73.9265),
          ),
        ),
      ));
      await t.pump();
      await t.pump();
      return h;
    }

    testWidgets('on foot: distance with minutes of walking, Walk there, walking icon', (t) async {
      final h = await pumpStrip(t);
      expect(find.textContaining('min walk'), findsOneWidget);
      expect(find.text('Walk there'), findsOneWidget);
      expect(find.byIcon(Icons.directions_walk), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      h.dispose();
    });

    testWidgets('on wheels: curb distance in feet or miles and Route to curb, nothing about walking', (t) async {
      final h = await pumpStrip(t);
      h.session.experience.carConnected(true);
      await t.pump();
      expect(find.textContaining(_walkWord), findsNothing);
      expect(find.text('Walk there'), findsNothing);
      expect(find.text('Car not there?'), findsNothing);
      expect(find.byIcon(Icons.directions_walk), findsNothing);
      expect(find.text('Route to curb'), findsOneWidget);
      expect(find.textContaining(RegExp(r'^Curb: .*(ft|mi) [NSEW]+$')), findsOneWidget);
      expect(find.byIcon(Icons.directions_car), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      h.dispose();
    });
  });

  group('walking-only screens', () {
    testWidgets('close themselves when the car connects', (t) async {
      final e = ExperienceModeController();
      addTearDown(e.dispose);
      await t.pumpWidget(MaterialApp(
        home: Builder(
          builder: (ctx) => Scaffold(
              body: TextButton(
                  onPressed: () => Navigator.of(ctx).push(MaterialPageRoute<void>(builder: (_) => WalkingOnly(experience: e, child: const Scaffold(body: Text('guide'))))),
                  child: const Text('open'))),
        ),
      ));
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(find.text('guide'), findsOneWidget);
      e.carConnected(true);
      await t.pumpAndSettle();
      expect(find.text('guide'), findsNothing);
      expect(find.text('open'), findsOneWidget);
    });
  });

  group('l10n parity for the on-wheels strings', () {
    const keys = ['carCurbDistance', 'carRouteToCurb', 'discoverDriveSubtitle', 'discoverDriveNote', 'promptNearestLegalDrive'];
    final dir = Directory('lib/l10n');
    final files = dir.listSync().whereType<File>().where((f) => RegExp(r'app_[A-Za-z_]+\.arb$').hasMatch(f.path)).toList();

    test('every locale has every key, none says walk', () {
      expect(files.length, greaterThanOrEqualTo(7));
      for (final f in files) {
        final m = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
        if (f.path.endsWith('app_en_XS.arb')) continue;
        for (final k in keys) {
          expect(m.containsKey(k), isTrue, reason: '${f.path} lacks $k');
          expect(_walkWord.hasMatch(m[k] as String), isFalse, reason: '${f.path}:$k mentions walking');
        }
      }
    });

    test('placeholders match English', () {
      final en = jsonDecode(File('lib/l10n/app_en.arb').readAsStringSync()) as Map<String, dynamic>;
      final ph = RegExp(r'\{(\w+)\}');
      for (final f in files) {
        final m = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
        for (final k in keys) {
          if (!m.containsKey(k)) continue;
          expect({for (final x in ph.allMatches(m[k] as String)) x.group(1)}, {for (final x in ph.allMatches(en[k] as String)) x.group(1)}, reason: '${f.path}:$k');
        }
      }
    });
  });
}

/// A fake session plus a discovery controller, disposed together.
class SessionControllerHandle {
  final session = fakeSession();
  late final discovery = _discovery();
  void dispose() {
    discovery.dispose();
    session.dispose();
  }
}
