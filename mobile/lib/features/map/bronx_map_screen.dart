// ignore_for_file: deprecated_member_use, curly_braces_in_flow_control_structures
import 'answer_pill.dart';
import 'verdict_hero.dart';
import '../../core/privacy/exif_stripper.dart';
import '../../core/privacy/vault_gate.dart';
import '../vault/vault_entry.dart';
import '../../core/settings/display_format.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart' show Geolocator;
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import '../../core/settings/app_settings.dart';
import '../../core/settings/appearance.dart';
import 'package:maplibre_gl/maplibre_gl.dart';

import '../../core/engine/rule_evaluator.dart';
import '../../core/location/geo_utils.dart';
import '../../core/models/curb_models.dart';
import '../../core/models/data_freshness.dart';
import '../../core/models/override_state.dart';
import '../../core/models/vehicle_profile.dart';
import '../../core/session/discovery_controller.dart';
import '../../core/session/map_extras.dart';
import '../../core/session/session_controller.dart';
import '../../core/diagnostics/crash_log.dart';
import '../../core/theme/app_theme.dart';
import '../../core/util/coalescing_runner.dart';
import 'package:image_picker/image_picker.dart';
import '../../core/privacy/secure_image.dart';
import '../../core/privacy/photo_vault.dart' show PhotoStoreException;
import '../../core/vault/spot_photo.dart';
import '../../core/location/walk_back.dart';
import '../../core/session/experience_mode.dart';
import '../nav/nav_screen.dart';
import '../../core/session/walking_only.dart';
import '../../core/location/find_car.dart';
import '../../core/ocr/receipt_ocr_service.dart';
import 'find_car_screen.dart';
import 'car_missing_screen.dart';
import '../onboarding/map_guide.dart';
import '../onboarding/profile_lock_sheet.dart';
import '../settings/settings_screen.dart';
import 'curb_inspector_sheet.dart';
import 'discovery_panel.dart';
import 'likelihood_widgets.dart';
import 'map_overlay_layout.dart';
import 'experience/kerb_layers.dart';
import 'experience/kerb_renderer.dart';
import 'experience/accuracy_ring_layer.dart';
import 'experience/draw_signature.dart';
import '../../core/location/pinpoint_engine.dart';
import 'experience/transit_layers.dart';
import 'experience/transit_renderer.dart';
import '../../core/transit/transit_models.dart';
import 'experience/map_basemap.dart';
import 'experience/map_camera_presets.dart';
import 'nearby_list_sheet.dart';
import 'transit_notes_view.dart';
import '../../core/l10n/curb_l10n.dart';
import '../../core/release/whats_new_store.dart';
import '../settings/settings_registry.dart' show kAppBuildNumber;
import '../settings/whats_new_screen.dart';

/// Main screen: live curb-verdict map, HUD (Pay-by-Plate + mission), 1-tap flip, ASP shuffle assistant.
class BronxMapScreen extends StatefulWidget {
  const BronxMapScreen({super.key, required this.controller});
  final SessionController controller;
  @override
  State<BronxMapScreen> createState() => _BronxMapScreenState();
}

class _BronxMapScreenState extends State<BronxMapScreen> {
  /// Day basemap by day, the dark basemap at night (follows the app palette, so Day and night mode switches the map too).
  String get _style => MapBasemap.styleFor(CurbColors.palette.brightness);
  SessionController get c => widget.controller;

  MapLibreMapController? _map;
  KerbRenderer?
      _kerb; // kerb lines + car halo (beta setting); rebuilt on every style load because a new style drops runtime layers
  MapViewMode _view = MapViewMode.flat;
  final _whatsNewStore = WhatsNewStore();
  final Map<String, CurbEval> _bySegment = {};
  final Map<String, String> _circleToSegment = {};
  Timer? _debounce;
  bool _styleReady = false;
  late final DiscoveryController _disc = DiscoveryController.forSession(c);

  /// Every redraw trigger (session changes, layer, destination, style load) goes through this runner: one run at a
  /// time plus one coalesced re-run, so circles and fills are never added twice and never flicker.
  late final CoalescingRunner _redrawRunner = CoalescingRunner(_redrawNow,
      onError: (e, st) => CrashLog.record('map redraw', '$e', st));

  /// The accuracy ring around the latest pinpoint fix (own runner, so it can never be drawn twice).
  late final AccuracyRingLayer _ring = AccuracyRingLayer(
      controller: () => _map,
      isReady: () => _styleReady,
      styleGen: () => _styleGen,
      isDark: () => CurbColors.palette.brightness == Brightness.dark);

