// ignore_for_file: deprecated_member_use
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'curb_locales.dart';

/// Flutter has no Material/Widgets/Cupertino strings for Haitian Creole or Yiddish. These delegates load the nearest language instead
/// (French, and Hebrew for the right-to-left direction) so system widgets such as date pickers still work.
Locale frameworkLocaleFor(Locale l) {
  for (final c in CurbLocales.all) {
    if (c.locale == l && c.frameworkLocale != null) return c.frameworkLocale!;
  }
  if (l.languageCode == 'en') return const Locale('en', 'US');
  return l;
}

class FrameworkFallbackDelegate<T> extends LocalizationsDelegate<T> {
  const FrameworkFallbackDelegate(this.inner);
  final LocalizationsDelegate<T> inner;
  @override
  bool isSupported(Locale locale) => inner.isSupported(frameworkLocaleFor(locale));
  @override
  Future<T> load(Locale locale) => inner.load(frameworkLocaleFor(locale));
  @override
  bool shouldReload(covariant FrameworkFallbackDelegate<T> old) => false;
  @override
  Type get type => inner.type;
}

final List<LocalizationsDelegate<dynamic>> frameworkDelegates = [
  FrameworkFallbackDelegate<MaterialLocalizations>(GlobalMaterialLocalizations.delegate),
  FrameworkFallbackDelegate<WidgetsLocalizations>(GlobalWidgetsLocalizations.delegate),
  FrameworkFallbackDelegate<CupertinoLocalizations>(GlobalCupertinoLocalizations.delegate),
];

@visibleForTesting
Locale debugFrameworkLocale(Locale l) => frameworkLocaleFor(l);
