// ignore_for_file: deprecated_member_use, curly_braces_in_flow_control_structures
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';

import '../../core/diagnostics/crash_log.dart';
import '../../core/location/find_car.dart';
import '../../core/location/walk_back.dart';
import '../../core/models/curb_models.dart';
import '../../core/session/session_controller.dart';
import '../../core/settings/display_format.dart';
import '../../core/vault/spot_photo.dart';
import 'car_missing_screen.dart';
import '../../core/ui/adaptive.dart';

/// "Guide me to the car": a big arrow that turns toward the car as you walk, with the distance, plain-words direction, optional
/// vibration pulses that quicken as you get close, optional spoken directions, and screen-reader announcements. It reads the
/// phone's position only while this screen is open and the app is in the foreground (no background location), never asks for
/// permission itself, stores nothing and sends nothing. The arrow needs a walking direction, so it points once you have moved
/// a few steps; until then it says so. It is a guide for the last few hundred metres, not turn-by-turn routing.
class FindCarScreen extends StatefulWidget {
  const FindCarScreen({super.key, required this.controller});
  final SessionController controller;
  @override
  State<FindCarScreen> createState() => _FindCarScreenState();
}

class _FindCarScreenState extends State<FindCarScreen>
    with WidgetsBindingObserver {
  StreamSubscription<Position>? _sub;
  Timer? _pulse;
  Timer? _expiry;
  final AnnounceGate _gate = AnnounceGate();
  WalkBack? _wb;
  double? _heading; // smoothed course over ground, degrees
  double? _accuracy;
  String? _garage;
  String _announce = '';
  bool _denied = false;
  bool _disposed = false;
  bool _starting = false;
  DateTime? _headingAt;

  SessionController get c => widget.controller;
  ParkingSession? get _s => c.session;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_loadGarage());
    unawaited(_start());
  }

  Future<void> _loadGarage() async {
    try {
      final spot = SpotPhotos.latestFor(
          await c.db.listVault(kinds: {VaultKind.spotPhoto}), _s?.id);
      final g = spot?.data['garage'];
      if (mounted && g is String && g.isNotEmpty) setState(() => _garage = g);
    } catch (e, st) {
      CrashLog.recordError('find car: garage note', e, st);
    }
  }

  bool get _resumed {
    final st = WidgetsBinding.instance.lifecycleState;
    return st == null || st == AppLifecycleState.resumed;
  }

  Future<void> _start() async {
    if (_starting || _sub != null || _disposed) return;
    _starting = true;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return _setDenied();
      final perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) return _setDenied();
      // The awaits above can outlive the screen or a lifecycle change: never open a stream nothing will cancel, or a second one.
      if (_disposed || !mounted || _sub != null || !_resumed) return;
      _sub = Geolocator.getPositionStream(locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 3)).listen(_onPosition, onError: (Object e, StackTrace st) {
        CrashLog.recordError('find car: position stream', e, st);
      });
      _expiry?.cancel();
      _expiry = Timer.periodic(const Duration(seconds: 3), (_) => _expireHeading());
    } catch (e, st) {
      CrashLog.recordError('find car: start', e, st);
      _setDenied();
    } finally {
      _starting = false;
    }
  }

  /// A course from more than 10 s ago (you stopped, or are crawling) would make the arrow point the wrong way: drop it.
  void _expireHeading() {
    final at = _headingAt;
    if (!mounted || at == null || DateTime.now().difference(at) <= const Duration(seconds: 10)) return;
    setState(() {
      _heading = null;
      _headingAt = null;
    });
  }

  void _setDenied() {
    if (mounted) setState(() => _denied = true);
  }

  void _onPosition(Position p) {
    final s = _s;
    if (!mounted || s == null) return;
    // Course over ground is only meaningful when actually moving.
    if (p.speed >= 0.8 && p.heading >= 0 && p.heading <= 360) {
      final h = p.heading;
      _heading = _heading == null ? h : _smooth(_heading!, h);
      _headingAt = DateTime.now();
    }
    final w = WalkBack.from(
        lat: p.latitude, lng: p.longitude, carLat: s.lat, carLng: s.lng);
    _accuracy = p.accuracy;
    setState(() => _wb = w);
    _schedulePulse(w);
    if (_gate.shouldAnnounce(w.distanceM, DateTime.now()))
      _say(FindCar.phrase(w, heading: _heading));
  }

  static double _smooth(double old, double fresh) {
    var d = (fresh - old) % 360;
    if (d > 180) d -= 360;
    return (old + 0.4 * d + 360) % 360;
  }

  void _say(String text) {
    setState(() => _announce = text);
    if (c.settings.value.findCarVoice) {
      c.voice.rate = c.settings.value.speechRate;
      unawaited(c.voice.speak(text));
    }
  }

  ProximityBand? _pulseBand;
  void _schedulePulse(WalkBack w) {
    final band = ProximityBand.of(w.distanceM);
    if (band == _pulseBand) return;
    _pulseBand = band;
    _pulse?.cancel();
    final every = band.pulse;
    if (every == null) {
      if (c.settings.value.haptics) HapticFeedback.heavyImpact();
      return;
    }
    _pulse = Timer.periodic(every, (_) {
      if (c.settings.value.haptics &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed)
        HapticFeedback.selectionClick();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (!_denied) unawaited(_start());
    } else {
      // Never keep reading GPS or buzzing while the app is in the background.
      unawaited(_sub?.cancel());
      _sub = null;
      _pulse?.cancel();
      _expiry?.cancel();
      _pulseBand = null;
      unawaited(c.voice.stop());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _expiry?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_sub?.cancel());
    _pulse?.cancel();
    unawaited(c.voice.stop());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final w = _wb;
    final s = _s;
    final hc = c.settings.value.highContrast;
    final arrowColor =
        hc ? theme.colorScheme.onSurface : theme.colorScheme.primary;
    final verdict = c.sessionVerdict;
    final moveBy = verdict?.moveBy;
    return Scaffold(
      appBar: AppBar(title: const Text('Guide me to the car')),
      body: AdaptiveBody(child: SafeArea(
        child: s == null
            ? const Center(
                child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                        'No parked car right now. Tap "I parked here" first.')))
            : ListView(padding: const EdgeInsets.all(16), children: [
                if (_denied)
                  const Card(
                      child: Padding(
                          padding: EdgeInsets.all(16),
                          child: Text(
                              'Location is off or not allowed, so I cannot guide you. Turn it on in your phone settings, or use "Walk there" on the map to open a maps app.')))
                else if (w == null)
                  const Padding(
                      padding: EdgeInsets.all(24),
                      child: Center(
                          child: CircularProgressIndicator(
                              semanticsLabel: 'Finding your position')))
                else ...[
                  Semantics(
                    liveRegion: true,
                    label: _announce,
                    child: Column(children: [
                      SizedBox(
                        height: 220,
                        child: Center(
                          child: _heading == null || w.distanceM < 15
                              ? Icon(
                                  w.distanceM < 15
                                      ? Icons.check_circle
                                      : Icons.directions_walk,
                                  size: 120,
                                  color: arrowColor)
                              : Transform.rotate(
                                  angle: FindCar.relativeTurn(
                                          w.bearing, _heading!) *
                                      math.pi /
                                      180,
                                  child: Icon(Icons.navigation,
                                      size: 190,
                                      color: arrowColor,
                                      semanticLabel:
                                          'Arrow pointing toward your car'),
                                ),
                        ),
                      ),
                      Text(w.distanceM < 15 ? 'At your car' : w.distanceText,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.displaySmall
                              ?.copyWith(fontWeight: FontWeight.w800)),
                      const SizedBox(height: 8),
                      Text(FindCar.phrase(w, heading: _heading),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleMedium),
                    ]),
                  ),
                  const SizedBox(height: 12),
                  Text(
                      'About ${w.minutes(c.settings.value.walkSpeed.metersPerMinute)} min walk. ${FindCar.accuracyText(_accuracy)}',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall),
                ],
                if (_garage != null) ...[
                  const SizedBox(height: 16),
                  Card(
                      child: ListTile(
                          leading: const Icon(Icons.local_parking),
                          title: Text(_garage!),
                          subtitle: const Text(
                              'Read from your spot photo. Check it against the photo.'))),
                ],
                if (moveBy != null && w != null) ...[
                  const SizedBox(height: 8),
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.schedule),
                      title: Text(
                          'Be back by ${DisplayFormat.clock(moveBy)}: leave by ${DisplayFormat.clock(FindCar.leaveBy(moveBy, w.minutes(c.settings.value.walkSpeed.metersPerMinute)))}'),
                      subtitle:
                          const Text('Walking time plus 5 minutes to spare.'),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: () => WalkBack.openDirections(s.lat, s.lng),
                  icon: const Icon(Icons.map),
                  label: const Text('Open walking directions in a maps app'),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                          builder: (_) => CarMissingScreen(controller: c))),
                  icon: const Icon(Icons.search_off),
                  label: const Text('Car not there?'),
                ),
              ]),
      )),
    );
  }
}
