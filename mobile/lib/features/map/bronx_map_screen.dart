// ignore_for_file: deprecated_member_use
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../../core/engine/rule_evaluator.dart';
import '../../core/location/geo_utils.dart';
import '../../core/models/curb_models.dart';
import '../../core/models/override_state.dart';
import '../../core/models/vehicle_profile.dart';
import '../../core/session/session_controller.dart';
import '../../core/theme/app_theme.dart';
import '../onboarding/profile_lock_sheet.dart';
import '../settings/settings_screen.dart';
import '../vault/receipt_vault_screen.dart';
import 'curb_inspector_sheet.dart';

/// Main screen: live curb-verdict map, HUD (Pay-by-Plate + mission), 1-tap flip, ASP shuffle assistant.
class BronxMapScreen extends StatefulWidget {
  const BronxMapScreen({super.key, required this.controller});
  final SessionController controller;
  @override
  State<BronxMapScreen> createState() => _BronxMapScreenState();
}

class _BronxMapScreenState extends State<BronxMapScreen> {
  static const _style = 'https://tiles.openfreemap.org/styles/liberty';
  SessionController get c => widget.controller;

  MapLibreMapController? _map;
  final Map<String, CurbEval> _bySegment = {};
  final Map<String, String> _circleToSegment = {};
  Timer? _debounce;
  bool _styleReady = false;

