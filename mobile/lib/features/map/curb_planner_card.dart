// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import '../../core/diagnostics/crash_log.dart';

import '../../core/engine/rule_evaluator.dart';
import '../../core/engine/stay_planner.dart';
import '../../core/settings/display_format.dart';
import '../../core/theme/app_theme.dart';

/// "Park until…" and "Next 7 days" for one curb. Both call back into the session so they use the same evaluator as the map.
/// Colours are the app's muted verdict colours, and every stretch also has words, so colour is never the only signal.
class CurbPlannerCard extends StatefulWidget {
  const CurbPlannerCard({super.key, required this.stayVerdict, required this.loadStrip, required this.nowWall});

  /// Verdict for staying this many real hours from now.
  final Future<CurbVerdict> Function(Duration stay) stayVerdict;
  final Future<List<StripDay>> Function() loadStrip;
  final DateTime Function() nowWall;

  @override
  State<CurbPlannerCard> createState() => _CurbPlannerCardState();
}

class _CurbPlannerCardState extends State<CurbPlannerCard> {
  DateTime? _until;
  CurbVerdict? _result;
  bool _busy = false;
  int _seq = 0;
  bool _failed = false;
  List<StripDay>? _strip;
  bool _stripFailed = false;

  static const _presetLabels = {'tonight8am': 'Until 8 am', 'tomorrow6pm': 'Tomorrow 6 pm', 'dayAfter8am': 'Day after, 8 am'};

  Future<void> _pick(DateTime until) async {
    final stay = StayPlanner.stayUntil(widget.nowWall(), until);
    if (stay == null) return;
    final mine = ++_seq; // a slower earlier answer must not overwrite a later choice
    setState(() {
      _until = until;
      _busy = true;
      _failed = false;
    });
    try {
      final v = await widget.stayVerdict(stay);
      if (!mounted || mine != _seq) return;
      setState(() {
        _result = v;
        _busy = false;
      });
    } on Object catch (e, st) {
      CrashLog.recordError('planner: park until', e, st);
      if (!mounted || mine != _seq) return;
      setState(() {
        _result = null;
        _busy = false;
        _failed = true;
      });
    }
  }

  Future<void> _custom() async {
    final now = widget.nowWall();
    final d = await showDatePicker(
        context: context,
        initialDate: DateTime(now.year, now.month, now.day),
        firstDate: DateTime(now.year, now.month, now.day),
        lastDate: DateTime(now.year, now.month, now.day).add(const Duration(days: 7)));
    if (d == null || !mounted) return;
    final t = await showTimePicker(context: context, initialTime: const TimeOfDay(hour: 18, minute: 0));
    if (t == null) return;
    await _pick(DateTime.utc(d.year, d.month, d.day, t.hour, t.minute));
  }

  Future<void> _loadStrip() async {
    if (_strip != null) return;
    try {
      final s = await widget.loadStrip();
      if (mounted) setState(() => _strip = s);
    } on Object catch (e, st) {
      CrashLog.recordError('planner: week strip', e, st);
      if (mounted) setState(() => _stripFailed = true);
    }
  }

  String _verdictLine(CurbVerdict v) {
    final until = _until == null ? '' : ' until ${DisplayFormat.clock(_until!)}';
    if (v.verdict == Verdict.allowed && v.uncertainty != null) return 'Not sure about this curb$until. The app has incomplete sign data here, so read the signs.';
    return switch (v.verdict) {
      Verdict.allowed => 'You can stay$until.',
      Verdict.restricted => 'Heads up if you stay$until: ${v.governing?.title ?? 'see the rules above'}.',
      Verdict.forbidden => 'Not$until: ${v.governing?.title ?? 'see the rules above'}.',
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final now = widget.nowWall();
    return Card(
      margin: const EdgeInsets.only(top: 10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Park until', style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 4, children: [
            for (final p in StayPlanner.presets(now))
              ChoiceChip(
                key: ValueKey('until-${p.key}'),
                label: Text(_presetLabels[p.key] ?? p.key),
                selected: _until == p.at,
                onSelected: (_) => _pick(p.at),
              ),
            ActionChip(key: const ValueKey('until-custom'), avatar: const Icon(Icons.schedule, size: 16), label: const Text('Pick a time'), onPressed: _custom),
          ]),
          if (_busy) const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator()),
          if (_failed) Padding(padding: const EdgeInsets.only(top: 8), child: Text('Could not check that time. Try again.', style: theme.textTheme.bodySmall)),
          if (_result != null && !_busy)
            Padding(
              key: const ValueKey('until-result'),
              padding: const EdgeInsets.only(top: 8),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(CurbColors.iconForVerdict(_result!.verdict), size: 18, color: CurbColors.forVerdict(_result!.verdict)),
                const SizedBox(width: 8),
                Expanded(child: Text(_verdictLine(_result!), style: theme.textTheme.bodyMedium)),
              ]),
            ),
          const Divider(height: 20),
          Theme(
            data: theme.copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              key: const ValueKey('week-strip-tile'),
              tilePadding: EdgeInsets.zero,
              childrenPadding: EdgeInsets.zero,
              title: Text('Next 7 days on this curb', style: theme.textTheme.titleSmall),
              onExpansionChanged: (open) {
                if (open) _loadStrip();
              },
              children: [
                if (_stripFailed)
                  Text('Could not build the week view.', style: theme.textTheme.bodySmall)
                else if (_strip == null)
                  const Padding(padding: EdgeInsets.all(8), child: LinearProgressIndicator())
                else ...[
                  for (final d in _strip!) _DayRow(day: d),
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                        'Each hour is checked as if you parked at the start of it for an hour. Weather alerts carry forward 24 hours, then are not predicted; holidays are.',
                        style: theme.textTheme.bodySmall),
                  ),
                ],
              ],
            ),
          ),
        ]),
      ),
    );
  }
}

class _DayRow extends StatelessWidget {
  const _DayRow({required this.day});
  final StripDay day;

  static const _names = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

  Color _color(StripState s) => switch (s) {
        StripState.ok => CurbColors.allowed,
        StripState.unknown => CurbColors.restricted,
        StripState.caution => CurbColors.restricted,
        StripState.blocked => CurbColors.forbidden,
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = WeekStrip.describeDay(day);
    return Semantics(
      label: '${_names[day.date.weekday - 1]} ${day.date.day}: $text',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          SizedBox(width: 56, child: Text('${_names[day.date.weekday - 1]} ${day.date.day}', style: theme.textTheme.bodySmall)),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: SizedBox(
                height: 10,
                child: Row(children: [
                  for (final r in day.runs)
                    Expanded(
                      flex: ((r.endHour - r.startHour) * 10).round(),
                      child: ColoredBox(color: _color(r.state).withOpacity(r.state == StripState.ok ? 0.35 : (r.state == StripState.unknown ? 0.4 : 0.7))),
                    ),
                ]),
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(width: 118, child: Text(text, style: theme.textTheme.bodySmall, maxLines: 2, overflow: TextOverflow.ellipsis)),
        ]),
      ),
    );
  }
}