  @override
  void initState() {
    super.initState();
    // Default layers from Settings (only at startup; the map buttons still toggle them for this visit).
    c.showAce = c.settings.value.layerZones;
    _disc.layerOn = c.settings.value.layerLikelihood;
    c.addListener(_onChanged);
    _mapSig = _settingsMapSig();
    c.settings.addListener(
        _onSettingsForMap); // density, extra layers and palette redraw live
    AppearanceNotifier.instance.addListener(
        _onAppearance); // sunset/sunrise flips the palette without a settings change
    _disc.addListener(_redraw);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // First launch: explain every button before asking anything. Order: guide, vehicle lock, What's new (never stacked).
      await _maybeShowGuide();
      if (!c.profileLocked && mounted) await showProfileLockSheet(context, c);
      // One-time "What's new" after an update (standing rule: every build explains what changed). Shown after the lock sheet so two dialogs never stack.
      if (mounted) {
        await showWhatsNewIfNeeded(context,
            currentBuild: int.tryParse(kAppBuildNumber) ?? 0,
            lastSeen: _whatsNewStore.lastSeenBuild,
            markSeen: _whatsNewStore.markSeen);
      }
    });
  }

  @override
  void dispose() {
    c.removeListener(_onChanged);
    c.settings.removeListener(_onSettingsForMap);
    AppearanceNotifier.instance.removeListener(_onAppearance);
    _disc.removeListener(_redraw);
    _redrawRunner.dispose();
    _ring.dispose();
    _disc.dispose();
    _kerb?.stopPulse();
    _debounce?.cancel();
    super.dispose();
  }

  /// Style URL the map was last given. `_styleReady` goes false only when this really changes, because only a changed
  /// style URL makes the map fire `onStyleLoadedCallback` again (a stale flag would silence every later redraw).
  String? _givenStyle;

  /// Day and night: the palette flipped (sunset, sunrise, or the setting); rebuild so the basemap follows.
  void _onAppearance() {
    if (mounted) setState(() {});
  }

  String _mapSig = '';
  String _settingsMapSig() {
    final v = c.settings.value;
    return '${v.mapDensity.name}|${v.layerClosures}|${v.layerMeters}|${v.layerGarages}|${v.kerbLines}|${v.colorBlindSafe}|${v.highContrast}|${v.themeMode.name}';
  }

  /// Only the settings that change what is drawn trigger a redraw (a text-size or voice-speed slider must not
  /// clear and re-add every circle and re-query meters and garages on each tick).
  void _onSettingsForMap() {
    final sig = _settingsMapSig();
    if (sig == _mapSig) return;
    _mapSig = sig;
    _redraw();
  }

  late final MapExtras _extras = MapExtras(
    closures: () => c.closures,
    metersNear: (lat, lng) => c.db.metersNear(lat, lng),
    garagesNear: (lat, lng) => c.db.garagesNear(lat, lng),
  );

  /// Camera moves honour Settings > Reduce motion (and the phone's own "remove animations").
  Future<void> _cam(double lat, double lng, double zoom) async {
    final m = _map;
    if (m == null) return;
    final u = CameraUpdate.newLatLngZoom(LatLng(lat, lng), zoom);
    if (c.settings.value.reduceMotion ||
        MediaQuery.maybeDisableAnimationsOf(context) == true) {
      await m.moveCamera(u);
    } else {
      await m.animateCamera(u);
    }
  }

  // "Photo of my spot": the newest photo for the current parking session, shown on the parked card.
  final _picker = ImagePicker();
  VaultEntry? _spot;
  String? _spotFor;

  Future<void> _loadSpot() async {
    final sid = c.session?.id;
    _spotFor = sid;
    final e = sid == null
        ? null
        : SpotPhotos.latestFor(
            await c.db.listVault(kinds: {VaultKind.spotPhoto}), sid);
    // With the vault lock on, the spot photo is not drawn on the map card (it is a decrypted photo outside the gate).
    final locked = await c.db.getSetting(VaultGatePolicy.settingKey) == '1';
    if (mounted && _spotFor == sid) setState(() => _spot = locked ? null : e);
    unawaited(_maybePromptPhoto(e));
  }

  String? _promptedFor;

  /// After an AUTOMATIC park (Bluetooth, car or motion detection) the person did not tap anything, so nothing offered a photo.
  /// Offer it once per session, and only if the session just started: an old session found on app start must not nag.
  Future<void> _maybePromptPhoto(VaultEntry? existing) async {
    final s = c.session;
    if (!mounted ||
        s == null ||
        existing != null ||
        s.source == SessionSource.manual ||
        _promptedFor == s.id) return;
    if (DateTime.now().toUtc().difference(s.startedAt).inMinutes > 30) return;
    if (await c.db.getSetting('spot_prompted') == s.id || !mounted) return;
    _promptedFor = s.id;
    unawaited(c.db.setSetting('spot_prompted',
        s.id)); // survives a restart: one prompt per session, ever
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: const Text('Parked automatically. Add a photo of your spot?'),
      duration: const Duration(seconds: 10),
      action: SnackBarAction(
          label: 'Add photo', onPressed: () => unawaited(_takeSpotPhoto())),
    ));
  }

  Future<void> _takeSpotPhoto() async {
    if (c.session == null) {
      _snack('Tap "I parked here" first, then add the photo.');
      return;
    }
    final x = await _picker.pickImage(
        source: ImageSource.camera, maxWidth: 1600, imageQuality: 85);
    if (x == null) return;
    // The file may carry the camera's own GPS position. The app keeps its own encrypted geotag only when you allow it.
    await ExifStripper.cleanFile(x.path);
    try {
      final garage = await _readGarage(x.path);
      final saved = await SpotPhotos.save(c, x.path, garage: garage);
      if (saved == null) {
        _snack('That parking session has ended, so the photo was not kept.');
        return;
      }
      await _loadSpot();
      if (garage != null) {
        _snack(
            'Spot photo saved. I read "$garage" from it; check it against the photo.');
        return;
      }
      _snack(c.settings.value.geotagPhotos
          ? 'Spot photo saved with this parking session.'
          : 'Spot photo saved (location tagging is off in Settings > Privacy).');
    } catch (e, st) {
      CrashLog.recordError('spot photo', e, st);
      _snack(e is PhotoStoreException
          ? e.userMessage
          : 'Could not save the photo. Details are in Settings > Diagnostics.');
    }
  }

  /// Reads a level / row from signs in the photo, on the phone, before the photo is encrypted into the vault. The text itself is
  /// never kept, only the short label (for example "Level 3, Row C"). Null when nothing convincing is found or reading fails.
  Future<String?> _readGarage(String path) async {
    final ocr = ReceiptOcrService();
    try {
      final r =
          await ocr.recognizeFile(path).timeout(const Duration(seconds: 8));
      return GarageNote.parse(r.text);
    } catch (e, st) {
      CrashLog.recordError('spot photo: garage text', e, st);
      return null;
    } finally {
      unawaited(ocr.dispose().catchError((Object e, StackTrace st) {
        CrashLog.recordError('spot photo: close text reader', e, st);
      }));
    }
  }

  void _showSpotPhoto() {
    final e = _spot;
    if (e?.imagePath == null) return;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        contentPadding: const EdgeInsets.all(12),
        content: SecureImage(
            path: e!.imagePath!,
            width: 300,
            fit: BoxFit.contain,
            semanticLabel: 'Photo of where you parked'),
        actions: [
          TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                unawaited(_takeSpotPhoto());
              },
              child: const Text('Retake')),
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
  }

  void _onChanged() {
    if (!mounted) return;
    if (c.session?.id != _spotFor) {
      _spot =
          null; // never show the previous session's photo on a new card while the read runs
      unawaited(_loadSpot());
    }
    setState(() {});
    _redraw();
    unawaited(_updateTransit());
    _disc.refreshLayer();
  }

  Future<void> _redraw() => _redrawRunner.trigger();

  // What is currently on the map, so the next drawing can replace it without a blank gap.
  List<Circle> _drawnCircles = const [];
  List<Symbol> _drawnSymbols = const [];
  List<Fill> _drawnFills = const [];
  final Map<String, OverlayZone> _fillToZone = {};
  final DrawSignature _drawSig = DrawSignature();
  int _styleGen =
      0; // bumps on every style (re)load so an in-flight redraw can tell its objects are stale

  /// Redraws the verdict dots and overlays. Two rules keep the map from blinking (the 0.9.0 audit found it did on every
  /// button tap): (1) nothing is touched when the result would be identical to what is already drawn; (2) when it does
  /// change, the new drawing is added FIRST and the old one removed afterwards, so there is never an empty frame.
  Future<void> _redrawNow() async {
    final m = _map;
    if (m == null || !_styleReady || !mounted) return;
    // 1. Read everything first. No map call is made until the whole new picture is known.
    final density = c.settings.value.mapDensity;
    final items = c.filteredNearby.take(density.maxDots).toList();
    final extras = await _extras.load(
        c.settings.value, c.viewCenter.lat, c.viewCenter.lng,
        wallNow: NycClock.nowWall());
    if (!mounted) return;
    final s = c.session;
    final dest = _disc.destination;
    final zones = c.showAce
        ? c.overlays
            .where((o) => o.kind == 'IBZ' || o.kind == 'STADIUM')
            .toList()
        : const <OverlayZone>[];
    final ringOf = {
      for (final e in items)
        e.segment.segmentId: _disc.scores[e.segment.segmentId]
    };
    final sig = <Object?>[
      density.name,
      c.settings.value.kerbLines,
      c.settings.value.reduceMotion,
      CurbColors.palette
          .signature, // every colour, so colour-blind-safe and high-contrast changes redraw
      for (final e in items)
        '${e.segment.segmentId}:${e.verdict.verdict.name}:${ringOf[e.segment.segmentId]?.label.name}',
      for (final x in extras) '${x.kind.name}:${x.lat}:${x.lng}',
      s == null ? 'nosession' : '${s.lat},${s.lng}',
      dest == null ? 'nodest' : '${dest.lat},${dest.lng}',
      for (final z in zones) z.overlayId,
    ];
    // Tap lookups always point at the newest evaluation, even when the picture itself is unchanged (no platform call).
    _bySegment
      ..clear()
      ..addEntries([for (final e in items) MapEntry(e.segment.segmentId, e)]);
    if (!_drawSig.changed(sig))
      return; // identical picture: touch nothing, no blink
    final gen = _styleGen;
    final options = <CircleOptions>[];
    for (final e in items) {
      final ring = ringOf[e.segment.segmentId];
      options.add(CircleOptions(
        geometry: LatLng(e.segment.lat, e.segment.lng),
        circleRadius: density.dotRadius,
        circleColor: CurbColors.hexForVerdict(e.verdict.verdict),
        // Likelihood layer: a coloured ring (estimate at the chosen arrival time), otherwise the plain white outline.
        circleStrokeColor:
            ring == null ? '#FFFFFF' : LikelihoodColors.hexForLabel(ring.label),
        circleStrokeWidth: ring == null ? 2 : 5,
        circleOpacity: 0.92,
      ));
    }
    // 2. Add the new picture on top of the old one.
    final oldCircles = _drawnCircles,
        oldSymbols = _drawnSymbols,
        oldFills = _drawnFills;
    final newToSegment = <String, String>{};
    final newFillToZone = <String, OverlayZone>{};
    final circles = <Circle>[];
    final symbols = <Symbol>[];
    final fills = <Fill>[];
    try {
      final dots = await m.addCircles(options, [
        for (final e in items) {'segmentId': e.segment.segmentId}
      ]);
      for (var i = 0; i < dots.length && i < items.length; i++) {
        newToSegment[dots[i].id] = items[i].segment.segmentId;
      }
      circles.addAll(dots);
      if (extras.isNotEmpty) {
        circles.addAll(await m.addCircles([
          for (final x in extras)
            CircleOptions(
              geometry: LatLng(x.lat, x.lng),
              circleRadius: x.kind == ExtraKind.garage ? 8 : 6,
              circleColor: x.kind == ExtraKind.closure
                  ? '#FF7A00'
                  : (x.kind == ExtraKind.meter ? '#4DA3FF' : '#B07CFF'),
              circleStrokeColor: '#000000',
              circleStrokeWidth: 1.5,
            ),
        ]));
        try {
          symbols.addAll(await m.addSymbols([
            for (final x in extras)
              SymbolOptions(
                  geometry: LatLng(x.lat, x.lng),
                  textField: x.kind.glyph,
                  textSize: 9,
                  textColor: '#000000',
                  textHaloColor: '#FFFFFF',
                  textHaloWidth: 1),
          ]));
        } catch (e, st) {
          CrashLog.recordError('map extra layer glyph', e,
              st); // the dots still show; only the letters are lost
        }
      }
      if (s != null) {
        circles.add(await m.addCircle(CircleOptions(
            geometry: LatLng(s.lat, s.lng),
            circleRadius: 13,
            circleColor: '#4DA3FF',
            circleStrokeColor: '#FFFFFF',
            circleStrokeWidth: 3)));
      }
      if (dest != null) {
        circles.add(await m.addCircle(CircleOptions(
            geometry: LatLng(dest.lat, dest.lng),
            circleRadius: 11,
            circleColor: '#FFFFFF',
            circleStrokeColor: '#4DA3FF',
            circleStrokeWidth: 4)));
      }
      if (zones.isNotEmpty) {
        final added = await m.addFills([
          for (final z in zones)
            FillOptions(
              geometry: [
                [for (final p in z.polygon) LatLng(p.lat, p.lng)]
              ],
              fillColor: z.kind == 'STADIUM' ? '#D64545' : '#2EC4B6',
              fillOpacity: 0.18,
              fillOutlineColor: '#FFFFFF',
            ),
        ]);
        fills.addAll(added);
        for (var i = 0; i < added.length && i < zones.length; i++) {
          newFillToZone[added[i].id] = zones[i];
        }
      }
    } catch (_) {
      // silent-ok: the error is rethrown below after cleanup, so it is not swallowed.
      // Half-added picture: take back what was added so the next redraw cannot duplicate it; the old picture stays.
      try {
        if (circles.isNotEmpty) await m.removeCircles(circles);
        if (symbols.isNotEmpty) await m.removeSymbols(symbols);
        if (fills.isNotEmpty) await m.removeFills(fills);
      } catch (_) {
        // silent-ok: the style may already be gone, so there is nothing left to clean up.
      }
      rethrow;
    }
    if (gen != _styleGen)
      return; // the style reloaded mid-draw: these objects belong to the old style
    // 3. Only now remove the previous picture.
    _fillToZone
      ..clear()
      ..addAll(newFillToZone);
    _circleToSegment
      ..clear()
      ..addAll(newToSegment);
    _drawnCircles = circles;
    _drawnSymbols = symbols;
    _drawnFills = fills;
    _drawSig.record(sig);
    try {
      if (oldCircles.isNotEmpty) await m.removeCircles(oldCircles);
      if (oldSymbols.isNotEmpty) await m.removeSymbols(oldSymbols);
      if (oldFills.isNotEmpty) await m.removeFills(oldFills);
    } catch (_) {
      // silent-ok: old objects are already gone after a style reload; the goal is "not there".
    }
    await _drawKerbs(items);
  }

  /// Kerb lines (beta setting): coloured line per block plus a pulsing halo on the parked car. The dots stay as the tap
  /// targets and the tested fallback; any failure here is logged inside [KerbRenderer] and the dot map is unaffected.
  Future<void> _drawKerbs(List<CurbEval> items) async {
    final k = _kerb;
    if (k == null) return;
    if (!c.settings.value.kerbLines) {
      await k.remove();
      return;
    }
    final inputs = [
      for (final e in items)
        KerbInput(
          segmentId: e.segment.segmentId,
          lat: e.segment.lat,
          lng: e.segment.lng,
          axisDeg: e.segment.axisDeg,
          lengthFt: e.segment.lengthFt,
          colorHex: CurbColors.hexForVerdict(e.verdict.verdict),
        ),
    ];
    final s = c.session;
    final reduce = c.settings.value.reduceMotion ||
        MediaQuery.maybeDisableAnimationsOf(context) ==
            true; // read before any await
    await k.update(inputs, carLat: s?.lat, carLng: s?.lng);
    if (mounted) k.pulseBurst(reduceMotion: reduce);
  }

  /// Day and night button: Day and night (auto) -> Light -> Dark -> Day and night. "Match phone" stays reachable in Settings.
  String _themeName(AppThemeMode m) => switch (m) {
        AppThemeMode.auto => CurbL10n.t.hudThemeAuto,
        AppThemeMode.light => CurbL10n.t.hudThemeLight,
        AppThemeMode.dark => CurbL10n.t.hudThemeDark,
        AppThemeMode.system => CurbL10n.t.hudThemeSystem,
      };

  String _viewName(MapViewMode m) => switch (m) {
        MapViewMode.flat => CurbL10n.t.hudMapViewFlat,
        MapViewMode.tilt => CurbL10n.t.hudMapViewTilt,
        MapViewMode.drive => CurbL10n.t.hudMapViewDrive,
      };

  void _cycleTheme() {
    final next = switch (c.settings.value.themeMode) {
      AppThemeMode.auto => AppThemeMode.light,
      AppThemeMode.light => AppThemeMode.dark,
      AppThemeMode.dark || AppThemeMode.system => AppThemeMode.auto,
    };
    unawaited(c.settings.update((v) => v.copyWith(themeMode: next)));
    _snack(_themeName(next));
  }

  void _toggleZones() {
    final on = !c.showAce;
    c.setShowAce(on);
    final shown = on
        ? c.overlays.where((o) => o.kind == 'IBZ' || o.kind == 'STADIUM').length
        : 0;
    unawaited(_updateTransit());
    _snack(!on
        ? 'Zones off'
        : (shown == 0 && c.transitPack == null
            ? 'Zones on. None to show here.'
            : 'Zones on: named stadium and industrial areas (tap one for what it means) and bus lanes as orange dashed lines. See the key at the top.'));
  }

  void _toggleTransit() {
    final on = !c.transitOnly;
    c.setTransitOnly(on);
    final n = c.filteredNearby.length;
    unawaited(_updateTransit());
    _snack(!on
        ? 'Showing all curbs, transit lines hidden'
        : (n == 0
            ? 'Transit is on, but no curbs here are within ${c.settings.value.transitRadius.label} of a stop. Move the map or tap again.'
            : 'Transit: subway, Metro-North and bus lines and stops are drawn, and only the $n curbs within ${c.settings.value.transitRadius.label} of a stop are shown (change the distance in Settings > Parking).'));
  }

  // ---- transit and zone layers (separate from the verdict dots) ----
  TransitRenderer? _transit;
  int _transitRun = 0;

  /// Redraws lines, stations, bus stops, bus lanes and zone labels for what is on screen. Best effort: errors are logged and
  /// the dots are never affected.
  bool _transitBusy = false;
  bool _transitAgain = false;

  /// Runs one update at a time; a request that arrives meanwhile runs once more afterwards, so source writes never interleave.
  Future<void> _updateTransit() async {
    if (_transitBusy) {
      _transitAgain = true;
      return;
    }
    _transitBusy = true;
    try {
      do {
        _transitAgain = false;
        await _updateTransitOnce();
      } while (_transitAgain && mounted);
    } finally {
      _transitBusy = false;
    }
  }

  Future<void> _updateTransitOnce() async {
    final t = _transit;
    final pack = c.transitPack;
    if (t == null || !_styleReady || !mounted) return;
    final run = ++_transitRun;
    final showT = c.transitOnly && pack != null;
    final showZ = c.showAce;
    try {
      final lat = c.viewCenter.lat, lng = c.viewCenter.lng;
      final lines = showT ? await c.transitLines() : const <TransitLine>[];
      final stations = showT
          ? await pack.stationsNear(lat, lng, 3500)
          : const <TransitStation>[];
      final stops =
          showT ? await pack.busStopsNear(lat, lng, 1200) : const <BusStop>[];
      final lanes = showZ && pack != null
          ? await pack.busLanesNear(lat, lng, 3500)
          : const <BusLane>[];
      final zones = showZ
          ? c.overlays
              .where((o) => o.kind == 'IBZ' || o.kind == 'STADIUM')
              .toList()
          : const <OverlayZone>[];
      if (!mounted || run != _transitRun)
        return; // a newer update superseded this one
      await t.update(
          showTransit: showT,
          showZones: showZ,
          lines: lines,
          stations: stations,
          busStops: stops,
          busLanes: lanes,
          zones: zones);
    } catch (e, st) {
      CrashLog.recordError('transit layer update', e, st);
    }
  }

  /// Tap on the map: if zones are on and the tap is inside a zone (and not on a curb dot, which has its own handler), explain it.
  bool _zoneSheetOpen = false;

  /// Explains a zone in plain words. One sheet at a time, so a fill tap and a map tap for the same touch cannot stack two.
  void _showZone(OverlayZone z) {
    if (_zoneSheetOpen || !mounted) return;
    _zoneSheetOpen = true;
    final info = ZoneInfo.of(z);
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(info.title, style: Theme.of(ctx).textTheme.titleMedium),
                const SizedBox(height: 8),
                Text(info.body),
              ]),
        ),
      ),
    ).whenComplete(() => _zoneSheetOpen = false);
  }

  void _onMapTap(math.Point<double> point, LatLng ll) {
    if (!c.showAce) return;
    for (final e in c.filteredNearby) {
      if (haversineM(ll.latitude, ll.longitude, e.segment.lat, e.segment.lng) <
          14) return; // a curb dot was tapped
    }
    for (final z in c.overlays) {
      if ((z.kind == 'IBZ' || z.kind == 'STADIUM') &&
          z.contains(ll.latitude, ll.longitude)) {
        _showZone(z);
        return;
      }
    }
  }

  /// Flat -> Tilt -> Drive -> Flat. Tilt only changes the camera pitch of the same tiles; nothing about verdicts changes.
  Future<void> _cycleView() async {
    final m = _map;
    if (m == null) return;
    final next = MapCameraPresets.next(_view);
    final p = MapCameraPresets.of(next);
    final pos = m.cameraPosition;
    final u = CameraUpdate.newCameraPosition(CameraPosition(
        target: pos?.target ?? const LatLng(40.8448, -73.8648),
        zoom: p.zoom,
        tilt: p.pitch,
        bearing: p.headingUp ? (pos?.bearing ?? 0) : 0));
    final reduce = c.settings.value.reduceMotion ||
        MediaQuery.maybeDisableAnimationsOf(context) == true;
    if (MapCameraPresets.durationMs(p, reduceMotion: reduce) == 0) {
      await m.moveCamera(u);
    } else {
      await m.animateCamera(u, duration: Duration(milliseconds: p.animationMs));
    }
    if (mounted) setState(() => _view = next);
  }

  /// The first-run tour is marked seen only after it has been shown and closed. A crash or back-press mid-tour cannot trap
  /// anyone: it is offered at most twice in total (a start counter is bumped before it opens).
  Future<void> _maybeShowGuide() async {
    final seen = await c.db.getSetting('guide_seen');
    if (seen == '1' || !mounted) return;
    final starts = int.tryParse(await c.db.getSetting('guide_starts') ?? '') ?? 0;
    if (starts >= 2) {
      await c.db.setSetting('guide_seen', '1');
      return;
    }
    await c.db.setSetting('guide_starts', '${starts + 1}');
    if (!mounted) return;
    await showMapGuide(context, short: true);
    await c.db.setSetting('guide_seen', '1');
  }

  void _onMapCreated(MapLibreMapController ctl) {
    _map = ctl;
    _kerb = KerbRenderer(ctl,
        dark: CurbColors.palette.brightness == Brightness.dark);
    _transit = TransitRenderer(ctl,
        dark: CurbColors.palette.brightness == Brightness.dark);
    // Zones are fill annotations, and a tap on a fill is reported here, not to onMapClick.
    ctl.onFillTapped.add((fill) {
      final z = _fillToZone[fill.id];
      if (z != null) _showZone(z);
    });
    ctl.onCircleTapped.add((circle) {
      final id = _circleToSegment[circle.id];
      final e = id == null ? null : _bySegment[id];
      if (e != null) showCurbInspector(context, c, e);
    });
  }

  void _onCameraIdle() {
    _debounce?.cancel();
    _kerb?.pulseBurst(
        reduceMotion: c.settings.value.reduceMotion ||
            MediaQuery.maybeDisableAnimationsOf(context) == true);
    _debounce = Timer(const Duration(milliseconds: 350), () async {
      final pos = _map?.cameraPosition;
      if (pos == null) return;
      final moved = haversineM(pos.target.latitude, pos.target.longitude,
          c.viewCenter.lat, c.viewCenter.lng);
      if (moved > 120)
        await c.refreshNearby(
            lat: pos.target.latitude, lng: pos.target.longitude);
    });
  }

  // Pinpoint: sample GPS until accurate, then snap the camera to the exact position from any distance or view. Long-press
  // toggles follow mode, which keeps the map on the user until they drag it away.
  bool _follow = false;
  Future<void> _locate() async {
    final o = await c.pinpoint();
    final r = o.result;
    final blocked = o.failure == PinpointFailure.deniedForever || o.failure == PinpointFailure.serviceOff ? o.failure : null;
    if (mounted && blocked != _locBlocked) setState(() => _locBlocked = blocked);
    // While a parked card is showing there is no status strip, so say the result (or why it failed) as a snack bar,
    // which TalkBack also reads out. Without this a failed or weak Pinpoint was silent.
    if (mounted && c.session != null) _snack(c.statusMessage, action: blocked == null ? null : _settingsAction(blocked));
    if (r == null || !mounted) return;
    AppHaptics.confirm();
    // The accuracy ring marks this one fix. A stale cached position gets no ring (it is not where the user is now), and
    // while following the plugin's own location dot is the guide, so no ring is drawn. A new fix replaces the old ring.
    if (r.isStale || _follow) {
      unawaited(_ring.clear());
    } else {
      unawaited(_ring.show(r.lat, r.lng, r.accuracyM));
    }
    await _cam(r.lat, r.lng, r.zoom);
    if (!r.isStale) await c.refreshNearby(lat: r.lat, lng: r.lng);
  }

  void _toggleFollow() {
    setState(() => _follow = !_follow);
    if (_follow) {
      unawaited(_ring.clear()); // following replaces the ring
      unawaited(_locate());
    }
    final said = PinpointMessage(_follow ? PinpointMessageKind.followOn : PinpointMessageKind.followOff).text(CurbL10n.t);
    c.announce(said);
    if (c.session != null) _snack(said);
  }

  Future<void> _recentre(double lat, double lng) async {
    await _cam(lat, lng, 17);
    await c.refreshNearby(lat: lat, lng: lng);
  }

  Future<void> _parkNow() async {
    final fix = await c.parkAtCurrentLocation();
    if (!mounted) return;
    if (fix != null) AppHaptics.confirm();
    if (fix != null) await _cam(fix.lat, fix.lng, 17.5);
    if (!mounted) return;
    final msg =
        c.statusMessage.isEmpty ? CurbL10n.t.hudParked : c.statusMessage;
    if (fix != null && c.session != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(msg),
        duration: const Duration(seconds: 8),
        action: SnackBarAction(
            label: 'Add photo', onPressed: () => unawaited(_takeSpotPhoto())),
      ));
    } else {
      _snack(msg);
    }
  }

  /// Set when the last Pinpoint failed because location is blocked for this app or switched off; drives the Open settings button.
  PinpointFailure? _locBlocked;

  /// Opens the app's permission page (blocked for good) or the phone's location switch (service off). The phone's own
  /// Settings is the only place either can be fixed, so the message alone is a dead end.
  Future<void> _openLocationSettings(PinpointFailure f) async {
    try {
      if (f == PinpointFailure.serviceOff) {
        await Geolocator.openLocationSettings();
      } else {
        await Geolocator.openAppSettings();
      }
    } catch (e, st) {
      CrashLog.recordError('open settings', e, st);
    }
  }

  SnackBarAction _settingsAction(PinpointFailure f) => SnackBarAction(label: CurbL10n.t.pinpointOpenSettings, onPressed: () => unawaited(_openLocationSettings(f)));

  void _snack(String s, {SnackBarAction? action}) {
    if (s.isEmpty) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s), action: action, duration: Duration(seconds: action == null ? 4 : 8)));
  }

  @override
  Widget build(BuildContext context) {
    final style = _style;
    if (_givenStyle != null && _givenStyle != style)
      _styleReady = false; // a new style is loading
    _givenStyle = style;
    return Scaffold(
      body: Stack(children: [
        MapLibreMap(
          styleString: style,
          initialCameraPosition: const CameraPosition(
              target: LatLng(40.8448, -73.8648), zoom: 15.5),
          onMapCreated: _onMapCreated,
          onStyleLoadedCallback: () {
            _styleReady = true;
            _styleGen++;
            _drawSig.reset(); // a (re)loaded style holds none of our drawing
            _drawnCircles = const [];
            _drawnSymbols = const [];
            _drawnFills = const [];
            final ctl = _map;
            _kerb?.stopPulse();
            if (ctl != null)
              _kerb = KerbRenderer(ctl,
                  dark: CurbColors.palette.brightness ==
                      Brightness
                          .dark); // a (re)loaded style has none of our runtime layers
            if (ctl != null) {
              _transit = TransitRenderer(ctl,
                  dark: CurbColors.palette.brightness == Brightness.dark);
              unawaited(_updateTransit());
            }
            _redraw();
            unawaited(_ring.styleReloaded()); // the new style holds no ring: redraw it if one is still wanted
          },
          onCameraIdle: _onCameraIdle,
          onMapClick: _onMapTap,
          myLocationEnabled: true,
          myLocationTrackingMode: _follow
              ? MyLocationTrackingMode.tracking
              : MyLocationTrackingMode.none,
          onCameraTrackingDismissed: () {
            if (_follow && mounted) setState(() => _follow = false);
          },
          compassEnabled: false,
          attributionButtonMargins: const math.Point(8, 8),
          trackCameraPosition: true,
        ),
        MapOverlayLayout(
          actionsOnLeft: c.settings.value.actionSide == ActionSide.left,
          hud: Column(children: [
            _Hud(
                controller: c,
                onSettings: () => Navigator.push(
                    context,
                    MaterialPageRoute<void>(
                        builder: (_) => SettingsScreen(controller: c))),
                onProfile: () => showProfileLockSheet(context, c),
                onVault: () => openVault(context, c).then((_) =>
                    _loadSpot())), // a photo deleted in the vault must leave the parked card
            const SizedBox(height: 8),
            _MissionChips(controller: c),
            const SizedBox(height: 8),
            AnswerPill(controller: c, onOpen: (e) => showCurbInspector(context, c, e)),
            const SizedBox(height: 8),
            _AlertsFreshnessBanner(controller: c),
            _NoticeRow(controller: c, onDemoTap: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                    builder: (_) => SettingsScreen(controller: c)))),
            if (c.showAce || c.transitOnly)
              _MapKey(
                  zones: c.showAce,
                  transit: c.transitOnly && c.transitPack != null),
            if (c.session != null)
              _SessionCard(
                  controller: c,
                  spot: _spot,
                  onPhoto: _takeSpotPhoto,
                  onShowPhoto: _showSpotPhoto,
                  onEnd: () async {
                    AppHaptics.confirm();
                    await c.endSession();
                  }),
            _ShuffleAssistant(controller: c),
            if (c.statusMessage.isNotEmpty && c.session == null)
              _StatusStrip(
                  text: c.statusMessage,
                  onOpenSettings: _locBlocked == null ? null : () => unawaited(_openLocationSettings(_locBlocked!))),
          ]),
          panel: DiscoveryPanel(
              controller: c, discovery: _disc, onRecentre: _recentre),
          actions: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                _MiniFab(
                    icon: Icons.layers,
                    tooltip: CurbL10n.t.hudTooltipZones,
                    active: c.showAce,
                    onTap: _toggleZones),
                const SizedBox(height: 8),
                _MiniFab(
                    icon: Icons.directions_subway,
                    tooltip: CurbL10n.t.hudTooltipTransit,
                    active: c.transitOnly,
                    onTap: _toggleTransit),
                const SizedBox(height: 8),
                _MiniFab(
                    icon: _follow ? Icons.navigation : Icons.my_location,
                    tooltip: CurbL10n.t.hudTooltipLocate,
                    active: _follow,
                    onLongPress: _toggleFollow,
                    longPressLabel: CurbL10n.t.hudActionFollow,
                    onTap: _locate),
                const SizedBox(height: 8),
                _MiniFab(
                    icon: switch (c.settings.value.themeMode) {
                      AppThemeMode.auto => Icons.brightness_auto,
                      AppThemeMode.light => Icons.light_mode,
                      AppThemeMode.dark => Icons.dark_mode,
                      AppThemeMode.system => Icons.brightness_medium
                    },
                    tooltip: CurbL10n.t
                        .hudTooltipTheme(_themeName(c.settings.value.themeMode)),
                    onTap: _cycleTheme),
                const SizedBox(height: 8),
                _MiniFab(
                    icon: _view == MapViewMode.flat
                        ? Icons.map_outlined
                        : Icons.threed_rotation,
                    tooltip: CurbL10n.t.hudTooltipMapView(_viewName(_view)),
                    active: _view != MapViewMode.flat,
                    onTap: _cycleView),
                const SizedBox(height: 8),
                _MiniFab(
                    icon: Icons.directions_car,
                    tooltip: 'Drive to an address',
                    onTap: () async {
                      final park = await openDriveScreen(context);
                      if (park && mounted) await _parkNow();
                    }),
                const SizedBox(height: 8),
                if (c.experience.walkingAllowed) ...[
                  _MiniFab(
                      icon: Icons.directions_walk,
                      tooltip: c.session != null ? 'Walk back to the car' : 'Walk to an address',
                      onTap: () => c.session != null
                          ? openWalkScreen(context, label: 'My car', lat: c.session!.lat, lng: c.session!.lng)
                          : openWalkScreen(context)),
                  const SizedBox(height: 8),
                ],
                // Curb dots on the map are not reachable with TalkBack; this list is the accessible way to pick a curb.
                _MiniFab(
                    icon: Icons.list_alt,
                    tooltip: CurbL10n.t.hudTooltipNearbyList,
                    onTap: () => showNearbyCurbsSheet(context, c)),
                const SizedBox(height: 12),
                // Narrow phones: icon-only so the action column stays 56 dp wide and the search panel keeps its width.
                if (MediaQuery.sizeOf(context).width < 400)
                  FloatingActionButton(
                    heroTag: 'park-now',
                    tooltip: c.session == null
                        ? CurbL10n.t.hudIParkedHere
                        : CurbL10n.t.hudRePark,
                    onPressed: _parkNow,
                    child: const Icon(Icons.local_parking),
                  )
                else
                  FloatingActionButton.extended(
                    heroTag: 'park-now',
                    onPressed: _parkNow,
                    icon: const Icon(Icons.local_parking),
                    label: Text(c.session == null
                        ? CurbL10n.t.hudIParkedHere
                        : CurbL10n.t.hudRePark),
                  ),
              ]),
        ),
      ]),
    );
  }
}

