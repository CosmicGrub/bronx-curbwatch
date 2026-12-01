import 'dart:math' as math;

import '../engine/rule_evaluator.dart';
import '../models/override_state.dart';
import '../models/vehicle_profile.dart';

/// Fields read off an NYC DOF parking summons (Notice of Violation).
class TicketFields {
  const TicketFields({
    this.summonsNumber,
    this.plate,
    this.plateState,
    this.make,
    this.bodyType,
    this.violationCode,
    this.violationDescription,
    this.issuedWall,
    this.timeFirstObserved,
    this.meterNumber,
    this.fineCents,
    this.location,
    this.confidence = 0,
    this.issueDateRead = true,
    this.issueTimeKnown = true,
  });

  final String? summonsNumber;
  final String? plate;
  final String? plateState;
  final String? make;
  final String? bodyType;
  final int? violationCode;
  final String? violationDescription;
  final DateTime? issuedWall;
  final String? timeFirstObserved;
  final String? meterNumber;
  final int? fineCents;
  final String? location;
  final double confidence;

  /// False when no usable issue date was found on the summons and [issuedWall] is only the time of the scan. The audit then
  /// reports the date-dependent checks as unknown instead of judging them against a date the ticket never showed.
  final bool issueDateRead;

  /// False when only the date of [issuedWall] is real (the clock part is a placeholder).
  final bool issueTimeKnown;

  Map<String, Object?> toJson() => {
        'summonsNumber': summonsNumber,
        'plate': plate,
        'plateState': plateState,
        'make': make,
        'bodyType': bodyType,
        'violationCode': violationCode,
        'violationDescription': violationDescription,
        'issuedWall': issuedWall?.toIso8601String(),
        'timeFirstObserved': timeFirstObserved,
        'meterNumber': meterNumber,
        'fineCents': fineCents,
        'location': location,
        'confidence': confidence,
        if (!issueDateRead) 'issueDateRead': false,
        if (!issueTimeKnown) 'issueTimeKnown': false,
      };

  /// Tolerant of damaged rows: a wrong type or an unparseable date becomes "not read" instead of throwing (one bad vault row must
  /// not blank the whole Tickets tab).
  factory TicketFields.fromJson(Map<String, Object?> j) {
    String? str(String k) => j[k] is String ? j[k] as String : null;
    int? integer(String k) => j[k] is num ? (j[k] as num).toInt() : null;
    final issued = str('issuedWall') == null ? null : DateTime.tryParse(str('issuedWall')!);
    return TicketFields(
      summonsNumber: str('summonsNumber'),
      plate: str('plate'),
      plateState: str('plateState'),
      make: str('make'),
      bodyType: str('bodyType'),
      violationCode: integer('violationCode'),
      violationDescription: str('violationDescription'),
      issuedWall: issued,
      timeFirstObserved: str('timeFirstObserved'),
      meterNumber: str('meterNumber'),
      fineCents: integer('fineCents'),
      location: str('location'),
      confidence: j['confidence'] is num ? (j['confidence'] as num).toDouble() : 0,
      issueDateRead: j['issueDateRead'] != false && issued != null,
      issueTimeKnown: j['issueTimeKnown'] != false,
    );
  }

  TicketFields copyWith({String? make, String? bodyType, String? plate, DateTime? issuedWall, int? fineCents}) => TicketFields(
        summonsNumber: summonsNumber,
        plate: plate ?? this.plate,
        plateState: plateState,
        make: make ?? this.make,
        bodyType: bodyType ?? this.bodyType,
        violationCode: violationCode,
        violationDescription: violationDescription,
        issuedWall: issuedWall ?? this.issuedWall,
        timeFirstObserved: timeFirstObserved,
        meterNumber: meterNumber,
        fineCents: fineCents ?? this.fineCents,
        location: location,
        confidence: confidence,
        issueDateRead: issueDateRead,
        issueTimeKnown: issueTimeKnown,
      );
}

class TicketParser {
  TicketParser._();

  static final _labelledDate = RegExp(r'(?:ISSUE\s*DATE|DATE\s*(?:OF\s*)?(?:ISSUE|ISSUED|VIOLATION|OFFENSE)|VIOLATION\s*DATE|OFFENSE\s*DATE)[:\s]*(\d{1,2})/(\d{1,2})/(\d{2,4})');
  static final _anyDate = RegExp(r'\b(\d{1,2})/(\d{1,2})/(\d{2,4})\b');

