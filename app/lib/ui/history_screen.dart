import 'package:flutter/material.dart';

import '../data/repo.dart';
import '../domain/cardio.dart' show cardioSetText;
import '../domain/exercise.dart';
import '../domain/units.dart';
import 'app_state.dart';
import 'cardio_ui.dart';
import 'log_screen.dart';
import 'reports_screen.dart';
import 'theme.dart';
import 'widgets.dart';
import '../data/export.dart' show workoutText;
import '../services/handoff.dart';
import 'share_card.dart';
import '../data/past_workouts.dart';
import 'past_workout_ui.dart';

String fmtDate(DateTime d) {
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  const w = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  return '${w[d.weekday - 1]} ${m[d.month - 1]} ${d.day}';
}

/// Weight moved: dumbbell/kettlebell weights count twice (one in each hand).
double volumeOf(SetLog s, Exercise? e) => s.kg * s.reps * ((e?.equipment == Equipment.dumbbell || e?.equipment == Equipment.kettlebell) ? 2 : 1);

class HistoryScreen extends StatefulWidget {
  final AppState s;
  const HistoryScreen({super.key, required this.s});
  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  String q = '';
  Map<String, int> _paused = const {}; // paused time per workout (A3), left out of its length

  /// A3: a workout done without the phone, then its sets on its own page.
  Future<void> _addPast() async {
    final ses = await logPastWorkout(context, widget.s);
    if (ses == null || !mounted) return;
    await Navigator.push(context, MaterialPageRoute(builder: (_) => SessionDetail(s: widget.s, session: ses)));
    if (mounted) setState(() {});
  }

  bool _match((Session, List<SetLog>) x) {
    if (q.trim().isEmpty) return true;
    final t = q.trim().toLowerCase();
    final (ses, sets) = x;
    return ses.day.name.toLowerCase().contains(t) ||
        ses.note.toLowerCase().contains(t) ||
        fmtDate(ses.started).toLowerCase().contains(t) ||
        sets.any((y) => (widget.s.lib.byId(y.exerciseId)?.name.toLowerCase().contains(t) ?? false) || y.note.toLowerCase().contains(t));
  }

  static const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    return SafeArea(
      child: FutureBuilder<List<(Session, List<SetLog>)>>(
        future: () async {
          final h = await s.repo.history(limit: 100000);
          _paused = await s.repo.pausedMsAll();
          return [for (final x in h) (x, await s.repo.setsFor(x.id))];
        }(),
        builder: (c, snap) {
          final all = snap.data;
          if (all == null) return const Center(child: CircularProgressIndicator());
          if (all.isEmpty) {
            return Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Dim('No workouts yet. Finished workouts show up here.', size: 15),
              const SizedBox(height: 8),
              TextButton.icon(key: const Key('addPastWorkout'), onPressed: _addPast, icon: const Icon(Icons.history), label: const Text('Add a past workout')),
            ]));
          }
          final l = all.where(_match).toList();
          final rows = <Widget>[];
          String? month;
          for (final (ses, sets) in l) {
            final m = '${_months[ses.started.month - 1]} ${ses.started.year}';
            if (m != month) {
              month = m;
              final n = l.where((x) => x.$1.started.year == ses.started.year && x.$1.started.month == ses.started.month).length;
              rows.add(Padding(padding: const EdgeInsets.fromLTRB(4, 12, 4, 4), child: Text('$m · $n workout${n == 1 ? '' : 's'}', style: TextStyle(color: C.teal, fontWeight: FontWeight.w600))));
            }
            rows.add(_card(ses, sets));
          }
          return ListView(padding: const EdgeInsets.fromLTRB(14, 12, 14, 24), children: [
            Row(children: [
              const Expanded(child: Text('History', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700))),
              TextButton.icon(onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => CalendarScreen(s: s))), icon: const Icon(Icons.calendar_month_outlined, size: 18), label: const Text('Calendar')),
              if (!s.settings.simple) TextButton.icon(onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ReportsScreen(s: s))), icon: const Icon(Icons.insights_outlined, size: 18), label: const Text('Reports')),
            ]),
            const SizedBox(height: 8),
            TextField(
              enableIMEPersonalizedLearning: !keyboardHidden,
              decoration: const InputDecoration(hintText: 'Search: exercise, day, note, date', prefixIcon: Icon(Icons.search)),
              onChanged: (v) => setState(() => q = v),
            ),
            if (l.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Center(child: Dim('Nothing matches.'))),
            ...rows,
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: TextButton.icon(key: const Key('addPastWorkout'), onPressed: _addPast, icon: const Icon(Icons.history), label: const Text('Add a past workout')),
            ),
          ]);
        },
      ),
    );
  }

  Widget _card(Session ses, List<SetLog> sets) {
    final s = widget.s;
    return Card(
                child: ListTile(
                  title: Text('${fmtDate(ses.started)} · ${ses.day.name}', style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Dim('${sets.length} sets · ${fmtNum(toUnit(sets.fold<double>(0, (a, x) => a + volumeOf(x, s.lib.byId(x.exerciseId))), s.unit))} ${unitLabel(s.unit)} lifted'
                      '${ses.finished != null ? ' · ${lengthText(ses.started, ses.finished, _paused[ses.id] ?? 0)}' : ''}'),
                  onTap: () async {
                    await Navigator.push(context, MaterialPageRoute(builder: (_) => SessionDetail(s: s, session: ses)));
                    setState(() {});
                  },
                ),
              );
  }
}

