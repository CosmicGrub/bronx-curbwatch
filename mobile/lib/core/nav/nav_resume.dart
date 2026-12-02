import 'dart:convert';

/// A trip that was in progress, saved on the phone only so it can be offered again after the system closes the app.
class ResumeTrip {
  const ResumeTrip({required this.label, required this.lat, required this.lng, required this.walking, required this.savedAt});
  final String label;
  final double lat;
  final double lng;
  final bool walking;
  final DateTime savedAt;

  String toJson() => jsonEncode({'l': label, 'a': lat, 'o': lng, 'w': walking, 't': savedAt.millisecondsSinceEpoch});

  static ResumeTrip? tryParse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      final lat = (m['a'] as num).toDouble(), lng = (m['o'] as num).toDouble();
      if (lat < 40.3 || lat > 41.1 || lng < -74.4 || lng > -73.5) return null; // not in the city: ignore a damaged record
      return ResumeTrip(label: m['l'] as String, lat: lat, lng: lng, walking: m['w'] == true, savedAt: DateTime.fromMillisecondsSinceEpoch(m['t'] as int));
    } catch (_) {
      return null; // silent-ok: a damaged saved trip is just not offered
    }
  }
}

/// Where the unfinished trip is kept. The app uses shared preferences; tests use memory.
abstract class ResumeStore {
  Future<String?> read();
  Future<void> write(String value);
  Future<void> clear();

  /// Small yes/no marks kept next to the trip (for example, that the battery tip was already shown).
  Future<bool> flag(String key);
  Future<void> setFlag(String key);
}

class MemoryResumeStore implements ResumeStore {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async => value = v;
  @override
  Future<void> clear() async => value = null;
  final Set<String> flags = {};
  @override
  Future<bool> flag(String key) async => flags.contains(key);
  @override
  Future<void> setFlag(String key) async => flags.add(key);
}

/// Saves the destination when guidance starts and clears it on arrival or when the person ends the trip. An old trip is never offered.
class NavResume {
  NavResume(this.store, {this.maxAge = const Duration(hours: 2), DateTime Function()? clock}) : _clock = clock ?? DateTime.now;
  final ResumeStore store;
  final Duration maxAge;
  final DateTime Function() _clock;

  Future<void> started({required String label, required double lat, required double lng, required bool walking}) =>
      store.write(ResumeTrip(label: label, lat: lat, lng: lng, walking: walking, savedAt: _clock()).toJson());

  Future<void> finished() => store.clear();

  Future<bool> batteryTipShown() => store.flag('nav.battery.asked');
  Future<void> markBatteryTipShown() => store.setFlag('nav.battery.asked');

  /// The trip to offer on launch, or null. Expired and damaged records are removed.
  Future<ResumeTrip?> pending() async {
    final t = ResumeTrip.tryParse(await store.read());
    if (t == null) {
      await store.clear();
      return null;
    }
    if (_clock().difference(t.savedAt) > maxAge) {
      await store.clear();
      return null;
    }
    return t;
  }
}