  /// A real calendar date (no month 13 / day 45 roll-over), in 2000 .. the scan year, and not more than a day after the scan.
  /// OCR misreads and typos that fail this are skipped, so the audit never runs against an impossible or future date.
  static DateTime? _validDate(String mo, String d, String y, DateTime capturedWall) {
    var year = int.parse(y);
    if (y.length <= 2) year += 2000;
    final month = int.parse(mo), day = int.parse(d);
    if (year < 2000 || month < 1 || month > 12 || day < 1 || day > 31) return null;
    final dt = DateTime.utc(year, month, day);
    if (dt.month != month || dt.day != day) return null;
    if (dt.isAfter(DateTime.utc(capturedWall.year, capturedWall.month, capturedWall.day).add(const Duration(days: 1)))) return null;
    return dt;
  }

  /// The issue moment as NYC wall clock, or null when the text holds no acceptable date. A labelled date ("ISSUE DATE") wins
  /// over the first date anywhere on the page (hearing, due and print dates also look like dates).
  static DateTime? _issueDate(String u, DateTime capturedWall, void Function(bool timeRead) onTime) {
    DateTime? day;
    for (final re in [_labelledDate, _anyDate]) {
      for (final m in re.allMatches(u)) {
        day = _validDate(m.group(1)!, m.group(2)!, m.group(3)!, capturedWall);
        if (day != null) break;
      }
      if (day != null) break;
    }
    if (day == null) return null;
    var h = 0, mi = 0;
    final tm = RegExp(r'(?:TIME|AT)[^\d\n]{0,10}(\d{1,2})[:.]?(\d{2})\s*([AP])\.?M?').firstMatch(u);
    var ok = false;
    if (tm != null) {
      final hh = int.parse(tm.group(1)!), mm = int.parse(tm.group(2)!);
      if (hh >= 1 && hh <= 12 && mm <= 59) {
        h = hh % 12 + (tm.group(3) == 'P' ? 12 : 0);
        mi = mm;
        ok = true;
      }
    }
    onTime(ok);
    return day.add(Duration(hours: h, minutes: mi));
  }

  static TicketFields parse(String text, DateTime capturedWall) {
    final u = text.toUpperCase().replaceAll('\r', '');
    String? g(String re, {int group = 1}) => RegExp(re).firstMatch(u)?.group(group);

    final summons = g(r'(?:SUMMONS|NOTICE)\s*(?:NO\.?|NUMBER|#)?[:\s#-]*(\d{10})') ?? g(r'\b(\d{10})\b');
    final plate = g(r'PLATE\s*(?:NO\.?|NUMBER|#)?[:\s#-]*([A-Z0-9]{2,8})\b');
    final state = g(r'\bSTATE[:\s]+([A-Z]{2})\b') ?? g(r'PLATE[^\n]{0,20}\b([A-Z]{2})\b\s*$');
    final make = g(r'\bMAKE[:\s]+([A-Z][A-Z0-9/ -]{1,14})');
    final body = g(r'\bBODY(?:\s*TYPE)?[:\s]+([A-Z0-9]{2,10})');
    final code = int.tryParse(g(r'VIOLATION\s*(?:CODE)?[:\s#-]*(\d{1,2})\b') ?? '');
    final desc = g(r'(?:VIOLATION\s*DESCRIPTION|DESCRIPTION)[:\s]+([A-Z0-9 ,/&.-]{4,60})');
    final tfo = g(r'TIME\s*FIRST\s*OBSERVED[:\s]*(\d{1,2}[:.]?\d{2}\s*[AP]\.?M?\.?)');
    final meter = g(r'METER\s*(?:NO\.?|NUMBER|#)?[:\s#-]*([0-9][0-9A-Z-]{2,9})');
    final fine = g(r'(?:FINE|AMOUNT\s*DUE|AMOUNT)[^\d\n$]{0,12}\$?\s*(\d{1,4}(?:\.\d{2})?)');
    final loc = g(r'(?:LOCATION|STREET)[:\s]+([A-Z0-9 ,.&/-]{4,50})');

    var timeRead = false;
    final issued = _issueDate(u, capturedWall, (read) => timeRead = read);

    var score = 0.0;
    if (summons != null) score += 0.3;
    if (code != null) score += 0.2;
    if (plate != null) score += 0.15;
    if (issued != null) score += 0.2;
    if (fine != null) score += 0.15;
    return TicketFields(
      summonsNumber: summons,
      plate: plate,
      plateState: state,
      make: make?.trim(),
      bodyType: body,
      violationCode: code,
      violationDescription: desc?.trim(),
      issuedWall: issued ?? capturedWall,
      issueDateRead: issued != null,
      issueTimeKnown: issued != null && timeRead,
      timeFirstObserved: tfo,
      meterNumber: meter,
      fineCents: fine == null ? null : (double.parse(fine) * 100).round(),
      location: loc?.trim(),
      confidence: score,
    );
  }
}