class _Hud extends StatelessWidget {
  const _Hud(
      {required this.controller,
      required this.onProfile,
      required this.onVault,
      required this.onSettings});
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
          ExcludeSemantics(
              child: Icon(
                  controller.profileLocked ? Icons.lock : Icons.lock_open,
                  size: 18,
                  color: controller.profileLocked
                      ? CurbColors.allowed
                      : CurbColors.restricted)),
          const SizedBox(width: 8),
          Expanded(
            child: Semantics(
              button: true,
              onTap:
                  onProfile, // excludeSemantics drops the InkWell's tap action: TalkBack needs it on this node
              label: CurbL10n.t.hudProfileSemantics(
                  controller.profileLocked ? 'yes' : 'no',
                  p.payByPlate,
                  p.vehicleClass.label,
                  DisplayFormat.length(controller.effectiveProfile.lengthFeet)),
              excludeSemantics: true,
              child: InkWell(
                onTap: onProfile,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(p.payByPlate,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                  letterSpacing: 0.5)),
                          Text(
                              '${controller.settings.value.vehicleLabel.isEmpty ? '' : '${controller.settings.value.vehicleLabel} · '}${p.vehicleClass.label} · ${DisplayFormat.length(controller.effectiveProfile.lengthFeet)}',
                              style: Theme.of(context).textTheme.bodySmall),
                        ]),
                  ),
                ),
              ),
            ),
          ),
          IconButton(
              tooltip: CurbL10n.t.hudTooltipVault,
              onPressed: onVault,
              icon: const Icon(Icons.receipt_long)),
          IconButton(
              tooltip: CurbL10n.t.hudTooltipSettings,
              onPressed: onSettings,
              icon: const Icon(Icons.settings_outlined)),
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

