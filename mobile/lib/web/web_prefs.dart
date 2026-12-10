import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// The few options the iPhone web app remembers between visits (browser storage on this device only; nothing is sent
/// anywhere). Values are stored as indexes and every one is range-checked on read, so a stale or edited value can never
/// crash the app or select something that no longer exists: it falls back to the default.
class WebPrefs {
  const WebPrefs({
    this.answerPill = true,
    this.answerSize = 0,
    this.actionSide = 0,
    this.vehicle = 0,
    this.mission = 0,
  });
  final bool answerPill;
  final int answerSize;
  final int actionSide;
  final int vehicle;
  final int mission;

  static const key = 'web_prefs_v1';

  Map<String, Object> toJson() => {
        'answerPill': answerPill,
        'answerSize': answerSize,
        'actionSide': actionSide,
        'vehicle': vehicle,
        'mission': mission,
      };

  static int _idx(Object? v, int len) => v is int && v >= 0 && v < len ? v : 0;

  /// [sizes], [sides], [vehicles], [missions] are the current option counts.
  static WebPrefs parse(String? raw, {required int sizes, required int sides, required int vehicles, required int missions}) {
    if (raw == null) return const WebPrefs();
    try {
      final j = jsonDecode(raw);
      if (j is! Map) return const WebPrefs();
      return WebPrefs(
        answerPill: j['answerPill'] is bool ? j['answerPill'] as bool : true,
        answerSize: _idx(j['answerSize'], sizes),
        actionSide: _idx(j['actionSide'], sides),
        vehicle: _idx(j['vehicle'], vehicles),
        mission: _idx(j['mission'], missions),
      );
    } on FormatException {
      // silent-ok: a corrupt browser-storage value is expected after edits; falling back to defaults is the handling
      return const WebPrefs();
    }
  }

  static Future<String?> read() async => (await SharedPreferences.getInstance()).getString(key);
  Future<void> write() async => (await SharedPreferences.getInstance()).setString(key, jsonEncode(toJson()));
}