enum DefectStatus { found, clear, unknown }

class DefectFinding {
  const DefectFinding({required this.point, required this.title, required this.status, required this.detail, required this.citation});
  final int point;
  final String title;
  final DefectStatus status;
  final String detail;
  final String citation;
}

class AuditContext {
  const AuditContext({
    required this.profile,
    required this.overrides,
    this.userMake,
    this.userBodyType,
    this.receiptCoverages = const [],
    this.ruleActiveAtIssue,
    this.minutesIntoRestriction,
  });

  final VehicleProfile profile;
  final OverrideState overrides;

  /// The make / body type of the user's own vehicle (profile lacks them; entered in the vault).
  final String? userMake;
  final String? userBodyType;

  /// Vault receipts as (plate, start, expiry) wall-clock coverage intervals.
  final List<ReceiptCoverage> receiptCoverages;

  /// Result of evaluating the pack's rules at the ticket's location and time (null = location unknown).
  final bool? ruleActiveAtIssue;

  /// Minutes between the start of the governing restriction and the issue time (null = unknown).
  final int? minutesIntoRestriction;
}

class ReceiptCoverage {
  const ReceiptCoverage({required this.plate, required this.start, required this.expires, required this.meterNumber});
  final String? plate;
  final DateTime? start;
  final DateTime expires;
  final String? meterNumber;
}

class AuditResult {
  const AuditResult({required this.findings});
  final List<DefectFinding> findings;

  List<DefectFinding> get found => findings.where((f) => f.status == DefectStatus.found).toList();
  bool get hasGrounds => found.isNotEmpty;

  /// Shown with every audit (screen and PDF). The checks compare what the app could read with the data it has; they do not
  /// decide whether a ticket is valid, and nothing here predicts how a hearing will go.
  static const disclaimer = 'Informational checklist, not legal advice. It compares text read from your photo with your own records and may contain reading errors. Check each point against the summons itself and the NYC Department of Finance instructions.';

  String get recommendation {
    final n = found.length;
    if (n == 0) return 'None of the seven checks flagged a problem. That does not mean the ticket is valid or invalid. Check the signage and your receipts before paying.';
    if (n == 1) return 'One check flagged something worth a closer look. Compare it with the summons and your records, then decide whether to dispute online or by mail within the response window.';
    return '$n checks flagged something worth a closer look. Compare each with the summons and your records before you decide whether to dispute.';
  }
}

/// 7-point checklist for a parking summons (informational, see [AuditResult.disclaimer]).
class TicketDefectAuditor {
  TicketDefectAuditor._();

  /// Characters the camera and OCR commonly swap. A plate that differs only by these is more likely a misread than a wrong plate.
  static const _confusions = [
    ['O', '0'], ['O', 'Q'], ['0', 'Q'], ['I', '1'], ['L', '1'], ['B', '8'], ['S', '5'], ['Z', '2'], ['G', '6'], ['D', '0'],
  ];

