// ignore_for_file: deprecated_member_use
// Browser preview: pure-Dart engine + synthetic seed, no native plugins (no SQLite, OCR, Bluetooth, car bridge).
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:maplibre_gl/maplibre_gl.dart';

import 'core/engine/rule_evaluator.dart';
import 'core/location/geo_utils.dart';
import 'core/models/curb_models.dart';
import 'core/models/override_state.dart';
import 'core/models/vehicle_profile.dart';
import 'core/theme/app_theme.dart';

void main() => runApp(const WebPreviewApp());

class WebPreviewApp extends StatelessWidget {
  const WebPreviewApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Bronx CurbWatch (web preview)',
        debugShowCheckedModeBanner: false,
        // English only for now; add locales here when localisation begins.
        locale: const Locale('en', 'US'),
        supportedLocales: const [Locale('en', 'US')],
        theme: buildAppTheme(),
        home: const PreviewScreen(),
      );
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
  _Seed? _seed;
  MapLibreMapController? _map;
  bool _styleReady = false;
  VehicleClass _vc = VehicleClass.civilianPov;
  Mission _mission = Mission.parkUnattended;
  late DateTime _now = _initialNow();
  final Map<String, String> _circleToSeg = {};
  Map<String, CurbVerdict> _verdicts = {};
  CurbSegment? _selected;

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
    _Seed.load().then((s) {
      if (!mounted) return;
      setState(() => _seed = s);
      _recompute();
    });
  }

  void _recompute() {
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
        circleRadius: 11,
        circleColor: CurbColors.hexForVerdict(v.verdict),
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

  void _onMapCreated(MapLibreMapController c) {
    _map = c;
    c.onCircleTapped.add((circle) {
      final id = _circleToSeg[circle.id];
      final seg = _seed?.segments.where((e) => e.segmentId == id).firstOrNull;
      if (seg != null) setState(() => _selected = seg);
    });
  }

  String _fmt(DateTime t) {
    final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
    return '${const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][t.weekday - 1]} $h:${t.minute.toString().padLeft(2, '0')} ${t.hour >= 12 ? 'PM' : 'AM'}';
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.of(context).size.width > 900;
    final panel = _controls();
    return Scaffold(
      body: _seed == null
          ? const Center(child: CircularProgressIndicator())
          : Flex(direction: wide ? Axis.horizontal : Axis.vertical, children: [
              Expanded(
                flex: 3,
                child: MapLibreMap(
                  styleString: 'https://tiles.openfreemap.org/styles/liberty',
                  initialCameraPosition: const CameraPosition(target: LatLng(40.835, -73.905), zoom: 12.6),
                  onMapCreated: _onMapCreated,
                  onStyleLoadedCallback: () {
                    _styleReady = true;
                    _redraw();
                  },
                ),
              ),
              SizedBox(width: wide ? 400 : null, height: wide ? null : 330, child: panel),
            ]),
    );
  }

  Widget _controls() {
    final seg = _selected;
    final v = seg == null ? null : _verdicts[seg.segmentId];
    return Material(
      color: CurbColors.surface,
      child: SafeArea(
        child: ListView(padding: const EdgeInsets.all(16), children: [
          Text('Bronx CurbWatch', style: Theme.of(context).textTheme.titleLarge),
          const Text('Web preview. Synthetic demo data, not real Bronx curbs. Android/iOS app adds GPS, OCR, alarms and car displays.', style: TextStyle(fontSize: 12, color: Colors.white60)),
          const SizedBox(height: 14),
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
          Text('All curbs (tap to inspect)', style: Theme.of(context).textTheme.titleSmall),
          for (final e in _seed!.segments)
            if (_verdicts[e.segmentId] != null)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                selected: _selected?.segmentId == e.segmentId,
                leading: Icon(CurbColors.iconForVerdict(_verdicts[e.segmentId]!.verdict), color: CurbColors.forVerdict(_verdicts[e.segmentId]!.verdict), size: 20),
                title: Text('${e.displayName} · ${e.sideName}'),
                onTap: () => setState(() => _selected = e),
              ),
          const Divider(height: 28),
          if (seg == null || v == null)
            const Text('Tap a dot on the map or a curb above to inspect it.')
          else ...[
            Row(children: [
              Icon(CurbColors.iconForVerdict(v.verdict), color: CurbColors.forVerdict(v.verdict)),
              const SizedBox(width: 8),
              Expanded(child: Text(seg.displayName, style: Theme.of(context).textTheme.titleMedium)),
            ]),
            Text('${seg.sideName} curb · ${seg.usableCurbLengthFt.toStringAsFixed(0)} ft usable', style: const TextStyle(fontSize: 12)),
            const SizedBox(height: 8),
            Text(CurbColors.labelForVerdict(v.verdict).toUpperCase(), style: TextStyle(color: CurbColors.forVerdict(v.verdict), fontWeight: FontWeight.w700, fontSize: 12)),
            Text(v.headline),
            if (v.moveBy != null) Text('Move by ${_fmt(v.moveBy!)}'),
            const SizedBox(height: 8),
            for (final f in v.findings)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text('• ${f.title}: ${f.detail}', style: const TextStyle(fontSize: 12)),
              ),
          ],
        ]),
      ),
    );
  }
}
