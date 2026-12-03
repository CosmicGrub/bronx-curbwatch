import '../diagnostics/crash_log.dart';
import 'field_test_model.dart';

class ProbeOutcome {
  const ProbeOutcome(this.status, [this.data = const {}, this.note = '']);
  final CheckStatus status;
  final Map<String, Object?> data;
  final String note;
}

/// Everything a probe may look at, as plain functions so tests can supply fakes and the screen supplies the real app.
class ProbeEnv {
  const ProbeEnv({
    required this.dbMode,
    required this.seedRevision,
    required this.expectedSeedRevision,
    required this.secretRoundTrip,
    required this.window,
    required this.notificationsEnabled,
    required this.weatherName,
    required this.parity,
    required this.installIdAgeDays,
  });

  final String Function() dbMode;
  final Future<String?> Function() seedRevision;
  final String expectedSeedRevision;
  final Future<bool> Function() secretRoundTrip;
  final Map<String, Object?> Function() window;
  final Future<bool?> Function() notificationsEnabled;

  /// Name of the forecast result, or null when the forecast could not be fetched.
  final Future<String?> Function() weatherName;

  /// (blocks compared, blocks that disagreed), or null when no blocks are loaded.
  final Future<({int checked, int mismatched})?> Function() parity;

  /// Days since the anonymous id was made, or null when it has no start time.
  final Future<int?> Function() installIdAgeDays;
}

typedef Probe = Future<ProbeOutcome> Function(ProbeEnv env);

class FieldProbes {
  FieldProbes._();

  static final Map<String, Probe> byId = {
    'storage.db_encrypted': (e) async {
      final m = e.dbMode();
      return ProbeOutcome(m == 'encrypted' ? CheckStatus.pass : CheckStatus.fail, {'mode': m});
    },
    'storage.secure_roundtrip': (e) async {
      final ok = await e.secretRoundTrip();
      return ProbeOutcome(ok ? CheckStatus.pass : CheckStatus.fail, {'ok': ok});
    },
    'data.seed_revision': (e) async {
      final got = await e.seedRevision();
      return ProbeOutcome(got == e.expectedSeedRevision ? CheckStatus.pass : CheckStatus.fail, {'installed': got, 'expected': e.expectedSeedRevision});
    },
    'eval.parity': (e) async {
      final p = await e.parity();
      if (p == null || p.checked == 0) return const ProbeOutcome(CheckStatus.skip, {}, 'No blocks loaded. Open the map, wait for blocks to appear, then run this again.');
      return ProbeOutcome(p.mismatched == 0 ? CheckStatus.pass : CheckStatus.fail, {'checked': p.checked, 'mismatched': p.mismatched});
    },
    'screen.geometry': (e) async => ProbeOutcome(CheckStatus.info, e.window()),
    'notif.enabled': (e) async {
      final on = await e.notificationsEnabled();
      if (on == null) return const ProbeOutcome(CheckStatus.info, {'enabled': null}, 'Android did not say.');
      return ProbeOutcome(on ? CheckStatus.pass : CheckStatus.fail, {'enabled': on});
    },
    'net.weather': (e) async {
      final w = await e.weatherName();
      return ProbeOutcome(CheckStatus.info, {'answered': w != null, if (w != null) 'forecast': w});
    },
    'privacy.install_id_clock': (e) async {
      final age = await e.installIdAgeDays();
      if (age == null) return const ProbeOutcome(CheckStatus.info, {'hasStart': false}, 'No id yet (it is made on the first community report).');
      return ProbeOutcome(age <= 31 ? CheckStatus.pass : CheckStatus.fail, {'hasStart': true, 'ageDays': age});
    },
  };

  /// Runs one probe. A probe that throws is reported as a failure with the error type only, and logged.
  static Future<ProbeOutcome> run(String id, ProbeEnv env) async {
    final p = byId[id];
    if (p == null) return const ProbeOutcome(CheckStatus.skip, {}, 'No automatic probe for this check.');
    try {
      return await p(env);
    } catch (e, st) {
      CrashLog.recordError('field probe $id', e, st);
      return ProbeOutcome(CheckStatus.fail, {'error': e.runtimeType.toString()}, 'The check itself crashed.');
    }
  }
}