  static bool _ocrConfusable(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      if (a[i] == b[i]) continue;
      final ok = _confusions.any((p) => (p[0] == a[i] && p[1] == b[i]) || (p[1] == a[i] && p[0] == b[i]));
      if (!ok) return false;
      diff++;
    }
    return diff > 0 && diff <= 2;
  }

  static String _n(String? s) => (s ?? '').toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

  /// Meter violations (muni-meter / pay-by-plate): 37 = expired muni-meter, 38 = failing to show receipt.
  static bool isMeterCode(int? c) => c == 37 || c == 38;

  static AuditResult audit(TicketFields t, AuditContext c) {
    final f = <DefectFinding>[];

    // 1. VC 37 / meter violations must state the meter number.
    if (isMeterCode(t.violationCode)) {
      f.add(DefectFinding(
        point: 1,
        title: 'Meter number on the summons',
        status: (t.meterNumber ?? '').isEmpty ? DefectStatus.found : DefectStatus.clear,
        detail: (t.meterNumber ?? '').isEmpty
            ? 'Violation ${t.violationCode} is a meter violation but no meter number is printed on the summons.'
            : 'Meter ${t.meterNumber} is printed.',
        citation: 'Summons content requirements (meter violations must identify the meter)',
      ));
    } else {
      f.add(DefectFinding(
        point: 1,
        title: 'Meter number on the summons',
        status: t.violationCode == null ? DefectStatus.unknown : DefectStatus.clear,
        detail: t.violationCode == null ? 'Violation code not read. Re-scan the summons.' : 'Not a meter violation.',
        citation: 'Summons content requirements (meter violations)',
      ));
    }

    // 2. "Time First Observed" must be present.
    f.add(DefectFinding(
      point: 2,
      title: '"Time First Observed"',
      status: (t.timeFirstObserved ?? '').trim().isEmpty ? DefectStatus.found : DefectStatus.clear,
      detail: (t.timeFirstObserved ?? '').trim().isEmpty
          ? 'The "Time First Observed" field is blank or unreadable.'
          : 'Time first observed: ${t.timeFirstObserved}.',
      citation: 'Summons content requirements (observation time)',
    ));

    // 3. VTL § 238(2): vehicle description (make / body type) must match.
    final tm = _n(t.make), um = _n(c.userMake);
    final tb = _n(t.bodyType), ub = _n(c.userBodyType);
    if (um.isEmpty && ub.isEmpty) {
      f.add(const DefectFinding(
        point: 3, title: 'Make / body type match', status: DefectStatus.unknown,
        detail: 'Enter your vehicle make and body type in the vault to compare against the summons.', citation: 'NY VTL § 238(2)',
      ));
    } else {
      final makeBad = um.isNotEmpty && tm.isNotEmpty && !(tm.contains(um) || um.contains(tm));
      final bodyBad = ub.isNotEmpty && tb.isNotEmpty && tb != ub;
      f.add(DefectFinding(
        point: 3,
        title: 'Make / body type match',
        status: (makeBad || bodyBad) ? DefectStatus.found : DefectStatus.clear,
        detail: (makeBad || bodyBad)
            ? 'Summons says ${t.make ?? '?'} / ${t.bodyType ?? '?'}, your vehicle is ${c.userMake ?? '?'} / ${c.userBodyType ?? '?'}.'
            : 'Vehicle description matches.',
        citation: 'NY VTL § 238(2)',
      ));
    }

    // 4. Plate / state must match the vehicle locked to this device.
    final pp = _n(c.profile.licensePlate), tp = _n(t.plate);
    if (pp.isEmpty || tp.isEmpty) {
      f.add(const DefectFinding(
        point: 4, title: 'Plate and state match', status: DefectStatus.unknown,
        detail: 'Lock your plate to this device and make sure the plate was read from the summons.', citation: 'NY VTL § 238(2)',
      ));
    } else {
      final misread = pp != tp && _ocrConfusable(pp, tp);
      final plateBad = pp != tp && !misread;
      final stateBad = (t.plateState ?? '').isNotEmpty && t.plateState!.toUpperCase() != c.profile.plateState.toUpperCase();
      f.add(DefectFinding(
        point: 4,
        title: 'Plate and state match',
        status: (plateBad || stateBad) ? DefectStatus.found : (misread ? DefectStatus.unknown : DefectStatus.clear),
        detail: (plateBad || stateBad)
            ? 'Summons plate ${t.plate ?? '?'} (${t.plateState ?? '?'}) differs from your ${c.profile.licensePlate} (${c.profile.plateState}).'
            : misread
                ? 'The plate read from the photo (${t.plate}) differs from yours (${c.profile.licensePlate}) only in look-alike characters, so it may be a misread. Check the plate on the summons itself.'
                : 'Plate and state match.',
        citation: 'NY VTL § 238(2)',
      ));
    }

    // 5. A vault receipt covering the issue time may show the meter was paid.
    final issued = t.issueDateRead ? t.issuedWall : null; // a scan-time placeholder is not an issue date
    final timeKnown = t.issueTimeKnown;
    ReceiptCoverage? covering;
    if (issued != null && timeKnown) {
      for (final r in c.receiptCoverages) {
        final plateOk = r.plate == null || tp.isEmpty || _n(r.plate) == tp;
        final startOk = r.start == null || !issued.isBefore(r.start!);
        final endOk = !issued.isAfter(r.expires.add(const Duration(minutes: RuleEvaluator.graceMinutes)));
        if (plateOk && startOk && endOk) {
          covering = r;
          break;
        }
      }
    }
    f.add(DefectFinding(
      point: 5,
      title: 'Active receipt in your vault',
      status: issued == null || !timeKnown ? DefectStatus.unknown : (covering != null ? DefectStatus.found : DefectStatus.clear),
      detail: issued == null || !timeKnown
          ? 'Issue date or time not read.'
          : covering != null
              ? 'Your receipt${covering.meterNumber != null ? ' (meter ${covering.meterNumber})' : ''} covered the vehicle until ${covering.expires.toIso8601String().substring(11, 16)}: it may be useful as proof of payment.'
              : 'No vault receipt covers the issue time.',
      citation: '34 RCNY § 4-08 (payment defense)',
    ));

    // 6. ASP suspension on the issue date (violation 21 = street cleaning).
    if (t.violationCode == 21 && issued != null) {
      final h = c.overrides.entryOn(issued);
      final suspended = c.overrides.aspSuspendedOn(issued);
      f.add(DefectFinding(
        point: 6,
        title: 'Alternate-side suspension that day',
        status: suspended ? DefectStatus.found : DefectStatus.clear,
        detail: suspended
            ? 'ASP was suspended on ${issued.toIso8601String().substring(0, 10)}${h != null && h.name.isNotEmpty ? ' (${h.name})' : ''}. Compare it with the NYC DOT suspension notice for that date.'
            : 'No ASP suspension on the issue date.',
        citation: 'NYC DOT / 311 Alternate Side Parking suspensions',
      ));
    } else {
      f.add(DefectFinding(
        point: 6,
        title: 'Alternate-side suspension that day',
        status: t.violationCode == null || issued == null ? DefectStatus.unknown : DefectStatus.clear,
        detail: t.violationCode == null
            ? 'Violation code not read.'
            : t.violationCode == 21
                ? 'Issue date not read.'
                : 'Not a street-cleaning (21) violation.',
        citation: 'NYC DOT / 311 Alternate Side Parking suspensions',
      ));
    }

    // 7. Issued inside the 5-minute grace window, or when the pack shows no regulation in effect.
    final grace = c.minutesIntoRestriction != null && c.minutesIntoRestriction! >= 0 && c.minutesIntoRestriction! < RuleEvaluator.graceMinutes;
    final noRule = c.ruleActiveAtIssue == false;
    f.add(DefectFinding(
      point: 7,
      title: 'Grace period / regulation in effect',
      status: (grace || noRule) ? DefectStatus.found : (c.ruleActiveAtIssue == null ? DefectStatus.unknown : DefectStatus.clear),
      detail: grace
          ? 'Issued ${c.minutesIntoRestriction} min after the restriction began: inside the ${RuleEvaluator.graceMinutes}-minute grace period.'
          : noRule
              ? 'Curb data shows no matching regulation in effect at that time and place. Verify the posted sign and photograph it.'
              : c.ruleActiveAtIssue == null
                  ? 'Location not matched to a curb segment.'
                  : 'A regulation was in effect and grace had passed.',
      citation: Citations.grace,
    ));

    return AuditResult(findings: f);
  }
}

