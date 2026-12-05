import 'dart:convert';

import 'package:flutter/material.dart';

import '../domain/meet_prep.dart';
import '../domain/units.dart';
import 'app_state.dart';
import 'history_screen.dart' show fmtDate;
import 'meet_day_screen.dart';
import 'programs_screen.dart' show startProgramSheet;
import 'theme.dart';
import 'widgets.dart';

/// Plan → Programs → Count back from a meet date (wave 2 B13). Opt-in: nothing changes until
/// Start. Pick the day of the meet; the app lays out the weeks left (strength, peak, taper, meet
/// week) as a program and, once it runs, shows the weeks to go and attempt picks for each lift.
/// The date is kept in kv 'meet' ({"date": ms}).
class MeetScreen extends StatefulWidget {
  final AppState s;
  const MeetScreen({super.key, required this.s});
  @override
  State<MeetScreen> createState() => _MeetScreenState();
}

/// The saved meet day, or null.
Future<DateTime?> savedMeet(AppState s) async {
  try {
    final v = await s.repo.kvGet('meet');
    final ms = v == null ? null : (jsonDecode(v) as Map)['date'] as int?;
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  } catch (_) {
    return null; // a broken row is the same as none
  }
}

Future<void> saveMeet(AppState s, DateTime d) => s.repo.kvSet('meet', jsonEncode({'date': DateTime(d.year, d.month, d.day).millisecondsSinceEpoch}));

class _MeetScreenState extends State<MeetScreen> {
  AppState get s => widget.s;
  DateTime? _date;
  DateTime? _saved;
  Map<String, double?> _max = {};
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    _saved = await savedMeet(s);
    _date ??= _saved;
    _max = {for (final id in meetLifts) id: await s.guessMax(id, basis: '1rm')};
    if (mounted) setState(() => _loaded = true);
  }

  bool get _running => s.plan?.program?.id == 'meet_prep';

  Future<void> _pick() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _date ?? now.add(const Duration(days: 7 * 10)),
      firstDate: now,
      lastDate: now.add(const Duration(days: 7 * 52)),
      helpText: 'The day of the meet',
    );
    if (d != null) setState(() => _date = d);
  }

  Future<void> _start() async {
    final d = _date!;
    await startProgramSheet(context, s, meetTemplate(weeksToMeet(DateTime.now(), d)), onStarted: () => saveMeet(s, d));
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final weeks = _date == null ? null : weeksToMeet(now, _date!);
    final phases = weeks == null ? const <String>[] : meetPhases(weeks);
    return Scaffold(
      appBar: AppBar(title: const Text('Count back from a meet')),
      body: SafeArea(
        child: !_loaded
            ? const Center(child: CircularProgressIndicator())
            : ListView(padding: const EdgeInsets.fromLTRB(14, 8, 14, 24), children: [
                const Dim('Pick the day of your meet (or test day). The app lays out the weeks left: strength first, then heavy singles to peak, a lighter taper week, and an easy meet week. Your current plan is kept under Saved plans.', size: 13),
                const SizedBox(height: 10),
                if (_running && _saved != null) _status(now),
                if (_saved != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: FilledButton.tonalIcon(
                      key: const Key('meetDayOpen'),
                      onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => MeetDayScreen(s: s))),
                      icon: const Icon(Icons.flag_outlined),
                      label: const Text('Meet Day mode: warm-up times, attempts, handler view'),
                    ),
                  ),
                OutlinedButton.icon(
                  key: const Key('meetDate'),
                  onPressed: _pick,
                  icon: const Icon(Icons.event),
                  label: Text(_date == null ? 'Pick the meet day' : 'Meet: ${fmtDate(_date!)} · ${weeks == 1 ? 'this week' : 'a $weeks-week program (the meet week counts)'}'),
                ),
                if (weeks != null && weeks < meetMinWeeks)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(weeks <= 1 ? 'This week: too close for a peak. The program is only the meet week (light openers); use the attempt picks below.' : 'Under 3 weeks away: too close for a full peak. The program is only the taper and the meet week; keep the weights you know, and use the attempt picks below.', style: TextStyle(color: C.gold, fontSize: 13)),
                  ),
                if (weeks != null && weeks > meetMaxWeeks)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text('More than 16 weeks away: train as usual for now and come back about 16 weeks before.', style: TextStyle(color: C.gold, fontSize: 13)),
                  ),
                if (phases.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  const Text('Your weeks', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                  for (final ph in ['strength', 'peak', 'taper', 'meet'])
                    if (phases.contains(ph))
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: CircleAvatar(radius: 14, backgroundColor: C.card2, child: Text('${phases.where((x) => x == ph).length}', style: const TextStyle(fontSize: 13))),
                        title: Text(meetPhaseLabel[ph]!),
                      ),
                  const SizedBox(height: 6),
                  FilledButton.icon(
                    key: const Key('meetStart'),
                    onPressed: s.profile == null || weeks! > meetMaxWeeks ? null : _start,
                    icon: const Icon(Icons.play_arrow),
                    label: Text(_running ? 'Start again for this date' : 'Set up the meet program'),
                  ),
                ],
                const SizedBox(height: 16),
                const Text('Attempt picks', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
                const Dim('From your 1-rep max (the program’s, or worked out from your sets of the last 90 days). Opener: a weight you could triple on a bad day; second: near your best; third: just over it. Rounded to the 2.5 kg a meet loads.', size: 12),
                const SizedBox(height: 4),
                for (final id in meetLifts)
                  ListTile(
                    key: Key('attempts-$id'),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(s.lib.byId(id)?.name ?? id),
                    subtitle: Text(_max[id] == null ? 'No max yet: log a few heavy sets, or start the program and type it.' : '${attemptsText(_max[id]!, s.unit)}  (max ${fmtWeight(_max[id]!, s.unit)})'),
                  ),
              ]),
      ),
    );
  }

  Widget _status(DateTime now) {
    final w = weeksToMeet(now, _saved!);
    final days = DateTime(_saved!.year, _saved!.month, _saved!.day).difference(DateTime(now.year, now.month, now.day)).inDays;
    return Card(
      key: const Key('meetStatus'),
      child: ListTile(
        leading: Icon(Icons.flag_outlined, color: C.gold),
        title: Text(days < 0 ? 'Your meet was on ${fmtDate(_saved!)}' : (days == 0 ? 'Meet day: good luck!' : 'Meet in $days days ($w ${w == 1 ? 'week' : 'weeks'})')),
        subtitle: Dim(
            days < 0
                ? 'Pick your next program under Programs. The meet program would start over.'
                : 'Week ${s.programWeek.$1} of ${s.plan?.weeksPerCycle ?? '?'} in the program. Missed days push the weeks later: skip a day in Plan to catch up.',
            size: 12),
      ),
    );
  }
}
