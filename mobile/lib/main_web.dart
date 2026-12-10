// ignore_for_file: deprecated_member_use
// Browser preview: pure-Dart engine + synthetic seed, no native plugins (no SQLite, OCR, Bluetooth, car bridge).
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:maplibre_gl/maplibre_gl.dart';

import 'core/app_bootstrap.dart';
import 'core/engine/rule_evaluator.dart';
import 'core/l10n/curb_l10n.dart';
import 'core/location/geo_utils.dart';
import 'core/location/pinpoint_engine.dart';
import 'core/models/curb_models.dart';
import 'core/models/override_state.dart';
import 'core/models/vehicle_profile.dart';
import 'core/settings/app_settings.dart';
import 'web/web_prefs.dart';
import 'core/theme/app_theme.dart';
import 'features/map/answer_pill.dart';
import 'features/map/map_overlay_layout.dart';
import 'features/map/verdict_hero.dart';
import 'web/iphone_frame.dart';
import 'features/map/experience/accuracy_ring_layer.dart';

void main() => runApp(const WebPreviewApp());

class WebPreviewApp extends StatelessWidget {
  const WebPreviewApp({super.key});
  @override
  Widget build(BuildContext context) => const CurbWatchMaterialApp(title: 'Bronx CurbWatch (web preview)', home: IphoneFrame(child: PreviewScreen()));
}

class _Seed {
  _Seed(this.segments, this.rules, this.meters, this.overlays, this.hydrants);
  final List<CurbSegment> segments;
  final Map<String, List<SignRule>> rules;
  final Map<String, MeterZone> meters;
  final List<OverlayZone> overlays;
  final List<GeoPoint> hydrants;

  static Future<_Seed> load() async {
    final j = jsonDecode(await rootBundle.loadString('assets/web/seed.json')) as Map<String, dynamic>;
    List<Map<String, Object?>> t(String k) => [for (final r in j[k] as List) Map<String, Object?>.from(r as Map)];
    final rules = <String, List<SignRule>>{};
    for (final r in t('sign_rules')) {
      final s = SignRule.fromRow(r);
      rules.putIfAbsent(s.segmentId, () => []).add(s);
    }
    final meters = <String, MeterZone>{};
    for (final r in t('meter_zones')) {
      final m = MeterZone.fromRow(r);
      if (m.segmentId != null) meters[m.segmentId!] = m;
    }
    return _Seed(
      [for (final r in t('curb_segments')) CurbSegment.fromRow(r)],
      rules,
      meters,
      [for (final r in t('overlays')) OverlayZone.fromRow(r)],
      [for (final r in t('hydrants')) GeoPoint((r['lat'] as num).toDouble(), (r['lng'] as num).toDouble())],
    );
  }
}

class PreviewScreen extends StatefulWidget {
  const PreviewScreen({super.key});
  @override
  State<PreviewScreen> createState() => _PreviewScreenState();
}

class _PreviewScreenState extends State<PreviewScreen> {
  static const _bronx = LatLng(40.835, -73.905);
  _Seed? _seed;
  MapLibreMapController? _map;
  bool _styleReady = false;
  int _styleGen = 0;
  late final AccuracyRingLayer _ring = AccuracyRingLayer(
      controller: () => _map,
      isReady: () => _styleReady,
      styleGen: () => _styleGen,
      isDark: () => CurbColors.palette.brightness == Brightness.dark);
  final PinpointSource _pinpointSource = GeolocatorPinpointSource();
  bool _locating = false;
  String _locateStatus = '';
  VehicleClass _vc = VehicleClass.civilianPov;
  Mission _mission = Mission.parkUnattended;
  late DateTime _now = _initialNow();
  final Map<String, String> _circleToSeg = {};
  Map<String, CurbVerdict> _verdicts = {};
  CurbSegment? _selected;
  LatLng _center = _bronx;

  // The same customisation options as the phone app (Settings > Map).
  bool _answerPill = true;
  AnswerSize _answerSize = AnswerSize.standard;
  ActionSide _actionSide = ActionSide.right;

  _Panel _panel = _Panel.none;

  static DateTime _initialNow() {
    final w = NycClock.nowWall();
    return DateTime.utc(w.year, w.month, w.day, w.hour, (w.minute ~/ 15) * 15);
  }

  VehicleProfile get _profile => VehicleProfile.civilianDefault.copyWith(
        vehicleClass: _vc,
        lengthFeet: _vc.defaultLengthFeet,
        heightFeet: _vc.defaultHeightFeet,
        widthFeet: _vc.defaultWidthFeet,
        licensePlate: 'DEMO123',
      );

