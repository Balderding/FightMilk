import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../domain/body.dart' show dots;
import '../domain/meet_day.dart';
import '../domain/meet_prep.dart';
import '../domain/plates.dart';
import '../domain/program.dart' show maxOnBasis;
import '../domain/units.dart';
import 'app_state.dart';
import 'history_screen.dart' show fmtDate;
import 'meet_screen.dart' show savedMeet;
import 'theme.dart';
import 'widgets.dart';

/// Meet Day mode (wave 3 D1): the warm-up room clock, the nine attempt cards, a big-text view
/// for a handler, and the new maxes afterwards. Opened from Today when a meet is set, or from
/// the meet screen. Everything stays on the phone (kv 'meet_day'); nothing is sent anywhere.
class MeetDayScreen extends StatefulWidget {
  final AppState s;
  /// Tests set the clock; null = now.
  final DateTime Function()? clock;
  const MeetDayScreen({super.key, required this.s, this.clock});
  @override
  State<MeetDayScreen> createState() => _MeetDayScreenState();
}

/// The saved day, or null.
Future<MeetDay?> loadMeetDay(AppState s) async {
  try {
    final v = await s.repo.kvGet('meet_day');
    return v == null ? null : MeetDay.fromJson(jsonDecode(v));
  } catch (_) {
    return null;
  }
}

Future<void> saveMeetDay(AppState s, MeetDay d) => s.repo.kvSet('meet_day', jsonEncode(d.toJson()));

/// "Squat", "Bench", "Deadlift".
String meetLiftName(String id) => switch (id) { 'back_squat' => 'Squat', 'bench_press' => 'Bench', 'deadlift' => 'Deadlift', _ => id };

String _nth(int n) => switch (n) { 1 => 'Opener', 2 => '2nd attempt', _ => '3rd attempt' };

