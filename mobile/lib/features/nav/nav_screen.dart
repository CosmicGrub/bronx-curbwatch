// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../../core/diagnostics/crash_log.dart';
import '../../core/l10n/curb_l10n.dart';
import '../../core/nav/foreground_location.dart';
import '../../core/nav/geocoder.dart';
import '../../core/nav/keep_awake.dart';
import '../../core/nav/router.dart' show RoutePlan;
import '../../core/nav/maneuvers.dart';
import '../../core/nav/nav_session.dart' show NavSession;
import '../../core/nav/nav_strings.dart';
import '../../core/nav/tolls.dart';
import '../../core/nav/nav_geo.dart';
import '../../core/theme/app_theme.dart';
import '../../core/voice/voice_readout.dart';
import '../map/experience/map_basemap.dart';
import 'nav_controller.dart';
import '../../core/ui/adaptive.dart';

/// Geolocator-backed fixes for guidance. Asks for "while in use" location only.
class GeolocatorNavPositions implements NavPositionSource {
  NavFix _fix(Position p) => NavFix(p.latitude, p.longitude,
      speedMps: p.speed >= 0 ? p.speed : null,
      heading: p.heading >= 0 ? p.heading : null,
      accuracyM: p.accuracy,
      timestamp: p.timestamp,
      speedAccuracyMps: p.speedAccuracy > 0 ? p.speedAccuracy : null,
      isMocked: p.isMocked);

  Future<bool> _allowed() async {
    if (!await Geolocator.isLocationServiceEnabled()) return false;
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
    return perm == LocationPermission.whileInUse || perm == LocationPermission.always;
  }

  @override
  Future<NavFix?> current() async {
    try {
      if (!await _allowed()) return null;
      final p = await Geolocator.getCurrentPosition(locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 12)));
      return _fix(p);
    } catch (e, st) {
      CrashLog.recordError('nav current position', e, st);
      final last = await Geolocator.getLastKnownPosition();
      return last == null ? null : _fix(last);
    }
  }

  @override
  Stream<NavFix> stream() => Geolocator.getPositionStream(locationSettings: ForegroundLocation.instance.guidanceSettings(strings: NavStrings.current())).map(_fix);
}

/// "Drive to ...": search, route preview, live turn-by-turn, arrival. Pops with `'park'` when the driver taps "Park here".
class NavScreen extends StatefulWidget {
  const NavScreen({super.key, this.positions, this.voice, this.walking = false, this.initialLabel, this.initialLat, this.initialLng});
  final NavPositionSource? positions;
  final VoiceReadout? voice;

  /// On-foot mode: walking graph and speed, no tolls, speed limit or driving wording.
  final bool walking;

  /// Start already routed to this spot (for example "walk to my car").
  final String? initialLabel;
  final double? initialLat, initialLng;

  @override
  State<NavScreen> createState() => _NavScreenState();
}

class _NavScreenState extends State<NavScreen> {
  late final NavController c;
  late final VoiceReadout _voice;

  /// Words for this screen, taken once when it opens (the language picker lives in Settings, not here).
  final NavStrings _s = NavStrings.current();

  /// True once the phone has said it has no voice for the active language; guidance then stays silent and says so.
  bool _voiceMissing = false;
  MapLibreMapController? _map;
  bool _styleReady = false;
  RoutePlan? _drawnPlan;
  bool _drawnOnce = false;
  final _query = TextEditingController();
  Timer? _debounce;
  static const _src = 'nav-route', _dst = 'nav-dest';

  @override
  void initState() {
    super.initState();
    _voice = widget.voice ?? VoiceReadout();
    c = NavController(positions: widget.positions ?? GeolocatorNavPositions(), speak: _say, walking: widget.walking, strings: _s, resumeStore: SharedResumeStore());
    c.addListener(_onChange);
    unawaited(c.init().then((_) {
      final la = widget.initialLat, ln = widget.initialLng;
      if (la != null && ln != null && mounted) return c.chooseAt(widget.initialLabel ?? _s.defaultDestination, la, ln);
    }));
  }