/// Says so when the live city alerts could not be refreshed or are old, so an empty alert area is never read as "no alert".
/// Hidden only while the last check succeeded recently. Announced to screen readers when it appears.
class _AlertsFreshnessBanner extends StatelessWidget {
  const _AlertsFreshnessBanner({required this.controller});
  final SessionController controller;
  @override
  Widget build(BuildContext context) {
    final st = controller.alertsStatusAt();
    if (!st.needsNotice) return const SizedBox.shrink();
    final t = CurbL10n.t;
    final text = switch (st.kind) {
      AlertsFreshness.checking => t.alertsCheckingBanner,
      AlertsFreshness.neverChecked => t.alertsNeverBanner,
      _ => st.lastChecked == null ? t.alertsNeverBanner : t.alertsStaleBanner(stampLocal(st.lastChecked!)),
    };
    final p = CurbColors.palette;
    final busy = controller.overridesRefreshing;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        liveRegion: true,
        container: true,
        child: Material(
          color: CurbColors.surface.withValues(alpha: 0.96),
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: p.restrictedText, width: 1.5)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            child: Row(children: [
              Icon(st.kind == AlertsFreshness.checking ? Icons.sync : Icons.cloud_off, size: 20, color: p.restrictedText),
              const SizedBox(width: 8),
              Expanded(child: Text(text, style: TextStyle(fontSize: 13, color: p.onSurface))),
              if (st.canRetry)
                TextButton(
                  onPressed: busy ? null : () => controller.refreshOverrides(),
                  style: TextButton.styleFrom(minimumSize: const Size(48, 48), foregroundColor: p.accent),
                  child: Text(CurbL10n.t.alertsRetry),
                ),
            ]),
          ),
        ),
      ),
    );
  }
}