class _MeetDayScreenState extends State<MeetDayScreen> {
  AppState get s => widget.s;
  DateTime get _now => widget.clock?.call() ?? DateTime.now();
  MeetDay? _d;
  DateTime? _meet;
  bool _loaded = false;
  DateTime? _submitBy; // the next attempt must be handed in within a minute of the last one
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _load();
    WakelockPlus.enable().ignore();
    s.addListener(_fromApp);
  }

  /// Wave 3 F3: the AI recorded an attempt, or an AI change was undone: read the day again.
  /// Not while this screen is saving its own change.
  int _saving = 0;
  Future<void> _fromApp() async {
    if (!_loaded || _saving > 0) return;
    final d = await loadMeetDay(s);
    if (!mounted || d == null || _saving > 0 || _d == null) return;
    if (jsonEncode(d.toJson()) != jsonEncode(_d!.toJson())) setState(() => _d = d);
  }

  @override
  void dispose() {
    s.removeListener(_fromApp);
    _tick?.cancel();
    WakelockPlus.disable().ignore();
    super.dispose();
  }

  Future<void> _load() async {
    _meet = await savedMeet(s);
    var d = await loadMeetDay(s);
    if (d == null || d.attempts.isEmpty) {
      final max = <String, double>{};
      for (final id in meetLifts) {
        final m = await s.guessMax(id, basis: '1rm');
        if (m != null && m > 0) max[id] = m;
      }
      d = MeetDay.fresh(max);
    }
    if (mounted) {
      setState(() {
        _d = d;
        _loaded = true;
      });
    }
  }

  Future<void> _set(MeetDay d) async {
    setState(() => _d = d);
    _saving++;
    try {
      await saveMeetDay(s, d);
    } finally {
      _saving--;
    }
  }

  String _kg(double kg) => s.unit == Unit.lb ? '${fmtNum(kg)} kg (${fmtWeight(kg, Unit.lb)} lb)' : '${fmtNum(kg)} kg';

  /// Plates per side for [kg] on the lift's bar, from your gym's plates and bar.
  String _plates(String lift, double kg) {
    final e = s.lib.byId(lift);
    if (e == null) return '';
    final pl = s.platesOn(e, kg);
    if (pl == null) return '';
    return pl.$1.isEmpty ? 'the bar' : 'per side ${platesText(pl.$1)}';
  }

  double _round(String lift, double kg) {
    final e = s.lib.byId(lift);
    final pl = e == null ? null : s.platesOn(e, kg);
    return pl?.$2 ?? meetRound(kg);
  }

  Future<void> _record(MeetAttempt a, AttemptResult? r) async {
    await _set(_d!.record(a.lift, a.n, r));
    if (r != null && _d!.next != null) {
      _submitBy = _now.add(const Duration(minutes: 1));
      _tick?.cancel();
      _tick = Timer.periodic(const Duration(seconds: 1), (t) {
        if (!mounted || _submitBy == null || _now.isAfter(_submitBy!)) t.cancel();
        if (mounted) setState(() {});
      });
    }
  }

  Future<void> _pickStart(String lift) async {
    final m = _d!.start[lift] ?? 600;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay(hour: m ~/ 60, minute: m % 60), helpText: '${meetLiftName(lift)}: when the flight starts');
    if (t == null) return;
    await _set(_d!.copyWith(start: {..._d!.start, lift: t.hour * 60 + t.minute}));
  }

  Future<void> _useMaxes(Map<String, double> nm) async {
    final basis = s.plan?.program?.basis ?? 'tm90';
    for (final e in nm.entries) {
      await s.setTm(e.key, meetRound(maxOnBasis(e.value, basis)));
    }
    if (mounted) toast(context, 'New training maxes are in. Your next program weeks use them.');
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    return Scaffold(
      appBar: AppBar(title: const Text('Meet day'), actions: [
        if (d != null && d.next != null)
          IconButton(
            key: const Key('handlerView'),
            tooltip: 'Big text for your handler',
            icon: const Icon(Icons.fullscreen),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => _HandlerView(state: this))),
          ),
      ]),
      body: SafeArea(
        child: !_loaded || d == null
            ? const Center(child: CircularProgressIndicator())
            : ListView(padding: const EdgeInsets.fromLTRB(14, 8, 14, 32), children: [
                Dim('${_meet == null ? 'No meet date set.' : 'Meet: ${fmtDate(_meet!)}.'} Times are estimates (about a minute per attempt): shift them when the day runs late or early. Weights in kg, as meets load them. Nothing leaves the phone.', size: 12),
                if (d.max.isEmpty)
                  const Padding(padding: EdgeInsets.only(top: 8), child: Problem(['No max yet for squat, bench or deadlift: log a few heavy sets first, or type your attempts below.'])),
                const SizedBox(height: 8),
                _flight(d),
                const SizedBox(height: 8),
                if (d.next != null) _nextCard(d, d.next!),
                for (final l in meetLifts)
                  if (d.attempt(l, 1) != null) ...[
                    const SizedBox(height: 14),
                    Text(meetLiftName(l), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                    _warmups(d, l),
                    for (var n = 1; n <= 3; n++) _attemptCard(d, d.attempt(l, n)!),
                  ],
                const SizedBox(height: 14),
                _after(d),
              ]),
      ),
    );
  }

  Widget _flight(MeetDay d) => Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Your flight', style: TextStyle(fontWeight: FontWeight.w700)),
            Row(children: [
              const Expanded(child: Text('Lifters in the flight')),
              IconButton(tooltip: 'Fewer', onPressed: d.lifters > 1 ? () => _set(d.copyWith(lifters: d.lifters - 1)) : null, icon: const Icon(Icons.remove)),
              Text('${d.lifters}', key: const Key('meetLifters')),
              IconButton(tooltip: 'More', onPressed: () => _set(d.copyWith(lifters: d.lifters + 1)), icon: const Icon(Icons.add)),
            ]),
            Row(children: [
              const Expanded(child: Text('Your place in the first round')),
              IconButton(tooltip: 'Earlier', onPressed: d.place > 1 ? () => _set(d.copyWith(place: d.place - 1)) : null, icon: const Icon(Icons.remove)),
              Text('${d.place}'),
              IconButton(tooltip: 'Later', onPressed: d.place < d.lifters ? () => _set(d.copyWith(place: d.place + 1)) : null, icon: const Icon(Icons.add)),
            ]),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final l in meetLifts)
                OutlinedButton(
                  key: Key('flightStart-$l'),
                  onPressed: () => _pickStart(l),
                  child: Text('${meetLiftName(l)} flight ${hhmm(d.flightStart(l, _now))}'),
                ),
            ]),
            const SizedBox(height: 6),
            Text(d.shift == 0 ? 'On time' : (d.shift > 0 ? 'Running ${d.shift} min late' : 'Running ${-d.shift} min early'), key: const Key('meetShift'), style: TextStyle(color: C.gold)),
            Wrap(spacing: 6, children: [
              for (final m in const [-5, -2, 2, 5, 10])
                ActionChip(key: Key('shift$m'), label: Text(m > 0 ? '+$m min' : '$m min'), onPressed: () => _set(d.copyWith(shift: d.shift + m))),
              if (d.shift != 0) ActionChip(label: const Text('On time'), onPressed: () => _set(d.copyWith(shift: 0))),
            ]),
          ]),
        ),
      );

  Widget _warmups(MeetDay d, String lift) {
    final opener = d.attempt(lift, 1)!.kg;
    final e = s.lib.byId(lift);
    final bar = e == null ? 20.0 : (s.barOf(e) ?? 20.0);
    final at = d.openerAt(lift, _now);
    final rows = warmupSchedule(at, meetWarmups(opener, bar, round: (kg) => _round(lift, kg)));
    return Card(
      key: Key('warmups-$lift'),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Warm-ups (opener about ${hhmm(at)})', style: const TextStyle(fontWeight: FontWeight.w600)),
          for (final r in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(width: 52, child: Text(hhmm(r.at), style: TextStyle(color: C.gold, fontWeight: FontWeight.w700))),
                Expanded(child: Text('${_kg(r.kg)} × ${r.reps}\n${_plates(lift, r.kg)}', style: const TextStyle(height: 1.3))),
              ]),
            ),
          if (rows.isEmpty) const Dim('Set the opener first.', size: 12),
        ]),
      ),
    );
  }

  Widget _nextCard(MeetDay d, MeetAttempt a) {
    final left = _submitBy?.difference(_now);
    return Card(
      key: const Key('meetNext'),
      color: C.navy,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Next: ${meetLiftName(a.lift)}, ${_nth(a.n).toLowerCase()}', style: TextStyle(color: C.dim)),
          Text(_kg(a.kg), style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: C.gold)),
          Text(_plates(a.lift, a.kg)),
          if (left != null && !left.isNegative) Text('Hand in this attempt within ${left.inSeconds} s', key: const Key('submitBy'), style: const TextStyle(fontWeight: FontWeight.w700)),
        ]),
      ),
    );
  }

  Widget _attemptCard(MeetDay d, MeetAttempt a) {
    final at = attemptTime(d.openerAt(a.lift, _now), a.n, d.lifters);
    final done = a.result != null;
    final open = !done && (a.n == 1 || d.attempt(a.lift, a.n - 1)?.result != null);
    return Card(
      key: Key('attempt-${a.lift}-${a.n}'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${_nth(a.n)} · about ${hhmm(at)}', style: TextStyle(color: C.dim, fontSize: 12)),
                Text(_kg(a.kg), style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
              ]),
            ),
            if (!done) ...[
              IconButton(key: Key('minus-${a.lift}-${a.n}'), tooltip: '2.5 kg less', onPressed: () => _set(d.setKg(a.lift, a.n, a.kg - 2.5)), icon: const Icon(Icons.remove)),
              IconButton(key: Key('plus-${a.lift}-${a.n}'), tooltip: '2.5 kg more', onPressed: () => _set(d.setKg(a.lift, a.n, a.kg + 2.5)), icon: const Icon(Icons.add)),
            ] else
              TextButton(onPressed: () => _record(a, null), child: const Text('Change')),
          ]),
          if (done)
            Text(attemptResultLabel[a.result]!, style: TextStyle(color: a.result == AttemptResult.miss ? C.gold : C.green, fontWeight: FontWeight.w600))
          else if (open)
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final r in AttemptResult.values)
                ActionChip(key: Key('res-${a.lift}-${a.n}-${r.name}'), label: Text(attemptResultLabel[r]!), onPressed: () => _record(a, r)),
            ]),
          if (!done && a.n > 1 && d.attempt(a.lift, a.n - 1)?.result != null)
            Dim('Picked from how the ${_nth(a.n - 1).toLowerCase()} went. Change it with − and +.', size: 12),
        ]),
      ),
    );
  }

  Widget _after(MeetDay d) {
    final bests = meetBests(d.attempts);
    final total = meetTotal(d.attempts);
    final bw = s.profile?.bodyKg;
    final sex = s.profile?.sex;
    final nm = <String, double>{
      for (final l in meetLifts)
        if (newMaxAfter(l, d.attempts, d.max[l]) != null) l: newMaxAfter(l, d.attempts, d.max[l])!,
    };
    return Card(
      key: const Key('meetAfter'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('After the meet', style: TextStyle(fontWeight: FontWeight.w700)),
          if (bests.isEmpty) const Dim('Your best lifts, the total and new training maxes show here as attempts are done.', size: 12),
          for (final l in meetLifts)
            if (bests[l] != null) Text('${meetLiftName(l)}: ${_kg(bests[l]!)}'),
          if (total != null) Text('Total ${_kg(total)}${bw != null && sex != null ? ' · DOTS ${dots(total, bw, female: sex == 'f').toStringAsFixed(1)}' : ''}', key: const Key('meetTotal'), style: const TextStyle(fontWeight: FontWeight.w700)),
          if (nm.isNotEmpty) ...[
            const SizedBox(height: 8),
            Dim('New maxes from your best good attempts (a max is never lowered by the meet): ${nm.entries.map((e) => '${meetLiftName(e.key)} ${fmtNum(e.value)}').join(', ')} kg.', size: 12),
            const SizedBox(height: 4),
            FilledButton.icon(key: const Key('useMeetMaxes'), onPressed: () => _useMaxes(nm), icon: const Icon(Icons.check), label: const Text('Use as my training maxes')),
          ],
        ]),
      ),
    );
  }
}

