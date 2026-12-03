import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:bronx_curbwatch/core/net/safe_open.dart';

void main() {
  test('no file but safe_open.dart calls launchUrl', () {
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      if (f.path.endsWith('core/net/safe_open.dart')) continue;
      final t = f.readAsStringSync();
      expect(RegExp(r'\blaunchUrl\(|\blaunchUrlString\(|\blaunch\(').hasMatch(t), isFalse, reason: f.path);
      expect(t.contains("package:url_launcher/"), isFalse, reason: f.path);
    }
  });

  test('allowed and refused links', () {
    for (final ok in [
      'https://www.google.com/maps/dir/?api=1&destination=1,2',
      'https://portal.311.nyc.gov/article/?kanumber=KA-1',
      'https://www.nyc.gov/site/finance/x',
      'https://spothero.com/search?latitude=1&longitude=2',
      'tel:311',
    ]) {
      expect(isSafeLink(Uri.parse(ok)), isTrue, reason: ok);
    }
    for (final bad in [
      'http://www.google.com/maps',
      'https://evil.example/x',
      'https://nyc.gov.evil.example/x',
      'https://www.google.com:8443/x',
      'https://user:pw@www.google.com/x',
      'intent://scan/#Intent;scheme=zxing;end',
      'file:///etc/passwd',
      'javascript:alert(1)',
      'sms:311',
      'tel:311;ext=1',
      'tel:+1 212',
      'market://details?id=x',
    ]) {
      expect(isSafeLink(Uri.parse(bad)), isFalse, reason: bad);
    }
  });

  test('a refused link never reaches the launcher; an allowed one does; launcher errors return false', () async {
    final seen = <Uri>[];
    expect(await safeOpen(Uri.parse('https://evil.example/'), launcher: (u) async { seen.add(u); return true; }), isFalse);
    expect(seen, isEmpty);
    expect(await safeOpen(Uri.parse('https://maps.apple.com/?daddr=1,2'), launcher: (u) async { seen.add(u); return true; }), isTrue);
    expect(seen, hasLength(1));
    expect(await safeOpen(Uri.parse('https://maps.apple.com/'), launcher: (u) async => throw StateError('x')), isFalse);
  });
}