  @override
  void initState() {
    super.initState();
    c.addListener(_onChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!c.profileLocked && mounted) showProfileLockSheet(context, c);
    });
  }

  @override
  void dispose() {
    c.removeListener(_onChanged);
    _debounce?.cancel();
    super.dispose();
  }

  void _onChanged() {
    if (!mounted) return;
    setState(() {});
    _redraw();
  }

  Future<void> _redraw() async {
    final m = _map;
    if (m == null || !_styleReady) return;
    await m.clearCircles();
    _circleToSegment.clear();
    _bySegment.clear();
    final items = c.filteredNearby;
    final options = <CircleOptions>[];
    for (final e in items) {
      _bySegment[e.segment.segmentId] = e;
      options.add(CircleOptions(
        geometry: LatLng(e.segment.lat, e.segment.lng),
        circleRadius: 9,
        circleColor: CurbColors.hexForVerdict(e.verdict.verdict),
        circleStrokeColor: '#FFFFFF',
        circleStrokeWidth: 2,
        circleOpacity: 0.92,
      ));
    }
    final circles = await m.addCircles(options, [for (final e in items) {'segmentId': e.segment.segmentId}]);
    for (var i = 0; i < circles.length && i < items.length; i++) {
      _circleToSegment[circles[i].id] = items[i].segment.segmentId;
    }
    final s = c.session;
    if (s != null) {
      await m.addCircle(CircleOptions(geometry: LatLng(s.lat, s.lng), circleRadius: 13, circleColor: '#4DA3FF', circleStrokeColor: '#FFFFFF', circleStrokeWidth: 3));
    }
    if (c.showAce) {
      for (final z in c.overlays.where((o) => o.kind == 'IBZ' || o.kind == 'STADIUM')) {
        await m.addFill(FillOptions(
          geometry: [[for (final p in z.polygon) LatLng(p.lat, p.lng)]],
          fillColor: z.kind == 'STADIUM' ? '#D64545' : '#4DA3FF',
          fillOpacity: 0.18,
          fillOutlineColor: '#FFFFFF',
        ));
      }
    }
  }

  void _onMapCreated(MapLibreMapController ctl) {
    _map = ctl;
    ctl.onCircleTapped.add((circle) {
      final id = _circleToSegment[circle.id];
      final e = id == null ? null : _bySegment[id];
      if (e != null) showCurbInspector(context, c, e);
    });
  }

  void _onCameraIdle() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      final pos = _map?.cameraPosition;
      if (pos == null) return;
      final moved = haversineM(pos.target.latitude, pos.target.longitude, c.viewCenter.lat, c.viewCenter.lng);
      if (moved > 120) await c.refreshNearby(lat: pos.target.latitude, lng: pos.target.longitude);
    });
  }

  Future<void> _locate() async {
    final fix = await c.locateOnly();
    if (fix == null) return;
    await _map?.animateCamera(CameraUpdate.newLatLngZoom(LatLng(fix.lat, fix.lng), 17));
    await c.refreshNearby(lat: fix.lat, lng: fix.lng);
  }

  Future<void> _parkNow() async {
    final fix = await c.parkAtCurrentLocation();
    if (!mounted) return;
    if (fix != null) await _map?.animateCamera(CameraUpdate.newLatLngZoom(LatLng(fix.lat, fix.lng), 17.5));
    _snack(c.statusMessage.isEmpty ? 'Parked' : c.statusMessage);
  }

  void _snack(String s) {
    if (s.isEmpty) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(children: [
        MapLibreMap(
          styleString: _style,
          initialCameraPosition: const CameraPosition(target: LatLng(40.8448, -73.8648), zoom: 15.5),
          onMapCreated: _onMapCreated,
          onStyleLoadedCallback: () {
            _styleReady = true;
            _redraw();
          },
          onCameraIdle: _onCameraIdle,
          myLocationEnabled: true,
          compassEnabled: false,
          attributionButtonMargins: const math.Point(8, 8),
          trackCameraPosition: true,
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(children: [
              _Hud(controller: c, onSettings: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => SettingsScreen(controller: c))), onProfile: () => showProfileLockSheet(context, c), onVault: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ReceiptVaultScreen(controller: c)))),
              const SizedBox(height: 8),
              _MissionChips(controller: c),
              const SizedBox(height: 8),
              _OverrideBanner(controller: c),
              if (c.packIsSynthetic) _DemoBanner(onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => SettingsScreen(controller: c)))),
              if (c.session != null) _SessionCard(controller: c, onEnd: () async {
                await c.endSession();
              }),
              _ShuffleAssistant(controller: c),
              if (c.statusMessage.isNotEmpty && c.session == null) _StatusStrip(text: c.statusMessage),
            ]),
          ),
        ),
        Positioned(
          right: 12,
          bottom: 24,
          child: SafeArea(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.end, children: [
              _MiniFab(icon: Icons.layers, tooltip: 'ACE / zones', active: c.showAce, onTap: () => c.setShowAce(!c.showAce)),
              const SizedBox(height: 8),
              _MiniFab(icon: Icons.directions_subway, tooltip: 'Within 800 m of transit', active: c.transitOnly, onTap: () => c.setTransitOnly(!c.transitOnly)),
              const SizedBox(height: 8),
              _MiniFab(icon: Icons.my_location, tooltip: 'Locate me', onTap: _locate),
              const SizedBox(height: 12),
              FloatingActionButton.extended(
                onPressed: _parkNow,
                icon: const Icon(Icons.local_parking),
                label: Text(c.session == null ? 'I parked here' : 'Re-park'),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}

class _Hud extends StatelessWidget {
  const _Hud({required this.controller, required this.onProfile, required this.onVault, required this.onSettings});
  final VoidCallback onSettings;
  final SessionController controller;
  final VoidCallback onProfile;
  final VoidCallback onVault;
  @override
  Widget build(BuildContext context) {
    final p = controller.profile;
    return Material(
      color: CurbColors.surface.withValues(alpha: 0.96),
      borderRadius: BorderRadius.circular(28),
      elevation: 4,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
        child: Row(children: [
          Icon(controller.profileLocked ? Icons.lock : Icons.lock_open, size: 18, color: controller.profileLocked ? CurbColors.allowed : CurbColors.restricted),
          const SizedBox(width: 8),
          Expanded(
            child: InkWell(
              onTap: onProfile,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(p.payByPlate, style: const TextStyle(fontWeight: FontWeight.w700, letterSpacing: 0.5)),
                Text('${p.vehicleClass.label} · ${p.lengthFeet.toStringAsFixed(0)} ft', style: Theme.of(context).textTheme.bodySmall),
              ]),
            ),
          ),
          IconButton(tooltip: 'Receipt vault', onPressed: onVault, icon: const Icon(Icons.receipt_long)),
          IconButton(tooltip: 'Settings', onPressed: onSettings, icon: const Icon(Icons.settings_outlined)),
        ]),
      ),
    );
  }
}