/// One status row for everything that is information rather than a warning about the data itself: today's and tomorrow's
/// ASP suspensions, winter and flood notices, and the demo-data note. Shows the most important line and "+N more"; tap to
/// open the rest. (The "alerts not checked" banner stays separate because it changes how far a verdict can be trusted.)
List<(IconData, String, bool)> noticeLines(SessionController controller) {
  final o = controller.overrides;
  final today = NycClock.dateOnly(NycClock.nowWall());
  final tomorrow = today.add(const Duration(days: 1));
  final lines = <(IconData, String, bool)>[];
  if (controller.packIsSynthetic) {
    lines.add((Icons.science_outlined, CurbL10n.t.hudDemoBanner, true));
  }
  if (o.snowAlert) lines.add((Icons.ac_unit, CurbL10n.t.hudWinterBanner, false));
  if (o.floodWarning) {
    lines.add((Icons.water_drop_outlined, CurbL10n.t.hudFloodBanner, false));
  }
  final t = o.calendar[today];
  if (t != null && t.type != HolidayType.none) {
    lines.add((
      Icons.event_available,
      t.type == HolidayType.major
          ? CurbL10n.t.hudHolidayTodayMajor(t.name)
          : CurbL10n.t.hudHolidayTodayMinor(t.name),
      false
    ));
  }
  final n = o.calendar[tomorrow];
  if (n != null && n.type != HolidayType.none) {
    lines.add((
      Icons.event,
      n.type == HolidayType.major
          ? CurbL10n.t.hudHolidayTomorrowMajor(n.name)
          : CurbL10n.t.hudHolidayTomorrowMinor(n.name),
      false
    ));
  }
  return lines;
}

