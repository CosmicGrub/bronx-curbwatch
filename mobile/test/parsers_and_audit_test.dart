import 'package:bronx_curbwatch/core/models/curb_models.dart';
import 'package:bronx_curbwatch/core/models/vehicle_profile.dart';
import 'package:bronx_curbwatch/core/ocr/receipt_ocr_service.dart';
import 'package:bronx_curbwatch/core/ocr/sign_text_parser.dart';
import 'package:bronx_curbwatch/core/ocr/ticket_defect_auditor.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers.dart';

void main() {
  group('SignTextParser', () {
    test('No Parking 8AM-6PM Mon-Fri', () {
      final s = SignTextParser.parse('NO PARKING 8AM-6PM MON THRU FRI', wed(9))!;
      expect(s.category, RuleCategory.noParking);
      expect(s.startMin, 8 * 60);
      expect(s.endMin, 18 * 60);
      expect(s.daysMask, 0x1F);
    });

    test('No Standing is recognised and outranks No Parking wording', () {
      final s = SignTextParser.parse('NO STANDING 7 AM - 7 PM EXCEPT SUNDAY', wed(9))!;
      expect(s.category, RuleCategory.noStanding);
    });

    test('returns null for text without a regulation', () {
      expect(SignTextParser.parse('HELLO WORLD', wed(9)), isNull);
    });
  });

  group('DocumentParser', () {
    test('muni-meter receipt: expiry, plate, meter and amount', () {
      const t = 'NYC DOT MUNI METER RECEIPT\nMETER NO: 2043117\nPLATE: ABC1234\nPAID \$2.50\nEXPIRES 02:45 PM';
      final d = DocumentParser.parse(t, wed(13));
      expect(d.isReceipt, isTrue);
      expect(d.meterNumber, '2043117');
      expect(d.plate, 'ABC1234');
      expect(d.amountCents, 250);
      expect(d.expiresWall, wed(14, 45));
    });

    test('expiry just after midnight rolls to next day when start is evening', () {
      const t = 'METER RECEIPT\nPURCHASED 11:30 PM\nEXPIRES 12:30 AM';
      final d = DocumentParser.parse(t, wed(23, 31));
      expect(d.expiresWall!.isAfter(d.startedWall!), isTrue);
    });

    test('summons is classified and fields extracted', () {
      const t = 'NOTICE OF VIOLATION\nSUMMONS NO 1234567890\nPLATE NO ABC1234\nSTATE NY\nVIOLATION CODE 37\nMETER 2043117\nFINE \$65.00\n12/02/2026 TIME 10:15 AM';
      final d = DocumentParser.parse(t, wed(12));
      expect(d.kind, DocKind.summons);
      expect(d.ticket!.summonsNumber, '1234567890');
      expect(d.ticket!.violationCode, 37);
      expect(d.ticket!.fineCents, 6500);
      expect(d.ticket!.issuedWall, wed(10, 15));
    });

    test('garbage is not confidently classified', () {
      final d = DocumentParser.parse('lorem ipsum dolor', wed(12));
      expect(d.confidence, lessThan(0.3));
    });
  });

  group('TicketDefectAuditor', () {
    final profile = VehicleProfile.civilianDefault.copyWith(licensePlate: 'ABC1234', plateState: 'NY');

    TicketFields ticket({String? meter = '2043117', String? tfo = '10:15 AM', String plate = 'ABC1234', int code = 37, String make = 'HONDA', DateTime? at}) =>
        TicketFields(
          summonsNumber: '1234567890',
          plate: plate,
          plateState: 'NY',
          make: make,
          bodyType: 'SDN',
          violationCode: code,
          issuedWall: at ?? wed(10, 15),
          timeFirstObserved: tfo,
          meterNumber: meter,
          fineCents: 6500,
        );

    AuditContext ctx({List<ReceiptCoverage> receipts = const [], bool? ruleActive = true, int? into}) => AuditContext(
          profile: profile,
          overrides: quiet(wed(10)),
          userMake: 'Honda',
          userBodyType: 'SDN',
          receiptCoverages: receipts,
          ruleActiveAtIssue: ruleActive,
          minutesIntoRestriction: into,
        );

    DefectFinding pt(AuditResult r, int n) => r.findings.firstWhere((f) => f.point == n);

    test('a clean ticket has no grounds', () {
      final r = TicketDefectAuditor.audit(ticket(), ctx());
      expect(r.hasGrounds, isFalse, reason: r.found.map((f) => f.title).join(','));
    });

    test('1: meter violation without a meter number', () {
      expect(pt(TicketDefectAuditor.audit(ticket(meter: null), ctx()), 1).status, DefectStatus.found);
    });

    test('2: missing time first observed', () {
      expect(pt(TicketDefectAuditor.audit(ticket(tfo: ''), ctx()), 2).status, DefectStatus.found);
    });

    test('3: make mismatch', () {
      expect(pt(TicketDefectAuditor.audit(ticket(make: 'FORD'), ctx()), 3).status, DefectStatus.found);
    });

    test('4: plate mismatch', () {
      expect(pt(TicketDefectAuditor.audit(ticket(plate: 'XYZ9999'), ctx()), 4).status, DefectStatus.found);
    });

    test('5: a vault receipt covering the issue time is a defense', () {
      final r = TicketDefectAuditor.audit(
        ticket(),
        ctx(receipts: [ReceiptCoverage(plate: 'ABC1234', start: wed(9, 30), expires: wed(11), meterNumber: '2043117')]),
      );
      expect(pt(r, 5).status, DefectStatus.found);
    });

    test('5: a receipt for another plate does not count', () {
      final r = TicketDefectAuditor.audit(
        ticket(),
        ctx(receipts: [ReceiptCoverage(plate: 'ZZZ0000', start: wed(9, 30), expires: wed(11), meterNumber: null)]),
      );
      expect(pt(r, 5).status, DefectStatus.clear);
    });

    test('6: ASP ticket on a suspended day', () {
      // Christmas 2026 (Friday) is a statutory ASP suspension in the offline calendar.
      final xmas = DateTime.utc(2026, 12, 25, 9, 0);
      final r = TicketDefectAuditor.audit(ticket(code: 21, at: xmas), AuditContext(profile: profile, overrides: quiet(xmas)));
      expect(pt(r, 6).status, DefectStatus.found);
    });

    test('7: issued inside the grace window', () {
      expect(pt(TicketDefectAuditor.audit(ticket(), ctx(into: 3)), 7).status, DefectStatus.found);
      expect(pt(TicketDefectAuditor.audit(ticket(), ctx(into: 20)), 7).status, DefectStatus.clear);
    });

    test('7: no regulation in effect', () {
      expect(pt(TicketDefectAuditor.audit(ticket(), ctx(ruleActive: false)), 7).status, DefectStatus.found);
    });
  });

  group('JudgmentShield', () {
    final now = DateTime.utc(2026, 12, 1);
    OpenTicket t(int daysAgo, int cents) => OpenTicket(summons: 's$daysAgo', issued: now.subtract(Duration(days: daysAgo)), fineCents: cents);

    test('stages follow the 30 / 75 / 100 day clocks', () {
      final r = JudgmentShield.assess([t(5, 6500), t(40, 6500), t(80, 6500), t(120, 6500)], now);
      final st = {for (final c in r.clocks) c.daysSince: c.stage};
      expect(st[5], TicketStage.withinResponseWindow);
      expect(st[40], TicketStage.penaltyAdded);
      expect(st[80], TicketStage.defaultNotice);
      expect(st[120], TicketStage.defaultJudgment);
    });

    test('only judgment-stage tickets count toward the threshold', () {
      final r = JudgmentShield.assess([t(120, 6500), t(5, 100000)], now);
      expect(r.judgmentSubtotalCents, 6500 + 1000);
      expect(r.bootTowEligibleNow, isFalse);
    });

    test('crossing the \$350 threshold is flagged', () {
      final many = [for (var i = 0; i < 6; i++) t(110, 6500)];
      final r = JudgmentShield.assess(many, now);
      expect(r.bootTowEligibleNow, isTrue);
    });

    test('projection finds the future crossing date', () {
      final r = JudgmentShield.assess([for (var i = 0; i < 6; i++) t(90, 6500)], now);
      expect(r.bootTowEligibleNow, isFalse);
      expect(r.crossingDate, isNotNull);
      expect(r.crossingDate!.isAfter(now), isTrue);
    });
  });
}