  /// Speaks in the language of the text. If the phone has no voice for it, nothing is read (an English voice must never read
  /// Spanish or Korean text) and the guidance card says so.
  void _say(String text) => unawaited(_voice.speak(text, languages: CurbL10n.current.ttsTags).then((ok) {
        if (!ok && !_voiceMissing && mounted) setState(() => _voiceMissing = true);
      }));

  @override
  void dispose() {
    _debounce?.cancel();
    c.removeListener(_onChange);
    _setAwake(false);
    c.dispose();
    _query.dispose();
    unawaited(_voice.stop());
    super.dispose();
  }

  NavPhase? _lastPhase;
  bool _awake = false;
  void _setAwake(bool on) {
    if (on == _awake) return;
    _awake = on;
    unawaited(on ? KeepAwake.instance.acquire() : KeepAwake.instance.release());
  }

  void _onChange() {
    if (!mounted) return;
    setState(() {});
    _setAwake(c.phase == NavPhase.guiding);
    final phaseChanged = _lastPhase != c.phase;
    _lastPhase = c.phase;
    unawaited(_drawRoute(fit: phaseChanged && c.phase == NavPhase.preview));
    if (c.phase == NavPhase.guiding && c.lastFix != null) _followCamera();
  }

  Future<void> _drawRoute({bool fit = false}) async {
    final m = _map;
    if (m == null || !_styleReady) return;
    final plan = c.shownPlan;
    // The route only changes on a new plan or a restyle; a GPS fix (once a second) used to rebuild and resend the whole line.
    if (!fit && _drawnOnce && identical(plan, _drawnPlan)) return;
    final line = plan == null
        ? <String, Object?>{'type': 'FeatureCollection', 'features': <Object>[]}
        : {
            'type': 'FeatureCollection',
            'features': [
              {
                'type': 'Feature',
                'properties': <String, Object?>{},
                'geometry': {
                  'type': 'LineString',
                  'coordinates': [for (final p in plan.geometry) [p.lng, p.lat]],
                },
              }
            ],
          };
    final dest = plan == null
        ? <String, Object?>{'type': 'FeatureCollection', 'features': <Object>[]}
        : {
            'type': 'FeatureCollection',
            'features': [
              {
                'type': 'Feature',
                'properties': <String, Object?>{},
                'geometry': {'type': 'Point', 'coordinates': [plan.geometry.last.lng, plan.geometry.last.lat]},
              }
            ],
          };
    try {
      await m.setGeoJsonSource(_src, line);
      await m.setGeoJsonSource(_dst, dest);
      _drawnPlan = plan;
      _drawnOnce = true;
      if (fit && plan != null) {
        final lats = plan.geometry.map((p) => p.lat), lngs = plan.geometry.map((p) => p.lng);
        await m.moveCamera(CameraUpdate.newLatLngBounds(
            LatLngBounds(southwest: LatLng(lats.reduce(math.min), lngs.reduce(math.min)), northeast: LatLng(lats.reduce(math.max), lngs.reduce(math.max))),
            left: 40, right: 40, top: 120, bottom: 260));
      }
    } catch (_) {
      // silent-ok: the map may be mid-restyle; the next change redraws the route
    }
  }

  void _followCamera() {
    final f = c.lastFix, m = _map;
    if (f == null || m == null) return;
    final moving = (f.speedMps ?? 0) > 2 && f.heading != null;
    unawaited(m.moveCamera(CameraUpdate.newCameraPosition(CameraPosition(
        target: LatLng(f.lat, f.lng), zoom: (f.speedMps ?? 0) > 18 ? 15.5 : 16.8, bearing: moving ? f.heading! : 0, tilt: 0))));
  }

