// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

/// Title row used by every setting: title, plain-language description, and a Reset button (48 dp).
class SettingFrame extends StatelessWidget {
  const SettingFrame({super.key, required this.title, required this.description, required this.child, this.isDefault = true, this.onReset});
  final String title;
  final String description;
  final Widget child;
  final bool isDefault;
  final VoidCallback? onReset;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Semantics(header: false, child: Text(title, style: t.titleSmall))),
          if (onReset != null)
            IconButton(
              tooltip: 'Reset $title to default',
              onPressed: isDefault ? null : onReset,
              icon: const Icon(Icons.restart_alt),
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            ),
        ]),
        Text(description, style: t.bodySmall),
        const SizedBox(height: 6),
        child,
      ]),
    );
  }
}

class SwitchSetting extends StatelessWidget {
  const SwitchSetting({super.key, required this.title, required this.description, required this.value, required this.onChanged, required this.defaultValue, this.onReset});
  final String title, description;
  final bool value, defaultValue;
  final ValueChanged<bool>? onChanged;
  final VoidCallback? onReset;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(title),
          subtitle: Text(description),
          value: value,
          onChanged: onChanged,
        ),
        if (onReset != null && value != defaultValue)
          Align(alignment: AlignmentDirectional.centerEnd, child: TextButton.icon(onPressed: onReset, icon: const Icon(Icons.restart_alt), label: const Text('Reset'), style: TextButton.styleFrom(minimumSize: const Size(48, 48)))),
      ]);
}

class ChoiceSetting<T> extends StatelessWidget {
  const ChoiceSetting({super.key, required this.title, required this.description, required this.options, required this.value, required this.defaultValue, required this.onChanged, this.onReset});
  final String title, description;
  final List<(T, String)> options;
  final T value, defaultValue;
  final ValueChanged<T> onChanged;
  final VoidCallback? onReset;

  @override
  Widget build(BuildContext context) => SettingFrame(
        title: title,
        description: description,
        isDefault: value == defaultValue,
        onReset: onReset ?? () => onChanged(defaultValue),
        child: Wrap(spacing: 8, runSpacing: 4, children: [
          for (final o in options)
            Semantics(
              selected: o.$1 == value,
              child: ChoiceChip(label: Text(o.$2), selected: o.$1 == value, onSelected: (_) => onChanged(o.$1)),
            ),
        ]),
      );
}

class SliderSetting extends StatelessWidget {
  const SliderSetting({super.key, required this.title, required this.description, required this.value, required this.min, required this.max, required this.divisions, required this.format, required this.onChanged, required this.isDefault, required this.onReset});
  final String title, description;
  final double value, min, max;
  final int divisions;
  final String Function(double) format;
  final ValueChanged<double> onChanged;
  final bool isDefault;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) => SettingFrame(
        title: title,
        description: description,
        isDefault: isDefault,
        onReset: onReset,
        child: Row(children: [
          Expanded(
            child: Slider(
              value: value.clamp(min, max).toDouble(),
              min: min,
              max: max,
              divisions: divisions,
              label: format(value),
              semanticFormatterCallback: format,
              onChanged: onChanged,
            ),
          ),
          ConstrainedBox(constraints: const BoxConstraints(minWidth: 56), child: Text(format(value), textAlign: TextAlign.end)),
        ]),
      );
}

/// Section header shown above a category's settings (with the per-section Reset).
class SectionHeader extends StatelessWidget {
  const SectionHeader({super.key, required this.icon, required this.title, this.onReset});
  final IconData icon;
  final String title;
  final VoidCallback? onReset;

  @override
  Widget build(BuildContext context) => Row(children: [
        ExcludeSemantics(child: Icon(icon)),
        const SizedBox(width: 12),
        Expanded(child: Semantics(header: true, child: Text(title, style: Theme.of(context).textTheme.titleMedium))),
        if (onReset != null) TextButton(onPressed: onReset, style: TextButton.styleFrom(minimumSize: const Size(48, 48)), child: const Text('Reset section')),
      ]);
}

Future<bool> confirmDialog(BuildContext context, {required String title, required String body, required String action}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: SingleChildScrollView(child: Text(body)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(action)),
      ],
    ),
  );
  return r == true;
}