// ---------------------------------------------------------------------------------------------
// $350 Boot / Tow judgment threshold shield
// ---------------------------------------------------------------------------------------------

/// Configurable DOF clock constants. Defaults mirror the product brief (30-day penalty, 75- and 100-day
/// default clocks, $350 boot/tow threshold); verify the penalty amount against your own DOF notice.
class DofClock {
  const DofClock({
    this.penaltyDay = 30,
    this.defaultNoticeDay = 75,
    this.defaultJudgmentDay = 100,
    this.bootTowThresholdCents = 35000,
    this.latePenaltyCents = 1000,
  });
  final int penaltyDay;
  final int defaultNoticeDay;
  final int defaultJudgmentDay;
  final int bootTowThresholdCents;
  final int latePenaltyCents;
}

enum TicketStage { withinResponseWindow, penaltyAdded, defaultNotice, defaultJudgment }

class OpenTicket {
  const OpenTicket({required this.summons, required this.issued, required this.fineCents});
  final String summons;
  final DateTime issued; // real instant
  final int fineCents;
}

class TicketClock {
  const TicketClock({
    required this.ticket,
    required this.daysSince,
    required this.stage,
    required this.amountDueCents,
    required this.penaltyAt,
    required this.defaultNoticeAt,
    required this.judgmentAt,
  });
  final OpenTicket ticket;
  final int daysSince;
  final TicketStage stage;
  final int amountDueCents;
  final DateTime penaltyAt;
  final DateTime defaultNoticeAt;
  final DateTime judgmentAt;
  int daysToNextCliff(DofClock c) {
    final next = [c.penaltyDay, c.defaultNoticeDay, c.defaultJudgmentDay].where((d) => d > daysSince);
    return next.isEmpty ? 0 : next.reduce(math.min) - daysSince;
  }
}

