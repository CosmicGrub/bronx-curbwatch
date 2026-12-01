// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../core/l10n/curb_l10n.dart';
import '../../core/l10n/curb_locales.dart';
import '../../core/session/session_controller.dart';

/// Language choice for the app, its alerts and (where the phone has a voice) the spoken readout.
///
/// English is the default and the official wording. Every other language is a machine translation made by an AI model and has
/// not been reviewed by a person: the picker says so, shows a badge per language, and repeats the note in English.
class LanguagePicker extends StatelessWidget {
  const LanguagePicker({super.key, required this.controller});
  final SessionController controller;

  static String badgeText(CurbLocale l) => switch (l.badge) {
        LangBadge.original => CurbL10n.t.badgeOriginal,
        LangBadge.dictionaryChecked => CurbL10n.t.badgeDictionaryChecked,
        LangBadge.preview => CurbL10n.t.badgePreview,
      };

  /// What is stored for [l]: English is the empty default.
  static String valueFor(CurbLocale l) => l.tag == 'en' ? '' : l.tag;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: controller.settings,
        builder: (context, _) {
          final current = controller.settings.value.langOverride;
          final choices = <CurbLocale>[CurbLocales.en, ...CurbLocales.pickable];
          Widget tile(String value, String title, String? subtitle, {Key? key}) => RadioListTile<String>(
                key: key,
                contentPadding: EdgeInsets.zero,
                value: value,
                groupValue: current,
                title: Text(title),
                subtitle: subtitle == null ? null : Text(subtitle),
                onChanged: (v) => controller.settings.update((s) => s.copyWith(langOverride: v ?? '')),
              );
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(CurbL10n.t.languageTitle, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(CurbL10n.t.languageDescription),
            const SizedBox(height: 8),
            for (final l in choices)
              tile(valueFor(l), l.nativeName, l.tag == 'en' ? null : '${l.englishName} · ${badgeText(l)}', key: ValueKey('lang-${l.tag}')),
            tile('device', CurbL10n.t.languageDevice, null, key: const ValueKey('lang-device')),
            const SizedBox(height: 8),
            if (choices.length > 1) ...[
              Text(CurbL10n.t.languagePickerNotice, key: const ValueKey('lang-notice'), style: Theme.of(context).textTheme.bodySmall),
              // The English sentence is always present too, so a reader who cannot read the translation still sees it.
              if (CurbL10n.isTranslated)
                Text(CurbL10n.forTag('en').languagePickerNotice, key: const ValueKey('lang-notice-en'), style: Theme.of(context).textTheme.bodySmall),
            ],
          ]);
        },
      );
}

/// "Machine translation. If it differs from the English, the English is correct." Shown beside safety text, only when a
/// translation is active (English users see no change). The English sentence follows the translated one.
class EnglishGovernsNote extends StatelessWidget {
  const EnglishGovernsNote({super.key});
  @override
  Widget build(BuildContext context) {
    if (!CurbL10n.isTranslated) return const SizedBox.shrink();
    final style = Theme.of(context).textTheme.bodySmall;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(CurbL10n.t.englishGovernsNote, key: const ValueKey('english-governs'), style: style),
        Text(CurbL10n.forTag('en').englishGovernsNote, style: style),
      ]),
    );
  }
}
