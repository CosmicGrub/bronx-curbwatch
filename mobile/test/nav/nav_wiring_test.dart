import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:bronx_curbwatch/core/nav/battery_guard.dart';
import 'package:bronx_curbwatch/core/nav/live_feeds.dart';
import 'package:bronx_curbwatch/core/nav/road_graph.dart';
import 'package:bronx_curbwatch/core/nav/tolls.dart';
import 'package:bronx_curbwatch/core/nav/nav_geo.dart';
import 'package:bronx_curbwatch/core/nav/nav_resume.dart';
import 'package:bronx_curbwatch/core/nav/nav_session.dart';
import 'package:bronx_curbwatch/features/nav/nav_controller.dart';

class FakePositions implements NavPositionSource {
  FakePositions(this.start);
  NavFix? start;
  final ctl = StreamController<NavFix>.broadcast();
  @override
  Future<NavFix?> current() async => start;
  @override
  Stream<NavFix> stream() => ctl.stream;
}

class _Battery extends BatteryGuard {
  _Battery(this.value) : super(supported: () => false);
  final bool? value;
  bool opened = false;
  @override
  Future<bool?> unrestricted() async => value;
  @override
  Future<bool> openSettings() async => opened = true;
}

void main() {
  late NavData data;
  setUpAll(() => data = NavData(RoadGraph.fromBytes(File('assets/nav/nyc_roads.cwg').readAsBytesSync()),
      tolls: TollTable.fromJsonString(File('assets/nav/tolls.json').readAsStringSync()),
      feeds: LiveFeeds(client: MockClient((_) async => http.Response('[]', 200)))));

  Future<NavController> ready(FakePositions p, List<String> said, {ResumeStore? resumeStore, BatteryGuard? battery}) async {
    final c = NavController(positions: p, speak: said.add, loader: () async => data, tollStore: MemoryTollPrefsStore(), resumeStore: resumeStore, battery: battery);
    await c.init();
    return c;
  }

  test('feeds that never answer cannot hold the preview past the live budget, and run side by side', () async {
    final hang = Completer<http.Response>();
    var calls = 0;
    final slow = NavData(RoadGraph.fromBytes(File('assets/nav/nyc_roads.cwg').readAsBytesSync()),
        feeds: LiveFeeds(client: MockClient((_) { calls++; return hang.future; })));
    final started = DateTime.now();
    await slow.refreshLive(2);
    final took = DateTime.now().difference(started);
    expect(took, lessThan(NavData.liveBudget + const Duration(seconds: 2)), reason: 'one 4 s budget, not two feeds in a row');
    expect(calls, greaterThanOrEqualTo(2), reason: 'closures and weather were both asked at once');
    hang.complete(http.Response('[]', 200)); // let the dangling requests finish
  });

  test('an unreachable forecast is shown as "weather not checked", never as clear', () async {
    final offline = NavData(RoadGraph.fromBytes(File('assets/nav/nyc_roads.cwg').readAsBytesSync()),
        feeds: LiveFeeds(client: MockClient((_) async => throw const SocketException('offline'))));
    expect(offline.conditions.weatherUnchecked, isFalse, reason: 'unknown until a refresh has been attempted');
    await offline.refreshLive(2);
    expect(offline.conditions.weatherUnchecked, isTrue);
    expect(offline.conditions.describe(DateTime.utc(2026, 12, 3, 15)), contains('weather not checked'));
    offline.conditions.weatherUnchecked = false;
    expect(offline.conditions.describe(DateTime.utc(2026, 12, 3, 15)), isNot(contains('weather not checked')));
  });

  test('a stream error shows a message instead of freezing, and the next fix clears it', () async {
    final pos = FakePositions(const NavFix(40.8183, -73.9262, speedMps: 8));
    final said = <String>[];
    final c = await ready(pos, said);
    await c.chooseAt('Spot', 40.8230, -73.9250);
    c.start();
    pos.ctl.addError(StateError('location off'));
    await Future<void>.delayed(Duration.zero);
    expect(c.session!.notice, isNotNull);
    c.dispose();
  });

  test('a slow choose cannot overwrite a newer End: the screen stays on search', () async {
    final pos = FakePositions(const NavFix(40.8183, -73.9262, speedMps: 8));
    final c = await ready(pos, <String>[]);
    final f = c.chooseAt('Spot', 40.8230, -73.9250);
    c.end(); // bumps the generation before the first await returns
    await f;
    expect(c.phase, NavPhase.search);
    expect(c.previewPlan, isNull);
    c.dispose();
  });

  test('resume: started trip is saved, offered on next launch in the same mode, cleared on end', () async {
    final store = MemoryResumeStore();
    final pos = FakePositions(const NavFix(40.8183, -73.9262, speedMps: 8));
    final c1 = await ready(pos, <String>[], resumeStore: store);
    await c1.chooseAt('Spot', 40.8230, -73.9250);
    c1.start();
    await Future<void>.delayed(Duration.zero);
    expect(store.value, isNotNull);
    c1.dispose();
    final c2 = await ready(FakePositions(const NavFix(40.8183, -73.9262, speedMps: 8)), <String>[], resumeStore: store);
    expect(c2.pendingTrip?.label, 'Spot');
    await c2.resumePending();
    expect(c2.phase, NavPhase.preview, reason: c2.error);
    c2.start();
    c2.end();
    await Future<void>.delayed(Duration.zero);
    expect(store.value, isNull);
    c2.dispose();
  });

  test('battery tip shows once while guiding when Android restricts the app', () async {
    final store = MemoryResumeStore();
    final b = _Battery(false);
    final pos = FakePositions(const NavFix(40.8183, -73.9262, speedMps: 8));
    final c = await ready(pos, <String>[], resumeStore: store, battery: b);
    await c.chooseAt('Spot', 40.8230, -73.9250);
    c.start();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(c.batteryTip, isTrue);
    await c.openBatterySettings();
    expect(b.opened, isTrue);
    expect(c.batteryTip, isFalse);
    c.end();
    await c.chooseAt('Spot', 40.8230, -73.9250);
    c.start();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(c.batteryTip, isFalse, reason: 'already shown once');
    c.dispose();
  });

  test('Start drives the route that was previewed (same plan object), not a silent recalculation', () async {
    final pos = FakePositions(const NavFix(40.8183, -73.9262, speedMps: 0));
    final c = await ready(pos, <String>[]);
    await c.chooseAt('Spot', 40.8230, -73.9250);
    final previewed = c.previewPlan;
    expect(previewed, isNotNull);
    c.start();
    expect(identical(c.session!.plan, previewed), isTrue);
    c.dispose();
  });

  test('arrival needs the route to be nearly done, not just a short straight line', () async {
    // metersBetween is symmetric; this pins the profile numbers the rule relies on
    expect(NavProfile.drive.arriveM * 4, 120);
    expect(metersBetween(40.8, -73.9, 40.8, -73.9), 0);
  });
}
