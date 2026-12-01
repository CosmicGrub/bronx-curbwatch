import 'package:uuid/uuid.dart';

import '../storage/local_curb_db.dart';
import '../sync/curbwatch_api.dart';

/// Crowd reports ("hydrant blocked", "rule is wrong here"): the anonymous per-install token plus the API calls.
///
/// Extracted from `SessionController` (audit item A2); the controller keeps `reportCurb` and `communityReports`.
/// The token is random, local, not an identity, and is hashed by the server. It is wiped by "Delete all my data".
class CommunityReportsService {
  CommunityReportsService({required this.db, required this.api, Uuid? uuid}) : _uuid = uuid ?? const Uuid();
  final LocalCurbDb db;
  final CurbWatchApi api;
  final Uuid _uuid;

  static const installIdKey = 'install_id';

  /// Random per-install token for community-report dedupe (created on first use).
  Future<String> installId() async {
    var id = await db.getSetting(installIdKey);
    if (id == null || id.length < 8) {
      id = _uuid.v4();
      await db.setSetting(installIdKey, id);
    }
    return id;
  }

  /// Result codes are those of [CurbWatchApi.postReport]: 'accepted', 'limited', 'slow_down' or null on failure.
  Future<String?> report(String segmentId, String kind) async => api.postReport(segmentId, kind, await installId());

  Future<List<CommunityReport>> forSegment(String segmentId) => api.reportsFor(segmentId);
}