class _MissionChips extends StatelessWidget {
  const _MissionChips({required this.controller});
  final SessionController controller;
  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          for (final m in Mission.values)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(m.label),
                selected: controller.mission == m,
                onSelected: (_) => controller.setMission(m),
              ),
            ),
        ]),
      );
}

/// Today's / tomorrow's ASP suspensions and winter-weather warnings.
class _OverrideBanner extends StatelessWidget {
  const _OverrideBanner({required this.controller});
  final SessionController controller;
  @override
  Widget build(BuildContext context) {
    final o = controller.overrides;
    final today = NycClock.dateOnly(NycClock.nowWall());
    final tomorrow = today.add(const Duration(days: 1));
    final lines = <(IconData, String)>[];
    final t = o.calendar[today];
    if (t != null && t.type != HolidayType.none) {
      lines.add((Icons.event_available, 'Today: ${t.name}. ${t.type == HolidayType.major ? 'ASP and meters suspended.' : 'ASP suspended; meters still in effect.'}'));
    }
    final n = o.calendar[tomorrow];
    if (n != null && n.type != HolidayType.none) lines.add((Icons.event, 'Tomorrow: ${n.name}. ${n.type == HolidayType.major ? 'ASP and meters suspended.' : 'ASP suspended.'}'));
    if (o.snowAlert) lines.add((Icons.ac_unit, 'Winter weather alert. ASP may be suspended; check 311. Snow emergency routes: no parking.'));
    if (o.floodWarning) lines.add((Icons.water_drop_outlined, 'Flood warning: avoid flood-prone curbs.'));
    if (lines.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: CurbColors.surface.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            for (final l in lines)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(children: [
                  Icon(l.$1, size: 18, color: CurbColors.allowed),
                  const SizedBox(width: 8),
                  Expanded(child: Text(l.$2, style: const TextStyle(fontSize: 12.5))),
                ]),
              ),
          ]),
        ),
      ),
    );
  }
}

/// Banner shown while the app is running on the built-in demo pack.
class _DemoBanner extends StatelessWidget {
  const _DemoBanner({required this.onTap});
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Material(
          color: CurbColors.restricted.withValues(alpha: 0.22),
          borderRadius: BorderRadius.circular(14),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(children: [
                Icon(Icons.science_outlined, size: 18, color: CurbColors.restricted),
                SizedBox(width: 8),
                Expanded(child: Text('Demo data: verdicts are not from real signs. Tap for details.', style: TextStyle(fontSize: 12.5))),
              ]),
            ),
          ),
        ),
      );
}

/// Live "time until you must move" readout (NYC wall clock), refreshed every 20 s.
class _Countdown extends StatefulWidget {
  const _Countdown({required this.target, required this.color, this.big = false});
  final DateTime target; // NYC wall clock
  final Color color;
  final bool big;
  @override
  State<_Countdown> createState() => _CountdownState();
}

class _CountdownState extends State<_Countdown> {
  Timer? _t;
  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  static String fmt(Duration d) {
    if (d.isNegative) return 'now';
    final days = d.inDays, h = d.inHours % 24, m = d.inMinutes % 60;
    if (days > 0) return '${days}d ${h}h';
    if (d.inHours > 0) return '${d.inHours}h ${m}m';
    return '${m}m';
  }

  @override
  Widget build(BuildContext context) {
    final left = widget.target.difference(NycClock.nowWall());
    final urgent = left < const Duration(hours: 1);
    final color = urgent ? CurbColors.forbidden : widget.color;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(children: [
        Icon(Icons.timer_outlined, size: widget.big ? 28 : 20, color: color),
        const SizedBox(width: 6),
        Text(left.isNegative ? 'Move now' : 'Move in ${fmt(left)}',
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: widget.big ? 26 : 17, color: color)),
      ]),
    );
  }
}

