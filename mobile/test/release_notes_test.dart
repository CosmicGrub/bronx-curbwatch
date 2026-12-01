// ignore_for_file: deprecated_member_use
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:bronx_curbwatch/core/release/release_notes.dart';
import 'package:bronx_curbwatch/features/settings/settings_registry.dart';
import 'package:bronx_curbwatch/features/settings/whats_new_screen.dart';

({String version, int build}) _pubspec() {
  final m = RegExp(r'^version:\s*(\S+)\+(\d+)\s*$', multiLine: true).firstMatch(File('pubspec.yaml').readAsStringSync())!;
  return (version: m.group(1)!, build: int.parse(m.group(2)!));
}

void main() {
  group('release notes (standing rule: every build has a What\'s new entry)', () {
    test('the current pubspec version is the newest entry', () {
      final p = _pubspec();
      expect(kReleaseNotes.first.version, p.version, reason: 'add a ReleaseNote for ${p.version}+${p.build} in release_notes.dart');
      expect(kReleaseNotes.first.build, p.build);
      expect(kAppVersionName, p.version);
    });
    test('entries are newest first, unique, and written for drivers', () {
      for (var i = 1; i < kReleaseNotes.length; i++) {
        expect(kReleaseNotes[i].build, lessThan(kReleaseNotes[i - 1].build));
      }
      for (final n in kReleaseNotes) {
        expect(n.changes, isNotEmpty, reason: n.version);
        expect(n.headline.trim(), isNotEmpty);
        expect(n.date, matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
        for (final c in n.changes) {
          expect(c.text.trim().length, inInclusiveRange(15, 260), reason: '${n.version}: ${c.text}');
          expect(c.text, isNot(contains('`')), reason: 'no code formatting in user text');
        }
      }
    });
    test('the changelog mentions every version that has a note', () {
      final log = File('../docs/CHANGELOG.md').readAsStringSync();
      for (final n in kReleaseNotes) {
        expect(log, contains(n.version), reason: 'CHANGELOG.md has no ${n.version}');
      }
    });
    test('notesSince returns only newer builds', () {
      expect(notesSince(null).length, kReleaseNotes.length);
      expect(notesSince(kReleaseNotes.first.build), isEmpty);
      expect(notesSince(5).map((n) => n.build), everyElement(greaterThan(5)));
    });
  });

  group('What\'s new UI', () {
    testWidgets('screen lists versions with plain labels', (t) async {
      await t.pumpWidget(const MaterialApp(home: WhatsNewScreen()));
      expect(find.text('Version ${kReleaseNotes.first.version}'), findsOneWidget);
      expect(find.textContaining('New. '), findsWidgets);
    });
    testWidgets('dialog shows once per update and marks the build seen first', (t) async {
      int? stored;
      Future<void> run(int? seen) async {
        stored = seen;
        await t.pumpWidget(MaterialApp(home: Builder(builder: (c) => TextButton(onPressed: () => showWhatsNewIfNeeded(c, currentBuild: kReleaseNotes.first.build, lastSeen: () async => stored, markSeen: (b) async => stored = b), child: const Text('go')))));
        await t.tap(find.text('go'));
        await t.pumpAndSettle();
      }

      await run(kReleaseNotes.first.build - 1);
      expect(find.text('What\'s new'), findsOneWidget);
      expect(stored, kReleaseNotes.first.build);
      await t.tap(find.text('Got it'));
      await t.pumpAndSettle();
      await run(kReleaseNotes.first.build); // already seen: nothing
      expect(find.text('What\'s new'), findsNothing);
    });
  });
}
