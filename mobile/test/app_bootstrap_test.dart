// ignore_for_file: deprecated_member_use
import 'dart:async';

import 'package:bronx_curbwatch/core/app_bootstrap.dart';
import 'package:bronx_curbwatch/core/l10n/curb_locales.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('CurbWatchMaterialApp: English (US) by default, shipped translations supported, dark theme, no debug banner, given title', (t) async {
    await t.pumpWidget(const CurbWatchMaterialApp(title: 'Bronx CurbWatch', home: Text('hi')));
    final app = t.widget<MaterialApp>(find.byType(MaterialApp));
    expect(app.title, 'Bronx CurbWatch');
    expect(app.locale, const Locale('en', 'US'));
    expect(app.supportedLocales, [
      const Locale('en', 'US'),
      const Locale('es'),
      const Locale('zh'),
      Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
      const Locale('fr'),
      const Locale('ru'),
      const Locale('ko'),
    ]);
    expect(CurbLocales.shippedTags, {'en', 'es', 'zh-Hans', 'zh-Hant', 'fr', 'ru', 'ko'});
    expect(app.debugShowCheckedModeBanner, isFalse);
    expect(app.theme!.brightness, Brightness.dark);
    expect(app.theme!.useMaterial3, isTrue);
  });

  testWidgets('web preview and phone app share the same shell configuration', (t) async {
    await t.pumpWidget(const CurbWatchMaterialApp(title: 'Bronx CurbWatch (web preview)', home: SizedBox()));
    final web = t.widget<MaterialApp>(find.byType(MaterialApp));
    await t.pumpWidget(const CurbWatchMaterialApp(title: 'Bronx CurbWatch', home: SizedBox()));
    final phone = t.widget<MaterialApp>(find.byType(MaterialApp));
    expect(web.locale, phone.locale);
    expect(web.supportedLocales, phone.supportedLocales);
    expect(web.theme!.colorScheme, phone.theme!.colorScheme);
  });

  testWidgets('BootGate: spinner, then the built value', (t) async {
    final c = Completer<int>();
    await t.pumpWidget(MaterialApp(home: BootGate<int>(future: c.future, builder: (v) => Text('ready $v'))));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    c.complete(7);
    await t.pump();
    expect(find.text('ready 7'), findsOneWidget);
  });

  testWidgets('BootGate: a failed start shows the calm error screen with the message', (t) async {
    final c = Completer<int>();
    await t.pumpWidget(MaterialApp(home: BootGate<int>(future: c.future, builder: (v) => Text('ready $v'))));
    c.completeError(StateError('db locked'));
    await t.pump();
    expect(find.text('CurbWatch could not start'), findsOneWidget);
    expect(find.textContaining('db locked'), findsOneWidget);
  });
}