  @override
  void initState() {
    super.initState();
    WebPrefs.read().then((raw) {
      if (!mounted) return;
      final p = WebPrefs.parse(raw,
          sizes: AnswerSize.values.length,
          sides: ActionSide.values.length,
          vehicles: VehicleClass.values.length,
          missions: Mission.values.length);
      setState(() {
        _answerPill = p.answerPill;
        _answerSize = AnswerSize.values[p.answerSize];
        _actionSide = ActionSide.values[p.actionSide];
        _vc = VehicleClass.values[p.vehicle];
        _mission = Mission.values[p.mission];
      });
      _recompute();
    });
    _Seed.load().then((s) {
      if (!mounted) return;
      setState(() => _seed = s);
      _recompute();
    });
  }

  void _savePrefs() => WebPrefs(
        answerPill: _answerPill,
        answerSize: _answerSize.index,
        actionSide: _actionSide.index,
        vehicle: _vc.index,
        mission: _mission.index,
      ).write();

  void _recompute() {
    _savePrefs();
    final s = _seed;
    if (s == null) return;
    final ov = OverrideState.offlineFallback(_now);
    final out = <String, CurbVerdict>{};
    for (final seg in s.segments) {
      double? hyd;
      for (final h in s.hydrants) {
        final d = haversineM(seg.lat, seg.lng, h.lat, h.lng) * feetPerMeter;
        if (hyd == null || d < hyd) hyd = d;
      }
      out[seg.segmentId] = RuleEvaluator.evaluate(EvalInput(
        segment: seg,
        rules: s.rules[seg.segmentId] ?? const [],
        profile: _profile,
        mission: _mission,
        now: _now,
        overrides: ov,
        overlays: s.overlays.where((o) => o.contains(seg.lat, seg.lng)).toList(),
        hydrantDistanceFt: hyd,
        meter: s.meters[seg.segmentId],
      ));
    }
    setState(() => _verdicts = out);
    _redraw();
  }