class _NoticeRow extends StatefulWidget {
  const _NoticeRow({required this.controller, required this.onDemoTap});
  final SessionController controller;
  final VoidCallback onDemoTap;
  @override
  State<_NoticeRow> createState() => _NoticeRowState();
}

class _NoticeRowState extends State<_NoticeRow> {
  bool _open = false;
  @override
  Widget build(BuildContext context) {
    final lines = noticeLines(widget.controller);
    if (lines.isEmpty) return const SizedBox.shrink();
    final shown = _open ? lines : lines.take(1).toList();
    final more = lines.length - 1;
    final demoFirst = lines.first.$3;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: demoFirst
            ? CurbColors.restricted.withValues(alpha: 0.22)
            : CurbColors.surface.withValues(alpha: 0.96),
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          key: const ValueKey('notice-row'),
          borderRadius: BorderRadius.circular(14),
          onTap: lines.length > 1
              ? () => setState(() => _open = !_open)
              : (demoFirst ? widget.onDemoTap : null),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    for (final l in shown)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(children: [
                          Icon(l.$1, size: 18, color: l.$3 ? CurbColors.restricted : CurbColors.allowed),
                          const SizedBox(width: 8),
                          Expanded(child: Text(l.$2, style: const TextStyle(fontSize: 12.5))),
                        ]),
                      ),
                  ]),
                ),
                if (lines.length > 1)
                  Semantics(
                    button: true,
                    label: _open ? 'Show fewer notices' : '$more more notices',
                    child: ExcludeSemantics(
                      child: Padding(
                        padding: const EdgeInsets.only(left: 8, top: 4),
                        child: Text(_open ? 'Less' : '+$more more',
                            style: TextStyle(fontSize: 12.5, color: CurbColors.accent)),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Live "time until you must move" readout (NYC wall clock), refreshed every 20 s.
class _Countdown extends StatefulWidget {
  const _Countdown(
      {required this.target, required this.color, this.big = false});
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
    if (d.isNegative) return CurbL10n.t.hudCountdownNow;
    final days = d.inDays, h = d.inHours % 24, m = d.inMinutes % 60;
    if (days > 0) return CurbL10n.t.hudDaysHours(days.toString(), h.toString());
    if (d.inHours > 0)
      return CurbL10n.t.hudHoursMinutes(d.inHours.toString(), m.toString());
    return CurbL10n.t.hudMinutesOnly(m.toString());
  }

  @override
  Widget build(BuildContext context) {
    final left = widget.target.difference(NycClock.nowWall());
    final urgent = left < const Duration(hours: 1);
    final color = urgent
        ? CurbColors.forbiddenText
        : widget.color; // light red: AA contrast for text on the dark card
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(children: [
        Icon(Icons.timer_outlined, size: widget.big ? 28 : 20, color: color),
        const SizedBox(width: 6),
        Text(
            left.isNegative
                ? CurbL10n.t.hudMoveNow
                : CurbL10n.t.hudMoveIn(fmt(left)),
            style: TextStyle(
                fontWeight: FontWeight.w800,
                fontSize: widget.big ? 26 : 17,
                color: color)),
      ]),
    );
  }
}

class _SessionCard extends StatelessWidget {
  const _SessionCard(
      {required this.controller,
      required this.onEnd,
      this.spot,
      this.onPhoto,
      this.onShowPhoto});
  final SessionController controller;
  final VoidCallback onEnd;
  final VaultEntry? spot;
  final VoidCallback? onPhoto;
  final VoidCallback? onShowPhoto;
  @override
  Widget build(BuildContext context) {
    final seg = controller.sessionSegment;
    final v = controller.sessionVerdict;
    final color = v == null
        ? CurbColors.accent
        : CurbColors.textForAnswer(
            v.answer); // text-safe variant (AA on the card); the same four answers as the sheet
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: CurbColors.surface.withValues(alpha: 0.97),
        borderRadius: BorderRadius.circular(18),
        elevation: 4,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              // Verdict shown by icon shape + word, not colour alone.
              Icon(
                  v == null
                      ? Icons.local_parking
                      : CurbColors.iconForAnswer(v.answer),
                  color: color,
                  semanticLabel: v == null
                      ? CurbL10n.t.hudParked
                      : CurbColors.labelForAnswer(v.answer)),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(
                      seg == null
                          ? CurbL10n.t.hudParked
                          : '${seg.displayName} · ${seg.sideName}',
                      style: const TextStyle(fontWeight: FontWeight.w700))),
              TextButton(onPressed: onEnd, child: Text(CurbL10n.t.hudILeft)),
            ]),
            if (v != null)
              Text(
                  // Same words and same reason as the sheet, so the card can never say green while the sheet says Not sure.
                  CurbL10n.t.hudVerdictLine(
                      CurbColors.labelForAnswer(v.answer), VerdictSummary.from(v).reason),
                  style: TextStyle(
                      fontSize: controller.driving ? 20 : null,
                      fontWeight:
                          controller.driving ? FontWeight.w700 : null)),
            if (v?.moveBy != null)
              _Countdown(
                  target: v!.moveBy!,
                  color: color,
                  big: controller.driving),
            if (controller.session != null)
              TransitNotesView(
                  controller: controller,
                  lat: controller.session!.lat,
                  lng: controller.session!.lng,
                  maxNotes: 3),
            if (controller.session != null)
              CarDistanceStrip(
                  controller: controller,
                  carLat: controller.session!.lat,
                  carLng: controller.session!.lng,
                  metersPerMinute:
                      controller.settings.value.walkSpeed.metersPerMinute),
            if (controller.session?.paidUntil != null)
              Text(
                  CurbL10n.t.hudPaidUntil(
                      _t(NycClock.toWall(controller.session!.paidUntil!))),
                  style: Theme.of(context).textTheme.bodySmall),
            if (seg?.oppositeSegmentId != null) ...[
              const SizedBox(height: 6),
              // 1-tap curb flip: GPS can put you on the wrong side of the street
              ActionChip(
                avatar: const Icon(Icons.swap_horiz, size: 18),
                label: Text(CurbL10n.t.hudFlipSide(seg!.oppositeSideName)),
                onPressed: () {
                  AppHaptics.tap();
                  controller.flipSessionSide();
                },
              ),
            ],
            if (onPhoto != null) ...[
              const SizedBox(height: 6),
              Row(children: [
                if (spot?.imagePath != null) ...[
                  Semantics(
                    button: true,
                    label: 'Show the photo of where you parked',
                    child: InkWell(
                      onTap: onShowPhoto,
                      child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: SecureImage(
                              path: spot!.imagePath!,
                              width: 56,
                              height: 56,
                              cacheWidth: 112,
                              semanticLabel: 'Photo of where you parked')),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                ActionChip(
                  avatar: const Icon(Icons.add_a_photo, size: 18),
                  label:
                      Text(spot == null ? 'Photo of my spot' : 'Retake photo'),
                  onPressed: onPhoto,
                ),
              ]),
            ],
          ]),
        ),
      ),
    );
  }

  static String _t(DateTime w) {
    return DisplayFormat.clock(w);
  }
}