/// Big text to hand the phone to a coach or a friend: the next attempt, its plates, the time,
/// and the minute to hand it in.
class _HandlerView extends StatefulWidget {
  final _MeetDayScreenState state;
  const _HandlerView({required this.state});
  @override
  State<_HandlerView> createState() => _HandlerViewState();
}

class _HandlerViewState extends State<_HandlerView> {
  Timer? _t;
  @override
  void initState() {
    super.initState();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final st = widget.state;
    final d = st._d!;
    final a = d.next;
    final left = st._submitBy?.difference(st._now);
    return Scaffold(
      appBar: AppBar(title: const Text('Handler view')),
      body: SafeArea(
        child: a == null
            ? const Center(child: Text('All attempts done.', style: TextStyle(fontSize: 28)))
            : ListView(padding: const EdgeInsets.all(20), children: [
                Text('${meetLiftName(a.lift)} · ${_nth(a.n)}', style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700)),
                Text('${fmtNum(a.kg)} kg', key: const Key('handlerKg'), style: TextStyle(fontSize: 72, fontWeight: FontWeight.w900, color: C.gold)),
                Text(st._plates(a.lift, a.kg), style: const TextStyle(fontSize: 26)),
                const SizedBox(height: 12),
                Text('About ${hhmm(attemptTime(d.openerAt(a.lift, st._now), a.n, d.lifters))}', style: const TextStyle(fontSize: 26)),
                if (left != null && !left.isNegative) Text('Hand it in: ${left.inSeconds} s left', style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w800)),
                const SizedBox(height: 20),
                Wrap(spacing: 10, runSpacing: 10, children: [
                  for (final r in AttemptResult.values)
                    FilledButton(
                      key: Key('handler-${r.name}'),
                      style: FilledButton.styleFrom(minimumSize: const Size(140, 64), textStyle: const TextStyle(fontSize: 20)),
                      onPressed: () async {
                        await st._record(a, r);
                        if (mounted) setState(() {});
                      },
                      child: Text(attemptResultLabel[r]!),
                    ),
                ]),
              ]),
      ),
    );
  }
}

