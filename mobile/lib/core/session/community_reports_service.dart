import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../diagnostics/crash_log.dart';
import '../storage/device_profile_repository.dart' show KeystoreSecretStore, SecretStore;
import '../storage/local_curb_db.dart';
import '../sync/curbwatch_api.dart';

/// Crowd reports ("hydrant blocked", "rule is wrong here"): the anonymous per-install id, the install token the server
/// issues for it, and the API calls.
///
/// Extracted from `SessionController` (audit item A2); the controller keeps `reportCurb` and `communityReports`.
///
/// Identity: the install id is random and local (never an account). The server mints an HMAC "install token" for it
/// (`POST /v1/installs`); `POST /v1/reports` is refused without that token (`X-Install-Token`). The token is kept in the
/// platform secure store (Android Keystore / iOS Keychain) next to the id it belongs to, never in the SQLite database, and
/// is erased by "Delete all my data" ([clearInstallToken]).
///
/// Offline: a report that cannot be sent because the network or server is down is kept in a small local queue (segment id,
/// kind and the minute it was tapped; no location, no plate) and sent the next time a report succeeds or [flushQueued] runs.
/// A 401 re-registers once and retries once; there are no retry loops.
class CommunityReportsService {
  CommunityReportsService({required this.db, required this.api, Uuid? uuid, SecretStore? secrets, DateTime Function()? now})
      : _uuid = uuid ?? const Uuid(),
        _secrets = secrets ?? KeystoreSecretStore(),
        _now = now ?? DateTime.now;
  final LocalCurbDb db;
  final CurbWatchApi api;
  final Uuid _uuid;
  final SecretStore _secrets;
  final DateTime Function() _now;

  static const installIdKey = 'install_id';

  /// Secure-store entry holding `<installId>|<token>`. The id prefix means a token is only ever used with the id it was
  /// issued for: after a wipe (new id) the old token is ignored even if deleting it had failed.
  static const storageEntry = 'curbwatch.install_token.v1';

  /// Settings row with the offline queue (JSON list). Removed with the rest of the settings by the wipe.
  static const queueKey = 'report_queue_v1';
  static const maxQueued = 25;
  static const maxQueuedAge = Duration(days: 7);

  Future<void> _chain = Future<void>.value();

  /// One report operation at a time, so two taps (or a tap during a flush) cannot register twice or double-send the queue.
  Future<T> _serial<T>(Future<T> Function() fn) {
    final r = _chain.then((_) => fn());
    _chain = r.then((_) {}, onError: (Object _) {});
    return r;
  }

  /// When the current id was made (ms since epoch, UTC). Lives next to the id and goes with it on a wipe.
  static const installIdBornKey = 'install_id_born';

  /// How long one id lives. After this the app starts a new random id (and registers it for a new token), so reports sent
  /// months apart cannot be tied to one install by the id they carry. The server needs no change: tokens are derived per
  /// id, and registrations are already capped per network address per day.
  static const rotateAfter = Duration(days: 30);

  /// Random per-install id for community-report dedupe (created on first use, replaced every [rotateAfter]).
  Future<String> installId() async {
    var id = await db.getSetting(installIdKey);
    final nowMs = _now().toUtc().millisecondsSinceEpoch;
    final born = int.tryParse(await db.getSetting(installIdBornKey) ?? '');
    final tooOld = born != null && nowMs - born >= rotateAfter.inMilliseconds;
    if (id == null || id.length < 8 || tooOld) {
      id = _uuid.v4();
      await db.setSetting(installIdKey, id);
      await db.setSetting(installIdBornKey, '$nowMs');
    } else if (born == null || born > nowMs) {
      // An id from before rotation existed, or a clock that moved backwards: start its clock now rather than never rotating.
      await db.setSetting(installIdBornKey, '$nowMs');
    }
    return id;
  }

  // ---- install token -------------------------------------------------------------------------------------------------

  Future<String?> _storedToken(String id) async {
    try {
      final raw = await _secrets.read(storageEntry);
      if (raw == null) return null;
      final i = raw.indexOf('|');
      if (i <= 0 || raw.substring(0, i) != id) return null;
      final t = raw.substring(i + 1);
      return t.isEmpty ? null : t;
    } catch (e, st) {
      CrashLog.recordError('install token read', e, st);
      return null;
    }
  }

  /// Asks the server for a token and stores it. Null when registration failed (offline, throttled, server not set up).
  Future<String?> _register(String id) async {
    final t = await api.registerInstall(id);
    if (t == null) return null;
    try {
      await _secrets.write(storageEntry, '$id|$t');
    } catch (e, st) {
      CrashLog.recordError('install token write', e, st); // still usable for this run; registered again next launch
    }
    return t;
  }