/// "Your car is 320 m NE, about 4 min walk" with a button that opens walking directions. Reads a quiet position every 30 s
/// while the parked card is on screen and the map is the visible page; hidden when you are at the car or no position is available.
class CarDistanceStrip extends StatefulWidget {
  const CarDistanceStrip(
      {super.key,
      required this.controller,
      required this.carLat,
      required this.carLng,
      required this.metersPerMinute,
      this.readPosition = WalkBack.quickPosition});
  final SessionController controller;
  final double carLat;
  final double carLng;
  final double metersPerMinute;

  /// Where the phone is now (null when unknown). Injectable so tests need no GPS.
  final Future<({double lat, double lng})?> Function() readPosition;
  @override
  State<CarDistanceStrip> createState() => _CarDistanceStripState();
}

class _CarDistanceStripState extends State<CarDistanceStrip> {
  Timer? _t;
  WalkBack? _wb;

  @override
  void initState() {
    super.initState();
    // Deferred one microtask: _tick reads TickerMode.of(context), which must not be touched before initState completes.
    scheduleMicrotask(() => unawaited(_tick()));
    _t = Timer.periodic(const Duration(seconds: 30), (_) => unawaited(_tick()));
  }

  Future<void> _tick() async {
    if (!mounted || !TickerMode.of(context))
      return; // another page is covering the map: skip the GPS read
    // Never read GPS while the app is in the background (Dart timers keep firing there, and the app holds background location).
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed)
      return;
    final p = await widget.readPosition();
    if (!mounted) return;
    setState(() => _wb = p == null
        ? null
        : WalkBack.from(
            lat: p.lat,
            lng: p.lng,
            carLat: widget.carLat,
            carLng: widget.carLng));
  }

  @override
  void didUpdateWidget(covariant CarDistanceStrip old) {
    super.didUpdateWidget(old);
    if (old.carLat != widget.carLat || old.carLng != widget.carLng)
      unawaited(_tick()); // re-parked or flipped
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: widget.controller.experience,
      builder: (context, _) => widget.controller.experience.walkingAllowed
          ? _onFoot(context)
          : _onWheels(context));

  /// On wheels (Android Auto / CarPlay connected): no walking time, no walking directions, no "Car not there?". Driving words
  /// and a driving route to the saved curb instead.
  Widget _onWheels(BuildContext context) {
    final w = _wb;
    if (w == null || w.atCar) return const SizedBox.shrink();
    final l = CurbL10n.t;
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(children: [
        const Icon(Icons.directions_car, size: 18),
        const SizedBox(width: 6),
        Expanded(
            child: Text(l.carCurbDistance(DriveText.distance(w.distanceM), w.compass),
                style: Theme.of(context).textTheme.bodySmall)),
        TextButton(
            onPressed: () => WalkBack.openDirections(
                widget.carLat, widget.carLng,
                mode: TravelMode.drive),
            child: Text(l.carRouteToCurb)),
      ]),
    );
  }

  Widget _onFoot(BuildContext context) {
    final w = _wb;
    if (w == null || w.atCar) {
      // Even with no distance to show, "Car not there?" must stay reachable: it is needed exactly when you are standing at the spot.
      return Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => CarMissingScreen(controller: widget.controller))),
          icon: const Icon(Icons.search_off, size: 18),
          label: const Text('Car not there?'),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(children: [
        const Icon(Icons.directions_walk, size: 18),
        const SizedBox(width: 6),
        Expanded(
            child: Text(
                'Car: ${w.distanceText} ${w.compass} · about ${w.minutes(widget.metersPerMinute)} min walk',
                style: Theme.of(context).textTheme.bodySmall)),
        TextButton(
            onPressed: () =>
                WalkBack.openDirections(widget.carLat, widget.carLng),
            child: const Text('Walk there')),
        PopupMenuButton<Object>(
          tooltip: CurbL10n.t.hudTooltipCarMore,
          icon: const Icon(Icons.more_horiz),
          onSelected: (v) {
            if (v is TravelMode) {
              WalkBack.openDirections(widget.carLat, widget.carLng, mode: v);
            } else if (v == 'guide') {
              Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) => WalkingOnly(
                      experience: widget.controller.experience,
                      child: FindCarScreen(controller: widget.controller))));
            } else {
              Navigator.of(context).push(MaterialPageRoute<void>(
                  builder: (_) =>
                      CarMissingScreen(controller: widget.controller)));
            }
          },
          itemBuilder: (_) => [
            const PopupMenuItem<Object>(
                value: 'guide', child: Text('Guide me with a compass arrow')),
            for (final m in TravelMode.values)
              PopupMenuItem<Object>(
                  value: m, child: Text('${m.label} to the car')),
            const PopupMenuItem<Object>(
                value: 'missing', child: Text('Car not there?')),
          ],
        ),
      ]),
    );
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
    final isAsp = v.category == RuleCategory.aspStreetCleaning &&
        v.verdict != Verdict.allowed;
    final soon = v.moveBy != null &&
        v.moveBy!.difference(NycClock.nowWall()) < const Duration(hours: 3);
    if (!isAsp || !soon) return const SizedBox.shrink();
    final options = controller.filteredNearby
        .where((e) =>
            e.verdict.verdict == Verdict.allowed &&
            e.segment.segmentId != s.segmentId)
        .take(3)
        .toList();
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: CurbColors.restricted.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(Icons.cleaning_services,
                  size: 18, color: CurbColors.restricted),
              const SizedBox(width: 8),
              Text(CurbL10n.t.hudStreetCleaningSoon,
                  style: const TextStyle(fontWeight: FontWeight.w700))
            ]),
            const SizedBox(height: 4),
            if (options.isEmpty)
              Text(CurbL10n.t.hudNoLegalCurb)
            else ...[
              Text(CurbL10n.t.hudNearestLegal),
              for (final o in options)
                InkWell(
                  onTap: () => showCurbInspector(context, controller, o),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 48),
                    child: Row(children: [
                      Icon(Icons.check_circle,
                          size: 16, color: CurbColors.allowed),
                      const SizedBox(width: 6),
                      Expanded(
                          child: Text(
                              '${o.segment.displayName} · ${o.segment.sideName}')),
                      Text(DisplayFormat.distance(o.distanceM)),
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
  const _StatusStrip({required this.text, this.onOpenSettings});
  final String text;

  /// Shown next to the text when location is blocked or off (see `_locate`).
  final VoidCallback? onOpenSettings;
  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.centerLeft,
        // liveRegion: TalkBack reads a changed Pinpoint / status line without the person having to find it on screen.
        child: Semantics(
          liveRegion: true,
          container: true,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
                color: CurbColors.surface.withValues(alpha: 0.9),
                borderRadius: BorderRadius.circular(14)),
            child: onOpenSettings == null
                ? Text(text, style: Theme.of(context).textTheme.bodySmall)
                : Row(mainAxisSize: MainAxisSize.min, children: [
                    Flexible(child: Text(text, style: Theme.of(context).textTheme.bodySmall)),
                    TextButton(
                      onPressed: onOpenSettings,
                      style: TextButton.styleFrom(minimumSize: const Size(48, 48), foregroundColor: CurbColors.palette.accent),
                      child: Text(CurbL10n.t.pinpointOpenSettings),
                    ),
                  ]),
          ),
        ),
      );
}