/// One-tap entry from Today when a meet is set (from a week before it to the day after it the
/// card says "Meet day"; earlier it shows the days to go).
class MeetDayCard extends StatefulWidget {
  final AppState s;
  const MeetDayCard({super.key, required this.s});
  @override
  State<MeetDayCard> createState() => _MeetDayCardState();
}

class _MeetDayCardState extends State<MeetDayCard> {
  late final Future<DateTime?> _meet = savedMeet(widget.s);
  @override
  Widget build(BuildContext context) => FutureBuilder<DateTime?>(
        future: _meet,
        builder: (c, snap) {
          final m = snap.data;
          if (m == null) return const SizedBox.shrink();
          final now = DateTime.now();
          final days = DateTime(m.year, m.month, m.day).difference(DateTime(now.year, now.month, now.day)).inDays;
          if (days < -1) return const SizedBox.shrink();
          return Card(
            key: const Key('meetDayCard'),
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: ListTile(
              leading: Icon(Icons.flag_outlined, color: C.gold),
              title: Text(days <= 0 ? (days == 0 ? 'Meet day: open Meet Day mode' : 'Meet done: your results and new maxes') : 'Meet Day mode'),
              subtitle: const Dim('Warm-up times, plates, attempts, handler view', size: 12),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => MeetDayScreen(s: widget.s))),
            ),
          );
        },
      );
}
