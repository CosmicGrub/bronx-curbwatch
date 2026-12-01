import 'package:bronx_curbwatch/core/notifications/prompt_notifier.dart';
import 'package:bronx_curbwatch/core/notifications/quiet_prompt_notifier.dart';
import 'package:bronx_curbwatch/core/settings/app_settings.dart';
import 'package:bronx_curbwatch/core/settings/quiet_hours.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';

class _Plugin implements FlutterLocalNotificationsPlugin {
  final shown = <int>[];
  @override
  Future<void> show(int id, String? title, String? body, NotificationDetails? details, {String? payload}) async => shown.add(id);
  @override
  dynamic noSuchMethod(Invocation i) => throw UnimplementedError('${i.memberName}');
}

void main() {
  const window = QuietHours(enabled: true, startMin: 22 * 60, endMin: 7 * 60);
  final payload = PromptPayload(kind: PromptKind.parkHere, segmentId: 'S1', lat: 40.8, lng: -73.9);
  DateTime at(int h, int m) => DateTime.utc(2026, 12, 1, h, m); // NYC wall time

  Future<(_Plugin, QuietAwarePromptNotifier)> make({required bool applies, required QuietHours q, required DateTime now}) async {
    final p = _Plugin();
    return (p, QuietAwarePromptNotifier(quiet: () => q, applies: () => applies, nowWall: () => now, plugin: p));
  }

  test('setting defaults to OFF so behaviour is unchanged', () {
    expect(const AppSettings().quietAppliesToPrompts, isFalse);
    expect(AppSettings.parse(const {}).settings.quietAppliesToPrompts, isFalse);
    final on = const AppSettings().copyWith(quietAppliesToPrompts: true);
    expect(AppSettings.parse(on.toJson()).settings.quietAppliesToPrompts, isTrue);
    expect(AppSettings.fieldsBySection[SettingsSection.notifications], contains('quietAppliesToPrompts'));
  });

  test('opt-in OFF: prompt shows even at 02:00 inside quiet hours', () async {
    final (p, n) = await make(applies: false, q: window, now: at(2, 0));
    await n.showParkPrompt(title: 't', body: 'b', payload: payload);
    expect(p.shown, [PromptNotifier.parkPromptId]);
    expect(n.suppressed, 0);
  });

  test('opt-in ON: prompt is withheld inside the window, shown outside it', () async {
    var now = at(2, 0);
    final p = _Plugin();
    final n = QuietAwarePromptNotifier(quiet: () => window, applies: () => true, nowWall: () => now, plugin: p);
    await n.showParkPrompt(title: 't', body: 'b', payload: payload);
    expect(p.shown, isEmpty);
    expect(n.suppressed, 1);
    now = at(22, 0);
    await n.showParkPrompt(title: 't', body: 'b', payload: payload);
    expect(p.shown, isEmpty, reason: 'window start is quiet');
    now = at(7, 0);
    await n.showParkPrompt(title: 't', body: 'b', payload: payload);
    expect(p.shown, [PromptNotifier.parkPromptId], reason: 'window end is not quiet');
    now = at(12, 30);
    await n.showParkPrompt(title: 't', body: 'b', payload: payload);
    expect(p.shown.length, 2);
  });

  test('opt-in ON but quiet hours disabled: prompt shows', () async {
    final (p, n) = await make(applies: true, q: QuietHours.off, now: at(2, 0));
    await n.showParkPrompt(title: 't', body: 'b', payload: payload);
    expect(p.shown.length, 1);
  });
}