class SessionDetail extends StatefulWidget {
  final AppState s;
  final Session session;
  const SessionDetail({super.key, required this.s, required this.session});
  @override
  State<SessionDetail> createState() => _SessionDetailState();
}

class _SessionDetailState extends State<SessionDetail> {
  AppState get s => widget.s;
  Future<Set<String>>? _medals;
  late Session _ses = widget.session; // the date and times can change here (A3)

  /// A3: a new date, start and end; the lifts are worked out again in the new order.
  Future<void> _times() async {
    final ses = _ses;
    final t = await pickWorkoutTimes(context, title: 'Date and time', start: ses.started, end: ses.finished ?? ses.started);
    if (t == null) return;
    final n = await s.repo.setSessionTimes(ses.id, t.$1, t.$2);
    await s.historyChanged({for (final x in await s.repo.setsFor(ses.id)) x.exerciseId});
    if (mounted && n != null) setState(() => _ses = n);
  }

  Future<void> _addSet() async {
    if (await addSetToPast(context, s, _ses) && mounted) setState(() => _medals = null);
  }

  Future<void> _edit(SetLog x) async {
    final e = s.lib.byId(x.exerciseId);
    if (e != null && e.cardio) {
      // C17: minutes, distance and level instead of weight and reps
      final r = await editCardioSet(context, s, x, e, canDelete: true);
      if (r == 'delete') {
        await s.repo.deleteSet(x.id);
        await s.historyChanged([x.exerciseId]);
      }
      if (mounted) setState(() => _medals = null);
      return;
    }
    final step = e == null ? 2.5 : stepOfEx(e, s.unit); // A4: the lift's own step and unit
    final u = e == null ? s.unit : s.unitFor(e.id);
    var k = x.kg, r = x.reps;
    final res = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: C.card,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(e?.name ?? x.exerciseId, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
              const SizedBox(height: 12),
              BigStepper(value: fmtWeight(k, u), unit: unitLabel(u), onMinus: () => set(() => k = (k - step).clamp(0, 2000)), onPlus: () => set(() => k += step)),
              const SizedBox(height: 8),
              BigStepper(value: '$r', unit: 'reps', onMinus: () => set(() => r = (r - 1).clamp(0, 500)), onPlus: () => set(() => r++)),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(child: OutlinedButton(onPressed: () => Navigator.pop(c, 'delete'), child: const Text('Delete set'))),
                const SizedBox(width: 10),
                Expanded(child: FilledButton(onPressed: () => Navigator.pop(c, 'save'), child: const Text('Save'))),
              ]),
            ]),
          ),
        ),
      ),
    );
    if (res == 'save') await s.repo.updateSet(x.id, k, r);
    if (res == 'delete') await s.repo.deleteSet(x.id);
    if (res != null) await s.historyChanged([x.exerciseId]);
    if (mounted) setState(() => _medals = null); // an edit can make or break a record
  }

  Future<String> _text(Session ses) async =>
      workoutText(ses.day.name, ses.started, ses.finished, await s.repo.setsFor(ses.id), s.lib, s.unit, note: ses.note, pausedMs: (await s.repo.pauseOf(ses.id)).ms);

  Future<void> _again(Session ses) async {
    final why = await s.repeatSession(ses);
    if (!mounted) return;
    if (why != null) return toast(context, why);
    Navigator.push(context, MaterialPageRoute(builder: (_) => LogScreen(s: s)));
  }

  Future<void> _share(Session ses) async {
    final how = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: C.card,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(leading: const Icon(Icons.image_outlined), title: const Text('As a picture'), onTap: () => Navigator.pop(c, 'image')),
          ListTile(leading: const Icon(Icons.notes), title: const Text('As text'), onTap: () => Navigator.pop(c, 'text')),
        ]),
      ),
    );
    if (how == 'text') await _shareText(ses);
    if (how == 'image' && mounted) {
      final sets = await s.repo.setsFor(ses.id);
      final medals = await (_medals ?? Future.value(<String>{}));
      if (mounted) await shareCardSheet(context, workoutCard(ses.day.name, ses.started, ses.finished, sets, s.lib, s.unit,
          records: sets.where((x) => medals.contains(x.id)).length, pausedMs: (await s.repo.pauseOf(ses.id)).ms));
    }
  }

  Future<void> _shareText(Session ses) async {
    final r = await handOff(await _text(ses), '');
    if (mounted && r == 'failed') toast(context, 'Could not open the share menu. The text is copied.');
  }

  @override
  Widget build(BuildContext context) {
    final ses = _ses;
    return Scaffold(
      appBar: AppBar(
        title: Text('${fmtDate(ses.started)} · ${ses.day.name}'),
        actions: [
          // F315 / F321: the workout as text, through the share menu (1 tap)
          IconButton(tooltip: 'Share', icon: const Icon(Icons.share), onPressed: () => _share(ses)),
          PopupMenuButton<String>(
            onSelected: (v) async {
              if (v == 'copy') {
                await copySensitive(await _text(ses));
                if (context.mounted) toast(context, 'Copied as text.');
              } else if (v == 'times') {
                await _times();
              } else if (v == 'plan' && s.plan != null) {
                await s.savePlanEdits(s.plan!.addDay(ses.day.name).let((pl) => pl.copyWith(days: [...pl.days]..[pl.days.length - 1] = ses.day, userEdited: true)));
                if (context.mounted) toast(context, 'Added to your plan as a new day.');
              }
            },
            itemBuilder: (c) => const [
              PopupMenuItem(value: 'times', child: Text('Change date and time')),
              PopupMenuItem(value: 'copy', child: Text('Copy as text')),
              PopupMenuItem(value: 'plan', child: Text('Add to my plan as a day')),
            ],
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline),
            tooltip: 'Delete workout',
            onPressed: () async {
              if (await confirm(context, 'Delete this workout?', 'Its sets are removed from history and progress.', yes: 'Delete')) {
                final ids = (await s.repo.setsFor(ses.id)).map((x) => x.exerciseId).toList();
                await s.repo.deleteSession(ses.id);
                await s.historyChanged(ids);
                if (context.mounted) Navigator.pop(context);
              }
            },
          ),
        ],
      ),
      body: FutureBuilder<List<SetLog>>(
        future: s.repo.setsFor(ses.id),
        builder: (c, snap) {
          final sets = snap.data ?? const [];
          final groups = <String, List<SetLog>>{};
          for (final x in sets) {
            (groups[x.exerciseId] ??= []).add(x);
          }
          return ListView(padding: const EdgeInsets.all(14), children: [
            // one tap: the same exercises and sets, started now (today's weights)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: FilledButton.icon(key: const Key('doAgain'), onPressed: () => _again(ses), icon: const Icon(Icons.replay), label: const Text('Do this workout again')),
            ),
            // A3: when it was, and how long without its paused time (tap to change)
            FutureBuilder<PauseInfo>(
              future: s.repo.pauseOf(ses.id),
              builder: (c, p) => ListTile(
                key: const Key('sesTimes'),
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                leading: const Icon(Icons.schedule),
                title: Text('${fmtDay(c, ses.started)}, ${fmtClock(c, ses.started)}${ses.finished == null ? '' : ' to ${fmtClock(c, ses.finished!)}'}'),
                subtitle: Dim(lengthText(ses.started, ses.finished, (p.data ?? PauseInfo.none).upTo(ses.finished ?? DateTime.now()).inMilliseconds)),
                trailing: const Icon(Icons.edit_outlined, size: 18),
                onTap: _times,
              ),
            ),
            if (ses.note.isNotEmpty) Card(child: Padding(padding: const EdgeInsets.all(12), child: Text(ses.note))),
            for (final g in groups.entries)
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(s.lib.byId(g.key)?.name ?? g.key, style: const TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    FutureBuilder<Set<String>>(
                      future: _medals ??= s.medalsFor(groups.keys),
                      builder: (c, m) => Wrap(spacing: 8, runSpacing: 6, children: [
                        for (final x in g.value)
                          ActionChip(
                            // a medal on a set that broke a record when it was done (F269)
                            avatar: (m.data ?? const {}).contains(x.id) ? Icon(Icons.emoji_events, color: C.gold, size: 16) : null,
                            label: Text(s.lib.byId(x.exerciseId)?.cardio == true
                                ? cardioSetText(x, s.lib.byId(x.exerciseId)!, s.unit) // C17
                                : '${setTypeLetter[x.type]!.isEmpty ? '' : '${setTypeLetter[x.type]} '}${fmtWeight(x.kg, s.unit)} × ${x.reps}${x.note.isEmpty ? '' : ' ✎'}'),
                            onPressed: () => _edit(x),
                          ),
                      ]),
                    ),
                  ]),
                ),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(key: const Key('addPastSet'), onPressed: _addSet, icon: const Icon(Icons.add), label: const Text('Add a set')),
            ),
            const Dim('Tap a set to change or delete it.'),
            if (sets.any((x) => x.type != SetType.work)) const Dim(setTypeKey, size: 12),
          ]);
        },
      ),
    );
  }
}

extension _Let<T> on T {
  R let<R>(R Function(T) f) => f(this);
}