class _MiniFab extends StatelessWidget {
  const _MiniFab(
      {required this.icon,
      required this.tooltip,
      required this.onTap,
      this.onLongPress,
      this.longPressLabel,
      this.active = false});
  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  /// Spoken name of the long-press action (TalkBack lists it in the actions menu).
  final String? longPressLabel;
  final bool active;

  /// Icon colour with at least 4.5:1 on the button face in every palette (was fixed white / black, which vanished on the
  /// light theme's white button).
  static Color iconColor(bool active) =>
      readableOn(active ? CurbColors.accent : CurbColors.surface);

  /// Whichever of white or the dark ink has the higher WCAG contrast on [bg].
  static Color readableOn(Color bg) {
    const dark = Color(0xFF10151C);
    final l = bg.computeLuminance();
    final onDark = (l + 0.05) / (dark.computeLuminance() + 0.05);
    final onWhite = 1.05 / (l + 0.05);
    return onDark >= onWhite ? dark : Colors.white;
  }

  @override
  Widget build(BuildContext context) => MergeSemantics(
        child: Semantics(
          selected: active,
          // One node for TalkBack: button + tap + (when present) a named long-press action.
          onLongPress: onLongPress,
          customSemanticsActions: onLongPress == null || longPressLabel == null
              ? null
              : {CustomSemanticsAction(label: longPressLabel!): onLongPress!},
          child: GestureDetector(
            onLongPress: onLongPress,
            child: FloatingActionButton.small(
              heroTag: tooltip,
              tooltip: tooltip,
              backgroundColor: active ? CurbColors.accent : CurbColors.surface,
              foregroundColor: iconColor(active),
              onPressed: onTap,
              child: Icon(icon),
            ),
          ),
        ),
      );
}

// Test hooks: the HUD pieces are private to this screen; the accessibility tests (test/accessibility_test.dart) build them
// directly because the full screen needs a MapLibre platform view.
@visibleForTesting
typedef HudBarForTest = _Hud;
@visibleForTesting
typedef SessionCardForTest = _SessionCard;
@visibleForTesting
typedef MissionChipsForTest = _MissionChips;
@visibleForTesting
typedef MiniFabForTest = _MiniFab;
@visibleForTesting
typedef StatusStripForTest = _StatusStrip;
@visibleForTesting
typedef AlertsFreshnessBannerForTest = _AlertsFreshnessBanner;
typedef NoticeRowForTest = _NoticeRow;
@visibleForTesting
typedef ShuffleAssistantForTest = _ShuffleAssistant;
@visibleForTesting
typedef MapKeyForTest = _MapKey;

/// A small key for the optional layers, so every colour on the map is explained while it is on screen. Text plus colour swatch
/// (never colour alone) and one spoken label for screen readers.
class _MapKey extends StatelessWidget {
  const _MapKey({required this.zones, required this.transit});
  final bool zones;
  final bool transit;

  @override
  Widget build(BuildContext context) {
    final t = CurbL10n.t;
    final items = <(Color, String)>[
      if (zones) (const Color(0xFFD64545), t.mapKeyStadium),
      if (zones) (const Color(0xFF2EC4B6), t.mapKeyIndustrial),
      if (zones) (const Color(0xFFFF5A36), t.mapKeyBusLane),
      if (transit) (const Color(0xFFFFFFFF), t.mapKeyStation),
      if (transit) (const Color(0xFFE69F00), t.mapKeySubway),
      if (transit) (const Color(0xFF2E9BFF), t.mapKeySelectBus),
      if (transit) (const Color(0xFF7A8BA6), t.mapKeyLocalBus),
    ];
    return Semantics(
      container: true,
      label: t.mapKeySemantics(items.map((e) => e.$2).join(', ')),
      child: ExcludeSemantics(
        child: Container(
          margin: const EdgeInsets.only(top: 6),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
              color: CurbColors.surface.withValues(alpha: 0.9),
              borderRadius: BorderRadius.circular(8)),
          child: Wrap(spacing: 10, runSpacing: 2, children: [
            for (final i in items)
              Row(mainAxisSize: MainAxisSize.min, children: [
                Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                        color: i.$1,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.black54, width: 1))),
                const SizedBox(width: 4),
                Text(i.$2,
                    style: TextStyle(fontSize: 12, color: CurbColors.palette.onSurface)),
              ]),
          ]),
        ),
      ),
    );
  }
}