class ShieldReport {
  const ShieldReport({
    required this.clocks,
    required this.judgmentSubtotalCents,
    required this.thresholdCents,
    required this.headroomCents,
    required this.crossingDate,
    required this.atRisk,
    required this.bootTowEligibleNow,
  });
  final List<TicketClock> clocks;
  final int judgmentSubtotalCents;
  final int thresholdCents;
  final int headroomCents;

  /// Date the judgment subtotal is projected to reach the threshold if nothing is paid (null = never).
  final DateTime? crossingDate;
  final bool atRisk; // crossing within 14 days
  final bool bootTowEligibleNow;
}

class JudgmentShield {
  JudgmentShield._();

  static ShieldReport assess(List<OpenTicket> tickets, DateTime now, {DofClock clock = const DofClock()}) {
    final clocks = <TicketClock>[];
    for (final t in tickets) {
      final days = now.difference(t.issued).inDays;
      final stage = days >= clock.defaultJudgmentDay
          ? TicketStage.defaultJudgment
          : days >= clock.defaultNoticeDay
              ? TicketStage.defaultNotice
              : days >= clock.penaltyDay
                  ? TicketStage.penaltyAdded
                  : TicketStage.withinResponseWindow;
      final due = t.fineCents + (days >= clock.penaltyDay ? clock.latePenaltyCents : 0);
      clocks.add(TicketClock(
        ticket: t,
        daysSince: days,
        stage: stage,
        amountDueCents: due,
        penaltyAt: t.issued.add(Duration(days: clock.penaltyDay)),
        defaultNoticeAt: t.issued.add(Duration(days: clock.defaultNoticeDay)),
        judgmentAt: t.issued.add(Duration(days: clock.defaultJudgmentDay)),
      ));
    }
    final judged = clocks.where((c) => c.stage == TicketStage.defaultJudgment).fold<int>(0, (a, c) => a + c.amountDueCents);

    // Project when tickets still short of judgment will push the subtotal over the threshold.
    DateTime? crossing;
    if (judged >= clock.bootTowThresholdCents) {
      crossing = now;
    } else {
      final pending = clocks.where((c) => c.stage != TicketStage.defaultJudgment).toList()..sort((a, b) => a.judgmentAt.compareTo(b.judgmentAt));
      var running = judged;
      for (final c in pending) {
        running += c.ticket.fineCents + clock.latePenaltyCents;
        if (running >= clock.bootTowThresholdCents) {
          crossing = c.judgmentAt;
          break;
        }
      }
    }
    return ShieldReport(
      clocks: clocks..sort((a, b) => a.ticket.issued.compareTo(b.ticket.issued)),
      judgmentSubtotalCents: judged,
      thresholdCents: clock.bootTowThresholdCents,
      headroomCents: clock.bootTowThresholdCents - judged,
      crossingDate: crossing,
      atRisk: crossing != null && crossing.difference(now) <= const Duration(days: 14),
      bootTowEligibleNow: judged >= clock.bootTowThresholdCents,
    );
  }
}