  Future<void> _onStyleLoaded() async {
    final m = _map;
    if (m == null) return;
    const empty = {'type': 'FeatureCollection', 'features': <Object>[]};
    try {
      await m.addGeoJsonSource(_src, empty);
      await m.addGeoJsonSource(_dst, empty);
      await m.addLineLayer(_src, 'nav-casing',
          const LineLayerProperties(lineColor: '#10151C', lineWidth: 11.0, lineOpacity: 0.55, lineCap: 'round', lineJoin: 'round'),
          enableInteraction: false);
      await m.addLineLayer(_src, 'nav-line',
          const LineLayerProperties(lineColor: '#4C9AFF', lineWidth: 7.0, lineOpacity: 0.95, lineCap: 'round', lineJoin: 'round'),
          enableInteraction: false);
      await m.addCircleLayer(
          _dst, 'nav-dest-dot', const CircleLayerProperties(circleColor: '#E5484D', circleRadius: 9.0, circleStrokeColor: '#ECECEC', circleStrokeWidth: 3.0),
          enableInteraction: false);
      _styleReady = true;
      _drawnOnce = false; // a new style has empty sources: draw again
      await _drawRoute();
    } catch (e, st) {
      CrashLog.recordError('nav style layers', e, st);
      _styleReady = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = CurbColors.palette;
    return Scaffold(
      body: Stack(children: [
        MapLibreMap(
          styleString: MapBasemap.styleFor(p.brightness),
          initialCameraPosition: const CameraPosition(target: LatLng(40.7306, -73.9352), zoom: 10.5),
          onMapCreated: (ctl) => _map = ctl,
          onStyleLoadedCallback: () => unawaited(_onStyleLoaded()),
          myLocationEnabled: true,
          myLocationTrackingMode: MyLocationTrackingMode.none,
          compassEnabled: false,
          attributionButtonMargins: const math.Point(8, 8),
        ),
        SafeArea(child: _sidePane(_overlay(p))),
      ]),
    );
  }

  /// On a tablet or unfolded Fold the navigation UI is a left-hand pane (map stays visible on the right);
  /// on a phone or the Fold cover screen it is full width as before.
  Widget _sidePane(Widget child) {
    final w = MediaQuery.sizeOf(context).width;
    final max = navPaneMaxWidth(w);
    if (max == null) return child;
    return Align(alignment: Alignment.topLeft, child: ConstrainedBox(constraints: BoxConstraints(maxWidth: max), child: child));
  }

  /// Upcoming turns, only where there is room (not on compact windows, not on short ones).
  Widget _upcoming(CurbPalette p, NavSession s) {
    final size = MediaQuery.sizeOf(context);
    if (!showUpcomingSteps(size.width, size.height)) return const SizedBox.shrink();
    final rows = <Widget>[];
    for (var i = s.stepIndex + 1; i < s.steps.length && rows.length < 4; i++) {
      final st = s.steps[i];
      rows.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          Icon(_icon(st.kind), size: 22, color: p.accent),
          const SizedBox(width: 10),
          Expanded(child: Text(NavText.instruction(st, walking: c.walking, strings: _s), style: TextStyle(color: p.onSurface, fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis)),
        ]),
      ));
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    return Container(
      key: const ValueKey('nav-upcoming'),
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(12), border: Border.all(color: p.surfaceHi)),
      child: Column(children: rows),
    );
  }

  Widget _overlay(CurbPalette p) {
    switch (c.phase) {
      case NavPhase.loading:
        return _card(p, Row(children: [const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5)), const SizedBox(width: 14), Expanded(child: Text(_s.loading))]), top: true);
      case NavPhase.error:
        return _card(
            p,
            Row(children: [
              Expanded(child: Text(c.error ?? _s.somethingWrong)),
              TextButton(onPressed: c.retry, child: Text(_s.tryAgain)),
            ]),
            top: true);
      case NavPhase.search:
        return _searchPanel(p);
      case NavPhase.preview:
        return _previewPanel(p);
      case NavPhase.guiding:
        return _guidePanels(p);
      case NavPhase.arrived:
        return _arrivedPanel(p);
    }
  }

  Widget _card(CurbPalette p, Widget child, {bool top = false, EdgeInsets? margin}) => Align(
        alignment: top ? Alignment.topCenter : Alignment.bottomCenter,
        child: Container(
          margin: margin ?? const EdgeInsets.all(12),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: p.surfaceHi)),
          child: DefaultTextStyle.merge(style: TextStyle(color: p.onSurface, fontSize: 17), child: child),
        ),
      );

  Widget _resumeCard(CurbPalette p) {
    final t = c.pendingTrip!;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(color: p.surfaceHi, borderRadius: BorderRadius.circular(12)),
      child: Row(children: [
        Expanded(child: Text(_s.resumeTrip(t.label), style: TextStyle(color: p.onSurface, fontSize: 16))),
        IconButton(tooltip: _s.resumeTrip(t.label), onPressed: c.resumePending, icon: Icon(Icons.play_arrow, color: p.onSurface)),
        IconButton(tooltip: _s.back, onPressed: c.dismissPending, icon: Icon(Icons.close, color: p.onSurface)),
      ]),
    );
  }

  Widget _batteryCard(CurbPalette p) => Container(
        margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 6),
        decoration: BoxDecoration(color: p.surfaceHi, borderRadius: BorderRadius.circular(12)),
        child: Row(children: [
          Expanded(child: Text(_s.batteryTip, style: TextStyle(color: p.onSurface, fontSize: 15))),
          TextButton(onPressed: c.openBatterySettings, child: Text(_s.batteryOpen)),
          IconButton(tooltip: _s.back, onPressed: c.dismissBatteryTip, icon: Icon(Icons.close, color: p.onSurface)),
        ]),
      );

  Widget _searchPanel(CurbPalette p) {
    return Column(children: [
      if (c.pendingTrip != null) _resumeCard(p),
      Container(
        margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 4),
        decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: p.surfaceHi)),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            IconButton(tooltip: _s.back, onPressed: () => Navigator.of(context).maybePop(), icon: Icon(Icons.arrow_back, color: p.onSurface)),
            Expanded(
              child: TextField(
                controller: _query,
                autofocus: true,
                style: TextStyle(color: p.onSurface, fontSize: 18),
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                    hintText: _s.searchHint,
                    hintStyle: TextStyle(color: p.onSurface.withValues(alpha: 0.7)),
                    border: InputBorder.none),
                onChanged: (v) {
                  _debounce?.cancel();
                  _debounce = Timer(const Duration(milliseconds: 250), () => c.search(v));
                },
                onSubmitted: c.search,
              ),
            ),
          ]),
          if (c.error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Row(children: [
                Expanded(child: Text(c.error!, style: TextStyle(color: p.restrictedText, fontSize: 15))),
                if (c.error == _s.errTurnOnLocation)
                  TextButton(onPressed: () => Geolocator.openLocationSettings(), child: Text(_s.openSettings)),
              ]),
            ),
          if (c.results.isNotEmpty)
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.45),
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: c.results.length,
                itemBuilder: (_, i) => _resultTile(p, c.results[i]),
              ),
            ),
        ]),
      ),
    ]);
  }

  Widget _resultTile(CurbPalette p, GeoResult r) {
    final icon = switch (r.kind) {
      GeoKind.address => Icons.home_outlined,
      GeoKind.intersection => Icons.add_road,
      GeoKind.street => Icons.route,
    };
    return InkWell(
      onTap: () {
        FocusScope.of(context).unfocus();
        unawaited(c.choose(r));
      },
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(children: [
            Icon(icon, color: p.accent),
            const SizedBox(width: 14),
            Expanded(child: Text(r.label, style: TextStyle(color: p.onSurface, fontSize: 17))),
          ]),
        ),
      ),
    );
  }

  Widget _previewPanel(CurbPalette p) {
    final plan = c.previewPlan!;
    final arrive = DateTime.now().add(Duration(seconds: plan.timeS.round()));
    final hh = arrive.hour % 12 == 0 ? 12 : arrive.hour % 12;
    final mm = arrive.minute.toString().padLeft(2, '0');
    final ap = arrive.hour >= 12 ? 'PM' : 'AM';
    return _card(
        p,
        Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(c.destination?.label ?? '', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          Text(_s.summaryArrive(routeSummary(plan, strings: _s), '$hh:$mm $ap')),
          const SizedBox(height: 6),
          if (c.conditionsNote.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(_s.accountsFor(c.conditionsNote), style: TextStyle(color: p.onSurface.withValues(alpha: 0.9), fontSize: 15)),
            ),
          ..._tollLines(p),
          if (!c.walking) ...[
            Text(_s.speedCameras,
                style: TextStyle(color: p.onSurface.withValues(alpha: 0.8), fontSize: 14)),
            const SizedBox(height: 4),
          ],
          Text(
              c.walking ? _s.walkingDisclaimer : _s.drivingDisclaimer,
              style: TextStyle(color: p.onSurface.withValues(alpha: 0.8), fontSize: 14)),
          const SizedBox(height: 14),
          Row(children: [
            Expanded(child: SizedBox(height: 56, child: OutlinedButton(onPressed: c.backToSearch, child: Text(_s.back)))),
            const SizedBox(width: 12),
            Expanded(flex: 2, child: SizedBox(height: 56, child: FilledButton(onPressed: c.start, child: Text(_s.start, style: const TextStyle(fontSize: 19))))),
          ]),
        ]));
  }

  /// Toll price, itemised, with the toll settings and a cheaper alternative when there is one.
  List<Widget> _tollLines(CurbPalette p) {
    final prefs = c.tollPrefs;
    if (c.walking || prefs == null || c.data?.conditions.tolls == null) return const [];
    final table = c.data!.conditions.tolls!.table;
    final q = c.quote;
    final muted = TextStyle(color: p.onSurface.withValues(alpha: 0.85), fontSize: 14);
    final alt = c.cheaperPlan, aq = c.cheaperQuote;
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Text(q.hasTolls ? _s.tollsTotal(q.totalText, prefs.payment == TollPayment.ezpass ? _s.payEzpass : _s.payByMail) : _s.noTolls,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
      ),
      for (final i in q.items)
        Padding(
          padding: const EdgeInsets.only(left: 8, bottom: 2),
          child: Text('${_s.tollItemLabel(i.label)}  ${i.dollars < 0 ? '-' : ''}\$${i.dollars.abs().toStringAsFixed(2)}', style: muted),
        ),
      if (alt != null && aq != null)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            Expanded(
              child: Text(
                  _s.cheaperWay(aq.hasTolls ? aq.totalText : _s.noTollsShort, c.cheaperExtraS >= 45 ? _s.extraTime(NavText.duration(c.cheaperExtraS, strings: _s)) : _s.sameTime),
                  style: const TextStyle(fontSize: 16)),
            ),
            FilledButton.tonal(style: FilledButton.styleFrom(minimumSize: const Size(72, 48)), onPressed: c.useCheaperRoute, child: Text(_s.useIt)),
          ]),
        ),
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Wrap(spacing: 8, runSpacing: 6, children: [
          for (final m in TollMode.values)
            ChoiceChip(
              label: Text(switch (m) { TollMode.ignore => _s.tollFastest, TollMode.balanced => _s.tollBalanced, TollMode.avoid => _s.tollAvoid }),
              selected: prefs.mode == m,
              onSelected: (_) => unawaited(c.setTolls(mode: m)),
            ),
          for (final t in TollPayment.values)
            ChoiceChip(
              label: Text(t == TollPayment.ezpass ? _s.payEzpass : _s.noEzpass),
              selected: prefs.payment == t,
              onSelected: (_) => unawaited(c.setTolls(payment: t)),
            ),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(_s.tollRatesNote(table.ratesEffective, table.verifiedOn), style: muted),
      ),
    ];
  }

  /// Speed-limit sign: warm off-white disc with a dark ring (no pure white, no flashing).
  Widget _limitSign(CurbPalette p, int mph) => Semantics(
        label: _s.speedLimitSemantics(mph),
        child: Container(
          width: 58,
          height: 58,
          margin: const EdgeInsets.only(left: 10),
          alignment: Alignment.center,
          decoration: BoxDecoration(color: const Color(0xFFF1EDE3), shape: BoxShape.circle, border: Border.all(color: const Color(0xFF9B2B25), width: 4)),
          child: Text('$mph', style: const TextStyle(color: Color(0xFF14181F), fontSize: 24, fontWeight: FontWeight.w800)),
        ),
      );

  IconData _icon(TurnKind k) => switch (k) {
        TurnKind.depart => Icons.navigation,
        TurnKind.straight => Icons.arrow_upward,
        TurnKind.slightRight => Icons.turn_slight_right,
        TurnKind.right => Icons.turn_right,
        TurnKind.sharpRight => Icons.turn_sharp_right,
        TurnKind.uTurn => Icons.u_turn_left,
        TurnKind.sharpLeft => Icons.turn_sharp_left,
        TurnKind.left => Icons.turn_left,
        TurnKind.slightLeft => Icons.turn_slight_left,
        TurnKind.keepLeft => Icons.fork_left,
        TurnKind.keepRight => Icons.fork_right,
        TurnKind.ramp => Icons.ramp_right,
        TurnKind.arrive => Icons.flag,
      };

  Widget _guidePanels(CurbPalette p) {
    final s = c.session!;
    final next = s.nextStep;
    final then = s.stepIndex + 1 < s.steps.length ? s.steps[s.stepIndex + 1] : null;
    final eta = s.eta;
    final hh = eta.hour % 12 == 0 ? 12 : eta.hour % 12;
    final mm = eta.minute.toString().padLeft(2, '0');
    return Column(children: [
      Container(
        width: double.infinity,
        margin: const EdgeInsets.fromLTRB(12, 12, 12, 0),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: p.surfaceHi)),
        child: Semantics(
          liveRegion: true,
          child: Row(children: [
            Icon(next == null ? Icons.flag : _icon(next.kind), size: 52, color: p.accent),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(NavText.distance(s.distToNextM, strings: _s), style: TextStyle(color: p.onSurface, fontSize: 30, fontWeight: FontWeight.w700)),
                Text(next == null ? _s.arriving : NavText.instruction(next, walking: c.walking, strings: _s), style: TextStyle(color: p.onSurface, fontSize: 19), maxLines: 2, overflow: TextOverflow.ellipsis),
                if (next != null && next.kind == TurnKind.arrive && _s.destinationSide(s.arrivalSide).isNotEmpty)
                  Text(_s.destinationSide(s.arrivalSide), style: TextStyle(color: p.onSurface.withValues(alpha: 0.9), fontSize: 16, fontWeight: FontWeight.w600)),
                if (then != null && next != null && next.legM < 400)
                  Text(NavText.thenLine(then, walking: c.walking, strings: _s), style: TextStyle(color: p.onSurface.withValues(alpha: 0.8), fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
              ]),
            ),
            if (!c.walking && s.speedLimitMph != null) _limitSign(p, s.speedLimitMph!),
          ]),
        ),
      ),
      if (s.notice != null)
        Container(
          margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(color: p.surfaceHi, borderRadius: BorderRadius.circular(12)),
          child: Text(s.notice!, style: TextStyle(color: p.onSurface, fontSize: 16)),
        ),
      _upcoming(p, s),
      if (c.batteryTip) _batteryCard(p),
      if (_voiceMissing)
        Container(
          margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(color: p.surfaceHi, borderRadius: BorderRadius.circular(12)),
          child: Text(_s.voiceUnavailable, style: TextStyle(color: p.onSurface, fontSize: 15)),
        ),
      const Spacer(),
      Container(
        margin: const EdgeInsets.all(12),
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(16), border: Border.all(color: p.surfaceHi)),
        child: Row(children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('${NavText.duration(s.remainingS, strings: _s)} · ${NavText.distance(s.remainingM, strings: _s)}', style: TextStyle(color: p.onSurface, fontSize: 20, fontWeight: FontWeight.w600)),
              Text(
                  s.currentStreet.isEmpty
                      ? _s.arriveEta('$hh:$mm ${eta.hour >= 12 ? 'PM' : 'AM'}')
                      : _s.arriveEtaStreet('$hh:$mm ${eta.hour >= 12 ? 'PM' : 'AM'}', NavText.street(s.currentStreet, strings: _s)),
                  style: TextStyle(color: p.onSurface.withValues(alpha: 0.85), fontSize: 15), maxLines: 1, overflow: TextOverflow.ellipsis),
            ]),
          ),
          IconButton(
              tooltip: c.muted ? _s.unmuteVoice : _s.muteVoice,
              iconSize: 28,
              constraints: const BoxConstraints(minWidth: 52, minHeight: 52),
              onPressed: c.toggleMute,
              icon: Icon(c.muted ? Icons.volume_off : Icons.volume_up, color: p.onSurface)),
          FilledButton.tonal(
              style: FilledButton.styleFrom(minimumSize: const Size(72, 52)),
              onPressed: () {
                c.end();
              },
              child: Text(_s.end)),
        ]),
      ),
    ]);
  }

  Widget _arrivedPanel(CurbPalette p) => _card(
      p,
      Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(_s.youHaveArrived, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Text(c.destination?.label ?? ''),
        if (c.session != null && _s.destinationSide(c.session!.arrivalSide).isNotEmpty) Text(_s.destinationSide(c.session!.arrivalSide), style: const TextStyle(fontWeight: FontWeight.w600)),
        const SizedBox(height: 14),
        Row(children: [
          Expanded(child: SizedBox(height: 56, child: OutlinedButton(onPressed: () => Navigator.of(context).pop(), child: Text(_s.done)))),
          if (!c.walking) ...[
            const SizedBox(width: 12),
            Expanded(flex: 2, child: SizedBox(height: 56, child: FilledButton.icon(onPressed: () => Navigator.of(context).pop('park'), icon: const Icon(Icons.local_parking), label: Text(_s.parkHere)))),
          ],
        ]),
      ]),
      margin: const EdgeInsets.all(12));
}

/// Entry from the map: opens the drive screen; returns true when the driver asked to park on arrival.
Future<bool> openDriveScreen(BuildContext context) async {
  final r = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const NavScreen()));
  return r == 'park';
}

/// Entry from the map when on foot: walk to a searched place, or straight to a known spot such as the saved car.
Future<void> openWalkScreen(BuildContext context, {String? label, double? lat, double? lng}) =>
    Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => NavScreen(walking: true, initialLabel: label, initialLat: lat, initialLng: lng)));

/// Geometry helper for tests and the map: bounds of a route.
({LatLngPoint sw, LatLngPoint ne}) routeBounds(List<LatLngPoint> g) => (
      sw: LatLngPoint(g.map((p) => p.lat).reduce(math.min), g.map((p) => p.lng).reduce(math.min)),
      ne: LatLngPoint(g.map((p) => p.lat).reduce(math.max), g.map((p) => p.lng).reduce(math.max)),
    );