  /// Erases the stored token ("Delete all my data"). Throws when the secure store cannot delete it, so the wipe reports it.
  Future<void> clearInstallToken() => _secrets.delete(storageEntry);

  // ---- sending -------------------------------------------------------------------------------------------------------

  /// One attempt with the token, re-registering once on a 401 and retrying once. Never loops.
  Future<ReportOutcome> _submit(String id, String segmentId, String kind) async {
    var token = await _storedToken(id);
    if (token == null) {
      token = await _register(id);
      if (token == null) return ReportOutcome.transient; // cannot authenticate right now: keep the report for later
    }
    var out = await api.postReportOutcome(segmentId, kind, id, token: token);
    if (out == ReportOutcome.unauthorized) {
      final fresh = await _register(id);
      if (fresh == null) return ReportOutcome.transient;
      out = await api.postReportOutcome(segmentId, kind, id, token: fresh);
    }
    return out;
  }

  /// Result codes are those of [CurbWatchApi.postReport] plus 'queued' (kept for later because the network or server is
  /// unavailable): 'accepted', 'limited', 'slow_down', 'queued' or null (rejected, or the token could not be obtained).
  Future<String?> report(String segmentId, String kind) => _serial(() async {
        final id = await installId();
        final out = await _submit(id, segmentId, kind);
        switch (out) {
          case ReportOutcome.accepted:
            await _flush(id);
            return 'accepted';
          case ReportOutcome.limited:
            return 'limited';
          case ReportOutcome.slowDown:
            return 'slow_down';
          case ReportOutcome.transient:
            await _enqueue(segmentId, kind);
            return 'queued';
          case ReportOutcome.unauthorized:
          case ReportOutcome.rejected:
            return null;
        }
      });

  /// Sends the queued reports (oldest first). Stops at the first one that cannot be sent; sent and permanently rejected
  /// ones are removed. Returns how many were accepted. Safe to call at any time; never throws.
  Future<int> flushQueued() => _serial(() async {
        try {
          if ((await _loadQueue()).isEmpty) return 0; // nothing waiting: no id, no token, no request
          return await _flush(await installId());
        } catch (e, st) {
          CrashLog.recordError('report queue flush', e, st);
          return 0;
        }
      });

  Future<int> _flush(String id) async {
    var sent = 0;
    try {
      var q = await _loadQueue();
      while (q.isNotEmpty) {
        final head = q.first;
        final out = await _submit(id, head.segmentId, head.kind);
        if (out == ReportOutcome.accepted || out == ReportOutcome.rejected) {
          if (out == ReportOutcome.accepted) sent++;
          q = q.sublist(1);
          await _saveQueue(q);
          continue;
        }
        break; // limited, slow down, unauthorized after one re-registration, or still offline: try again on a later flush
      }
    } catch (e, st) {
      CrashLog.recordError('report queue flush', e, st);
    }
    return sent;
  }

  /// Number of reports waiting to be sent.
  Future<int> queuedCount() async => (await _loadQueue()).length;

  Future<void> _enqueue(String segmentId, String kind) async {
    final q = await _loadQueue();
    if (q.any((e) => e.segmentId == segmentId && e.kind == kind)) return; // the server counts one vote per segment+kind anyway
    q.add(_Queued(segmentId, kind, _now().toUtc().millisecondsSinceEpoch ~/ 60000 * 60000));
    while (q.length > maxQueued) {
      q.removeAt(0);
    }
    await _saveQueue(q);
  }

  Future<List<_Queued>> _loadQueue() async {
    final raw = await db.getSetting(queueKey);
    if (raw == null) return [];
    final cutoff = _now().toUtc().subtract(maxQueuedAge).millisecondsSinceEpoch;
    try {
      final j = jsonDecode(raw);
      if (j is! List) return [];
      return [
        for (final e in j)
          if (e is Map && e['s'] is String && e['k'] is String && e['t'] is int && (e['t'] as int) >= cutoff) _Queued(e['s'] as String, e['k'] as String, e['t'] as int),
      ];
    } on FormatException { /* silent-ok: unparseable optional input falls back to the default */
      return []; // a damaged queue is dropped rather than blocking reports
    }
  }

  Future<void> _saveQueue(List<_Queued> q) async {
    await db.setSetting(queueKey, jsonEncode([for (final e in q) {'s': e.segmentId, 'k': e.kind, 't': e.atMs}]));
  }

  Future<List<CommunityReport>> forSegment(String segmentId) => api.reportsFor(segmentId);
}

class _Queued {
  const _Queued(this.segmentId, this.kind, this.atMs);
  final String segmentId;
  final String kind;
  final int atMs;
}