  static String _hex(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

  Future<void> _redraw() async {
    final m = _map, s = _seed;
    if (m == null || s == null || !_styleReady) return;
    await m.clearCircles();
    _circleToSeg.clear();
    final opts = <CircleOptions>[];
    for (final seg in s.segments) {
      final v = _verdicts[seg.segmentId];
      if (v == null) continue;
      opts.add(CircleOptions(
        geometry: LatLng(seg.lat, seg.lng),
        circleRadius: 12,
        circleColor: _hex(CurbColors.colorForAnswer(v.answer)),
        circleStrokeColor: '#FFFFFF',
        circleStrokeWidth: 2,
      ));
    }
    final circles = await m.addCircles(opts);
    var i = 0;
    for (final seg in s.segments) {
      if (_verdicts[seg.segmentId] == null) continue;
      _circleToSeg[circles[i++].id] = seg.segmentId;
    }
  }

  @override
  void dispose() {
    _ring.dispose();
    super.dispose();
  }

  /// Pinpoint me in the browser: the same engine as the phone app (samples until accurate, never shows a stale position as
  /// live), through the browser's location API. Needs https or localhost and the user's permission.
  Future<void> _locate() async {
    if (_locating) return;
    setState(() {
      _locating = true;
      _locateStatus = const PinpointMessage(PinpointMessageKind.finding).text(CurbL10n.t);
    });
    final o = await _pinpointSource.locate();
    if (!mounted) return;
    final r = o.result;
    setState(() {
      _locating = false;
      _locateStatus = r == null
          ? PinpointEngine.describeFailure(o.failure ?? PinpointFailure.noFix, l: CurbL10n.t)
          : PinpointEngine.describe(r, l: CurbL10n.t);
    });
    if (r == null) return;
    if (r.isStale) {
      unawaited(_ring.clear());
    } else {
      unawaited(_ring.show(r.lat, r.lng, r.accuracyM));
      _center = LatLng(r.lat, r.lng);
    }
    await _map?.animateCamera(CameraUpdate.newLatLngZoom(LatLng(r.lat, r.lng), r.zoom));
  }

  void _onMapCreated(MapLibreMapController c) {
    _map = c;
    c.onCircleTapped.add((circle) {
      final id = _circleToSeg[circle.id];
      final seg = _seed?.segments.where((e) => e.segmentId == id).firstOrNull;
      if (seg != null) {
        setState(() {
          _selected = seg;
          _panel = _Panel.curb;
        });
      }
    });
  }

  Future<void> _onCameraIdle() async {
    final t = _map?.cameraPosition?.target;
    if (t != null && mounted) setState(() => _center = t);
  }

  /// The curb closest to the middle of the map (or to your fix after Locate me).
  CurbSegment? get _nearest {
    CurbSegment? best;
    var bd = double.infinity;
    for (final e in _seed?.segments ?? const <CurbSegment>[]) {
      if (_verdicts[e.segmentId] == null) continue;
      final d = haversineM(_center.latitude, _center.longitude, e.lat, e.lng);
      if (d < bd) {
        bd = d;
        best = e;
      }
    }
    return best;
  }

  double _distanceTo(CurbSegment e) => haversineM(_center.latitude, _center.longitude, e.lat, e.lng);

  @override
  Widget build(BuildContext context) {
    final seed = _seed;
    if (seed == null) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    final near = _nearest;
    final nv = near == null ? null : _verdicts[near.segmentId];
    return Scaffold(
      body: Stack(children: [
        Positioned.fill(
          child: MapLibreMap(
            styleString: 'https://tiles.openfreemap.org/styles/liberty',
            initialCameraPosition: const CameraPosition(target: _bronx, zoom: 12.6),
            onMapCreated: _onMapCreated,
            onCameraIdle: _onCameraIdle,
            onStyleLoadedCallback: () {
              _styleReady = true;
              _styleGen++;
              _redraw();
              unawaited(_ring.styleReloaded());
            },
          ),
        ),
        MapOverlayLayout(
          actionsOnLeft: _actionSide == ActionSide.left,
          hud: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (_answerPill && near != null && nv != null)
              AnswerPillView(
                verdict: nv,
                street: '${near.displayName} \u00b7 ${near.sideName}',
                distanceM: _distanceTo(near),
                answerSp: _answerSize.heroSp,
                nowWall: _now,
                onOpen: () => setState(() {
                  _selected = near;
                  _panel = _Panel.curb;
                }),
              ),
            if (_locateStatus.isNotEmpty)
              Material(
                color: CurbColors.surface.withValues(alpha: 0.95),
                borderRadius: BorderRadius.circular(12),
                child: Padding(padding: const EdgeInsets.all(8), child: Text(_locateStatus, key: const ValueKey('web-locate-status'), style: const TextStyle(fontSize: 12))),
              ),
          ]),
          panel: const SizedBox.shrink(),
          actions: Column(mainAxisSize: MainAxisSize.min, children: [
            FloatingActionButton.small(
              key: const ValueKey('web-locate'),
              heroTag: 'locate',
              tooltip: 'Locate me (uses your browser location)',
              onPressed: _locating ? null : _locate,
              child: _locating ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.my_location),
            ),
            const SizedBox(height: 10),
            FloatingActionButton.small(
              key: const ValueKey('web-settings'),
              heroTag: 'settings',
              tooltip: 'Options',
              onPressed: () => setState(() => _panel = _panel == _Panel.options ? _Panel.none : _Panel.options),
              child: const Icon(Icons.tune),
            ),
          ]),
        ),
        if (_panel != _Panel.none) ...[
          Positioned.fill(child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: () => setState(() => _panel = _Panel.none), child: ColoredBox(color: Colors.black.withValues(alpha: 0.25)))),
          Align(alignment: Alignment.bottomCenter, child: _sheet(context)),
        ],
      ]),
    );
  }

  Widget _sheet(BuildContext context) {
    final mq = MediaQuery.of(context);
    final maxH = (mq.size.height - mq.padding.top) * 0.82;
    return Material(
      key: const ValueKey('web-sheet'),
      color: CurbColors.surface,
      elevation: 12,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxH, maxWidth: 560),
        child: ListView(
          padding: EdgeInsets.fromLTRB(16 + mq.padding.left, 10, 16 + mq.padding.right, 16 + mq.padding.bottom),
          shrinkWrap: true,
          children: [
            Center(child: Container(width: 40, height: 4, margin: const EdgeInsets.only(bottom: 10), decoration: BoxDecoration(color: Colors.grey.shade500, borderRadius: BorderRadius.circular(2)))),
            if (_panel == _Panel.curb) ..._curbSheet() else ..._optionsSheet(),
          ],
        ),
      ),
    );
  }

  List<Widget> _curbSheet() {
    final seg = _selected;
    final v = seg == null ? null : _verdicts[seg.segmentId];
    if (seg == null || v == null) return const [Text('Tap a dot on the map to inspect a curb.')];
    return [
      Text(seg.displayName, style: Theme.of(context).textTheme.titleLarge),
      Text('${seg.sideName} curb \u00b7 ${seg.usableCurbLengthFt.toStringAsFixed(0)} ft usable \u00b7 ${_fmt(_now)}', style: const TextStyle(fontSize: 12)),
      const SizedBox(height: 10),
      VerdictHero(verdict: v, nowWall: _now, answerSp: _answerSize.heroSp),
      const SizedBox(height: 12),
      Text('Details', style: Theme.of(context).textTheme.titleSmall),
      for (final f in v.findings)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('\u2022 ${f.title}: ${f.detail}', style: const TextStyle(fontSize: 13)),
        ),
      if (v.findings.isEmpty) const Padding(padding: EdgeInsets.only(top: 6), child: Text('No posted rule applies at this time.')),
    ];
  }

  List<Widget> _optionsSheet() {
    return [
      Text('Options', style: Theme.of(context).textTheme.titleLarge),
      const Text('Web preview. Synthetic demo data, not real Bronx curbs. The phone app adds GPS, OCR, alarms and car displays.', style: TextStyle(fontSize: 12)),
      const SizedBox(height: 12),
      DropdownButtonFormField<VehicleClass>(
        initialValue: _vc,
        decoration: const InputDecoration(labelText: 'Vehicle'),
        items: [for (final c in VehicleClass.values) DropdownMenuItem(value: c, child: Text('${c.label} (${c.defaultLengthFeet.toStringAsFixed(0)} ft)'))],
        onChanged: (c) {
          if (c == null) return;
          _vc = c;
          _recompute();
        },
      ),
      const SizedBox(height: 10),
      Wrap(spacing: 8, children: [
        for (final m in Mission.values)
          ChoiceChip(label: Text(m.label), selected: _mission == m, onSelected: (_) {
            _mission = m;
            _recompute();
          }),
      ]),
      const SizedBox(height: 10),
      Text('Time: ${_fmt(_now)}'),
      Slider(
        value: _now.difference(DateTime.utc(_now.year, _now.month, _now.day)).inMinutes.toDouble(),
        min: 0,
        max: 1425,
        divisions: 95,
        onChanged: (x) {
          _now = DateTime.utc(_now.year, _now.month, _now.day).add(Duration(minutes: x.round()));
          _recompute();
        },
      ),
      Row(children: [
        for (final d in [-1, 1])
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(right: d < 0 ? 8 : 0),
              child: OutlinedButton(
                onPressed: () {
                  _now = _now.add(Duration(days: d));
                  _recompute();
                },
                child: Text(d < 0 ? 'Previous day' : 'Next day'),
              ),
            ),
          ),
      ]),
      const Divider(height: 28),
      Text('Map', style: Theme.of(context).textTheme.titleSmall),
      SwitchListTile(
        key: const ValueKey('opt-answer-pill'),
        contentPadding: EdgeInsets.zero,
        title: const Text('Answer pill'),
        subtitle: const Text('Shows the nearest curb\'s answer above the map.'),
        value: _answerPill,
        onChanged: (x) {
          setState(() => _answerPill = x);
          _savePrefs();
        },
      ),
      const Text('Answer size'),
      const SizedBox(height: 6),
      SegmentedButton<AnswerSize>(
        key: const ValueKey('opt-answer-size'),
        segments: [for (final a in AnswerSize.values) ButtonSegment(value: a, label: Text(a.label))],
        selected: {_answerSize},
        onSelectionChanged: (x) {
          setState(() => _answerSize = x.first);
          _savePrefs();
        },
      ),
      const SizedBox(height: 12),
      const Text('Map buttons side'),
      const SizedBox(height: 6),
      SegmentedButton<ActionSide>(
        key: const ValueKey('opt-action-side'),
        segments: [for (final a in ActionSide.values) ButtonSegment(value: a, label: Text(a.label))],
        selected: {_actionSide},
        onSelectionChanged: (x) {
          setState(() => _actionSide = x.first);
          _savePrefs();
        },
      ),
      const Divider(height: 28),
      Text('All curbs (tap to inspect)', style: Theme.of(context).textTheme.titleSmall),
      for (final e in _seed!.segments)
        if (_verdicts[e.segmentId] != null)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(CurbColors.iconForAnswer(_verdicts[e.segmentId]!.answer), color: CurbColors.textForAnswer(_verdicts[e.segmentId]!.answer), size: 22),
            title: Text('${e.displayName} \u00b7 ${e.sideName}'),
            subtitle: Text(CurbColors.labelForAnswer(_verdicts[e.segmentId]!.answer)),
            onTap: () => setState(() {
              _selected = e;
              _panel = _Panel.curb;
            }),
          ),
    ];
  }

  String _fmt(DateTime t) {
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return '${const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][t.weekday - 1]} $h:${t.minute.toString().padLeft(2, '0')} ${t.hour >= 12 ? 'PM' : 'AM'}';
  }
}

enum _Panel { none, curb, options }
