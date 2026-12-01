import '../l10n/curb_l10n.dart';

/// Where a parking-ticket dispute stands. Stored in the vault entry's `dispute` JSON.
enum DisputeStage {
  notStarted,
  filed,
  hearingScheduled,
  won,
  lost,
  paid;

  String get label => switch (this) {
        notStarted => CurbL10n.t.disputeStageNotStarted,
        filed => CurbL10n.t.disputeStageFiled,
        hearingScheduled => CurbL10n.t.disputeStageHearing,
        won => CurbL10n.t.disputeStageWon,
        lost => CurbL10n.t.disputeStageLost,
        paid => CurbL10n.t.disputeStagePaid,
      };

  /// Nothing left to do (so the ticket stops counting as open).
  bool get closed => this == won || this == lost || this == paid;

  static DisputeStage parse(String? s) => DisputeStage.values.firstWhere((e) => e.name == s, orElse: () => DisputeStage.notStarted);
}

class DisputeInfo {
  const DisputeInfo({this.stage = DisputeStage.notStarted, this.hearingWall, this.note = ''});
  final DisputeStage stage;
  final DateTime? hearingWall; // NYC wall clock
  final String note;

  Map<String, Object?> toJson() => {
        'stage': stage.name,
        if (hearingWall != null) 'hearingWall': hearingWall!.toIso8601String(),
        if (note.isNotEmpty) 'note': note,
      };

  static DisputeInfo fromJson(Object? j) {
    if (j is! Map) return const DisputeInfo();
    return DisputeInfo(
      stage: DisputeStage.parse(j['stage'] as String?),
      hearingWall: j['hearingWall'] == null ? null : DateTime.tryParse(j['hearingWall'] as String),
      note: (j['note'] as String?) ?? '',
    );
  }
}