class _SessionCard extends StatelessWidget {
  const _SessionCard({required this.controller, required this.onEnd});
  final SessionController controller;
  final VoidCallback onEnd;
  @override
  Widget build(BuildContext context) {
    final seg = controller.sessionSegment;
    final v = controller.sessionVerdict;
    final color = v == null ? CurbColors.accent : CurbColors.forVerdict(v.verdict);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: CurbColors.surface.withValues(alpha: 0.97),
        borderRadius: BorderRadius.circular(18),
        elevation: 4,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(Icons.local_parking, color: color),
              const SizedBox(width: 8),
              Expanded(child: Text(seg == null ? 'Parked' : '${seg.displayName} · ${seg.sideName}', style: const TextStyle(fontWeight: FontWeight.w700))),
              TextButton(onPressed: onEnd, child: const Text('I left')),
            ]),
            if (v != null) Text(v.headline, style: TextStyle(fontSize: controller.drivingMode ? 20 : null, fontWeight: controller.drivingMode ? FontWeight.w700 : null)),
            if (v?.moveBy != null) _Countdown(target: v!.moveBy!, color: color, big: controller.drivingMode),
            if (controller.session?.paidUntil != null)
              Text('Paid until ${_t(NycClock.toWall(controller.session!.paidUntil!))}', style: Theme.of(context).textTheme.bodySmall),
            if (seg?.oppositeSegmentId != null) ...[
              const SizedBox(height: 6),
              // 1-tap curb flip: GPS can put you on the wrong side of the street
              ActionChip(
                avatar: const Icon(Icons.swap_horiz, size: 18),
                label: Text('Wrong side? Flip to ${seg!.oppositeSideName}'),
                onPressed: controller.flipSessionSide,
              ),
            ],
          ]),
        ),
      ),
    );
  }

  static String _t(DateTime w) {
    final h = w.hour % 12 == 0 ? 12 : w.hour % 12;
    return '$h:${w.minute.toString().padLeft(2, '0')} ${w.hour >= 12 ? 'PM' : 'AM'}';
  }
}

/// Morning ASP Shuffle Assistant: when the parked curb has street-cleaning today, offer the nearest legal spots.
class _ShuffleAssistant extends StatelessWidget {
  const _ShuffleAssistant({required this.controller});
  final SessionController controller;
  @override
  Widget build(BuildContext context) {
    final v = controller.sessionVerdict;
    final s = controller.session;
    if (v == null || s == null) return const SizedBox.shrink();
    final isAsp = v.category == RuleCategory.aspStreetCleaning && v.verdict != Verdict.allowed;
    final soon = v.moveBy != null && v.moveBy!.difference(NycClock.nowWall()) < const Duration(hours: 3);
    if (!isAsp || !soon) return const SizedBox.shrink();
    final options = controller.filteredNearby.where((e) => e.verdict.verdict == Verdict.allowed && e.segment.segmentId != s.segmentId).take(3).toList();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: CurbColors.restricted.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Row(children: [Icon(Icons.cleaning_services, size: 18, color: CurbColors.restricted), SizedBox(width: 8), Text('Street cleaning soon', style: TextStyle(fontWeight: FontWeight.w700))]),
            const SizedBox(height: 4),
            if (options.isEmpty) const Text('No legal curb found within 300 m. Pan the map to search further.') else ...[
              const Text('Nearest legal spots:'),
              for (final o in options)
                InkWell(
                  onTap: () => showCurbInspector(context, controller, o),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(children: [
                      const Icon(Icons.check_circle, size: 16, color: CurbColors.allowed),
                      const SizedBox(width: 6),
                      Expanded(child: Text('${o.segment.displayName} · ${o.segment.sideName}')),
                      Text('${o.distanceM.round()} m'),
                    ]),
                  ),
                ),
            ],
          ]),
        ),
      ),
    );
  }
}

class _StatusStrip extends StatelessWidget {
  const _StatusStrip({required this.text});
  final String text;
  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.centerLeft,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(color: CurbColors.surface.withValues(alpha: 0.9), borderRadius: BorderRadius.circular(14)),
          child: Text(text, style: Theme.of(context).textTheme.bodySmall),
        ),
      );
}

class _MiniFab extends StatelessWidget {
  const _MiniFab({required this.icon, required this.tooltip, required this.onTap, this.active = false});
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;
  @override
  Widget build(BuildContext context) => FloatingActionButton.small(
        heroTag: tooltip,
        tooltip: tooltip,
        backgroundColor: active ? CurbColors.accent : CurbColors.surface,
        foregroundColor: active ? Colors.black : Colors.white,
        onPressed: onTap,
        child: Icon(icon),
      );
}
