import 'package:shared_preferences/shared_preferences.dart';

/// Remembers the last build whose "What's new" the user has seen, so the dialog shows once per update.
class WhatsNewStore {
  WhatsNewStore([this._load]);
  final Future<SharedPreferences> Function()? _load;
  static const key = 'whats_new.lastSeenBuild';

  Future<SharedPreferences> _p() => (_load ?? SharedPreferences.getInstance)();

  Future<int?> lastSeenBuild() async {
    try {
      return (await _p()).getInt(key);
    } catch (_) {
      return null; // silent-ok: unreadable prefs just mean the dialog may show again
    }
  }

  Future<void> markSeen(int build) async {
    try {
      await (await _p()).setInt(key, build);
    } catch (_) {
      // silent-ok: losing this flag only means the notes can reappear after the next update
    }
  }
}
