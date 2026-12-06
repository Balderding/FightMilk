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
import 'type_number.dart';
import '../domain/plan.dart' show PlanItem;
import '../domain/program.dart' show setsPlain;
import '../meals/ui/history/food_history.dart' show FoodHistoryView, HistoryKindSwitch;

String fmtDate(DateTime d) {
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  const w = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  return '${w[d.weekday - 1]} ${m[d.month - 1]} ${d.day}';
}

/// Weight moved: dumbbell/kettlebell weights count twice (one in each hand).
double volumeOf(SetLog s, Exercise? e) => s.kg * s.reps * ((e?.equipment == Equipment.dumbbell || e?.equipment == Equipment.kettlebell) ? 2 : 1);

/// One finished workout as the History list shows and searches it (wave 3 B: read once per
/// history change, not one query per workout on every rebuild and keystroke).
class HistoryRow {
  final Session ses;
  final int sets;
  final double volume; // kg, dumbbells twice ([volumeOf]), summed in the set order as before
  final Set<String> exercises;
  final List<String> notes; // the set notes that are not empty
  const HistoryRow(this.ses, this.sets, this.volume, this.exercises, this.notes);
}

/// Every finished workout, newest first, with its set count, weight moved and what search reads,
/// in one read of the sets; and the paused time of each (A3).
Future<(List<HistoryRow>, Map<String, int>)> loadHistory(AppState s) async {
  historyLoads++;
  final h = await s.repo.history(limit: 100000);
  final paused = await s.repo.pausedMsAll();
  final count = <String, int>{};
  final vol = <String, double>{};
  final exs = <String, Set<String>>{};
  final notes = <String, List<String>>{};
  for (final x in await s.repo.setLines()) {
    final sid = x['session_id'] as String, ex = x['exercise_id'] as String, note = (x['note'] as String?) ?? '';
    count[sid] = (count[sid] ?? 0) + 1;
    (exs[sid] ??= <String>{}).add(ex);
    if (note.isNotEmpty) (notes[sid] ??= <String>[]).add(note);
    final e = s.lib.byId(ex);
    vol[sid] = (vol[sid] ?? 0.0) + (x['kg'] as num).toDouble() * (x['reps'] as int) * ((e?.equipment == Equipment.dumbbell || e?.equipment == Equipment.kettlebell) ? 2 : 1);
  }
  return ([for (final w in h) HistoryRow(w, count[w.id] ?? 0, vol[w.id] ?? 0.0, exs[w.id] ?? const {}, notes[w.id] ?? const [])], paused);
}

/// How many times [loadHistory] ran (a test checks a search letter does not read again).
int historyLoads = 0;

/// Does History's search [q] find [r]: the day, the note, the date, an exercise or a set note.
bool historyMatches(HistoryRow r, String q, AppState s) {
  if (q.trim().isEmpty) return true;
  final t = q.trim().toLowerCase();
  final ses = r.ses;
  return ses.day.name.toLowerCase().contains(t) ||
      ses.note.toLowerCase().contains(t) ||
      fmtDate(ses.started).toLowerCase().contains(t) ||
      r.exercises.any((id) => s.lib.byId(id)?.name.toLowerCase().contains(t) ?? false) ||
      r.notes.any((n) => n.toLowerCase().contains(t));
}

/// A History card's second line: "25 sets · 1,234 kg lifted · 1 h 15 min".
String historyLine(HistoryRow r, AppState s, Map<String, int> paused) => '${r.sets} sets · ${fmtNum(toUnit(r.volume, s.unit))} ${unitLabel(s.unit)} lifted'
    '${r.ses.finished != null ? ' · ${lengthText(r.ses.started, r.ses.finished, paused[r.ses.id] ?? 0)}' : ''}';

class HistoryScreen extends StatefulWidget {
  final AppState s;
  const HistoryScreen({super.key, required this.s});
  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  String q = '';
  int _gen = 0; // back from a workout's page: read again (as before), whatever changed there
  final _search = TextEditingController(); // the typed search stays when its field scrolls away

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// A3: a workout done without the phone, then its sets on its own page.
  Future<void> _addPast() async {
    final ses = await logPastWorkout(context, widget.s);
    if (ses == null || !mounted) return;
    await Navigator.push(context, MaterialPageRoute(builder: (_) => SessionDetail(s: widget.s, session: ses, offerPlanned: true)));
    if (mounted) setState(() => _gen++);
  }

  static const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

  bool _food = false; // Meal Plan: the Food side of History
  bool _foodSeen = false; // the Food side was opened (built from then on)

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    if (!s.settings.mealsOn) return _workouts(context);
    // Meal Plan on: a Workouts | Food switch on top; the workout list below is as it always was
    return SafeArea(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(padding: const EdgeInsets.fromLTRB(14, 10, 14, 0), child: HistoryKindSwitch(food: _food, onChanged: (v) => setState(() {
                  _food = v;
                  if (v) _foodSeen = true;
                }))),
        // both sides stay built once seen: switching back does not read the workouts again
        Expanded(child: IndexedStack(index: _food ? 1 : 0, sizing: StackFit.expand, children: [_workouts(context), if (_foodSeen) FoodHistoryView(s: s) else const SizedBox.shrink()])),
      ]),
    );
  }

  Widget _workouts(BuildContext context) {
    final s = widget.s;
    return SafeArea(
      // read once per history change (wave 3 B, UX 19): a search letter filters what is loaded
      child: CachedFuture<(List<HistoryRow>, Map<String, int>)>(
        cacheKey: '${s.historyVersion}|$_gen|${identityHashCode(s.lib)}',
        load: () => loadHistory(s),
        builder: (c, snap) {
          if (snap.hasError) return LoadFailed(error: snap.error, stack: snap.stackTrace, what: 'your workouts'); // not an endless spinner (wave 3 A)
          final data = snap.data;
          if (data == null) return const Center(child: CircularProgressIndicator());
          final (all, paused) = data;
          if (all.isEmpty) {
            return Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Dim('No workouts yet. Finished workouts show up here.', size: 15),
              const SizedBox(height: 8),
              TextButton.icon(key: const Key('addPastWorkout'), onPressed: _addPast, icon: const Icon(Icons.history), label: const Text('Add a past workout')),
            ]));
          }
          final l = [for (final x in all) if (historyMatches(x, q, s)) x];
          final perMonth = <int, int>{};
          for (final x in l) {
            final k = x.ses.started.year * 12 + x.ses.started.month;
            perMonth[k] = (perMonth[k] ?? 0) + 1;
          }
          // the list: a month header before each month's first workout, then the cards
          final rows = <Object>[]; // a String header or a HistoryRow
          String? month;
          for (final x in l) {
            final m = '${_months[x.ses.started.month - 1]} ${x.ses.started.year}';
            if (m != month) {
              month = m;
              final n = perMonth[x.ses.started.year * 12 + x.ses.started.month]!;
              rows.add('$m · $n workout${n == 1 ? '' : 's'}');
            }
            rows.add(x);
          }
          final top = <Widget>[
            Row(children: [
              const Expanded(child: Text('History', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700))),
              TextButton.icon(onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => CalendarScreen(s: s))), icon: const Icon(Icons.calendar_month_outlined, size: 18), label: const Text('Calendar')),
              if (!s.settings.simple) TextButton.icon(onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => ReportsScreen(s: s))), icon: const Icon(Icons.insights_outlined, size: 18), label: const Text('Reports')),
            ]),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: _search,
                  enableIMEPersonalizedLearning: !keyboardHidden,
                  decoration: const InputDecoration(hintText: 'Search: exercise, day, note, date', prefixIcon: Icon(Icons.search)),
                  onChanged: (v) => setState(() => q = v),
                ),
              ),
              // wave 3 C (UX 4): up here, not under every month of history (the header row is full)
              IconButton(key: const Key('addPastWorkoutTop'), tooltip: 'Add a past workout', onPressed: _addPast, icon: const Icon(Icons.history_edu_outlined)),
            ]),
            if (l.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Center(child: Dim('Nothing matches.'))),
          ];
          final bottom = Padding(
            padding: const EdgeInsets.only(top: 8),
            child: TextButton.icon(key: const Key('addPastWorkout'), onPressed: _addPast, icon: const Icon(Icons.history), label: const Text('Add a past workout')),
          );
          // built as they scroll in: years of workouts are not all laid out at once (wave 3 B)
          return ListView.builder(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
            itemCount: top.length + rows.length + 1,
            itemBuilder: (c, i) {
              if (i < top.length) return top[i];
              if (i == top.length + rows.length) return bottom;
              final r = rows[i - top.length];
              if (r is String) return Padding(padding: const EdgeInsets.fromLTRB(4, 12, 4, 4), child: Text(r, style: TextStyle(color: C.teal, fontWeight: FontWeight.w600)));
              return _card(r as HistoryRow, paused);
            },
          );
        },
      ),
    );
  }

  Widget _card(HistoryRow r, Map<String, int> paused) {
    final s = widget.s;
    final ses = r.ses;
    return Card(
                child: ListTile(
                  title: Text('${fmtDate(ses.started)} · ${ses.day.name}', style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Dim(historyLine(r, s, paused)),
                  onTap: () async {
                    await Navigator.push(context, MaterialPageRoute(builder: (_) => SessionDetail(s: s, session: ses)));
                    if (mounted) setState(() => _gen++);
                  },
                ),
              );
  }
}

class SessionDetail extends StatefulWidget {
  final AppState s;
  final Session session;
  /// Wave 3 C (UX 4): a past workout just added: its plan day's sets wait to be logged in one tap.
  final bool offerPlanned;
  const SessionDetail({super.key, required this.s, required this.session, this.offerPlanned = false});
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
              // wave 3 C (UX 6): tap a number to type it
              BigStepper(
                  value: fmtWeight(k, u),
                  unit: unitLabel(u),
                  onMinus: () => set(() => k = (k - step).clamp(0, 2000)),
                  onPlus: () => set(() => k += step),
                  onTapValue: () async {
                    final v = await typeWeight(c, k, u);
                    if (v != null) set(() => k = v);
                  }),
              const SizedBox(height: 8),
              BigStepper(
                  value: '$r',
                  unit: 'reps',
                  onMinus: () => set(() => r = (r - 1).clamp(0, 500)),
                  onPlus: () => set(() => r++),
                  onTapValue: () async {
                    final v = await typeReps(c, r);
                    if (v != null) set(() => r = v);
                  }),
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
    if (res == 'delete' && mounted) {
      // wave 3 C (UX 7): Undo, as on the workout screen
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: const Text('Set deleted'),
          action: SnackBarAction(label: 'Undo', onPressed: () async {
            await s.repo.restoreSet(x);
            await s.historyChanged([x.exerciseId]);
            if (mounted) setState(() => _medals = null);
          }),
        ));
    }
  }

  // ---------- wave 3 C (UX 4): a past workout's planned sets, logged in one tap ----------

  final Set<int> _plannedDone = {}; // the plan day's items logged from the card
  final Map<int, Future<Target?>> _targets = {};

  /// The plan day's lifts with nothing logged yet in this past workout.
  List<(int, PlanItem)> _plannedLeft(List<SetLog> sets) => [
        for (final (i, it) in _ses.day.items.indexed)
          if (!_plannedDone.contains(i) && !sets.any((x) => x.exerciseId == it.exerciseId) && s.lib.byId(it.exerciseId) != null) (i, it),
      ];

  Future<Target?> _targetOf(int i, PlanItem it) => _targets[i] ??= s.lib.byId(it.exerciseId)!.cardio ? Future<Target?>.value(null) : s.targetFor(it);

  /// A weighted lift with no weight worked out yet cannot be logged as planned (0 kg would become
  /// its working weight): Add a set instead.
  bool _noWeight(Exercise e, Target? t) => !e.cardio && !e.bodyweight && (t?.kg ?? 0) <= 0 && !(t?.perSet ?? const []).any((w) => (w ?? 0) > 0);

  /// The sets of planned item [it] as weight (kg) and reps, from today's target (programs: set by
  /// set; cardio: its minutes). Empty when it has no weight yet.
  Future<List<(double, int)>> _plannedSets(int i, PlanItem it) async {
    final e = s.lib.byId(it.exerciseId)!;
    if (e.cardio) return [for (var k = 0; k < it.sets; k++) (0.0, it.repLow)];
    final t = await _targetOf(i, it);
    if (_noWeight(e, t)) return const [];
    final ps = it.perSet;
    final tps = t?.perSet;
    return [
      for (var k = 0; k < it.sets; k++)
        (
          tps != null && k < tps.length && tps[k] != null ? tps[k]! : (t?.kg ?? 0),
          ps != null && k < ps.length ? ps[k].reps : (t?.reps ?? it.repLow),
        ),
    ];
  }

  bool _logging = false; // a quick double tap logs once

  Future<void> _logPlanned(List<(int, PlanItem)> items) async {
    if (_logging) return;
    _logging = true;
    try {
      final ids = <String>[];
      for (final (i, it) in items) {
        final cardio = s.lib.byId(it.exerciseId)!.cardio;
        final l = await _plannedSets(i, it);
        if (l.isEmpty) continue;
        for (final (kg, reps) in l) {
          await s.repo.addPastSet(_ses, it.exerciseId, cardio ? 0 : kg, reps, secs: cardio ? reps * 60 : null);
        }
        _plannedDone.add(i);
        ids.add(it.exerciseId);
      }
      if (ids.isNotEmpty) await s.historyChanged(ids);
    } finally {
      _logging = false;
    }
    if (mounted) setState(() => _medals = null);
  }

  Widget _plannedCard(List<(int, PlanItem)> left) => Card(
        key: const Key('plannedCard'),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('Planned for this day', style: TextStyle(fontWeight: FontWeight.w700)),
            const Dim("Today's targets. Log a lift as planned, then tap a set to change it.", size: 12),
            const SizedBox(height: 4),
            for (final (i, it) in left)
              FutureBuilder<Target?>(
                future: _targetOf(i, it),
                builder: (c, t) {
                  final e = s.lib.byId(it.exerciseId)!;
                  final u = s.unitFor(e.id);
                  final kg = t.data?.kg;
                  final at = e.bodyweight || kg == null || kg <= 0 ? '' : ' at ${fmtWeight(kg, u)} ${unitLabel(u)}';
                  final what = e.cardio ? '${it.repLow} min' : (it.perSet != null ? setsPlain(it.perSet!) : '${it.sets} × ${t.data?.reps ?? it.repLow}$at');
                  final none = t.hasData && _noWeight(e, t.data);
                  return ListTile(
                    key: Key('planned-$i'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(e.name),
                    subtitle: Dim(none ? '$what · no weight yet: use Add a set' : what, size: 12),
                    trailing: none ? null : OutlinedButton(key: Key('logPlanned-$i'), onPressed: () => _logPlanned([(i, it)]), child: const Text('Log')),
                  );
                },
              ),
            if (left.length > 1)
              FilledButton.icon(key: const Key('logAllPlanned'), onPressed: () => _logPlanned(left), icon: const Icon(Icons.done_all), label: const Text('Log all as planned')),
          ]),
        ),
      );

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
                                : '${setTypeLetter[x.type]!.isEmpty ? '' : '${setTypeLetter[x.type]} '}${fmtWeight(x.kg, s.unitFor(x.exerciseId))} × ${x.reps}${x.note.isEmpty ? '' : ' ✎'}'),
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
            if (widget.offerPlanned && snap.hasData && _plannedLeft(sets).isNotEmpty) _plannedCard(_plannedLeft(sets)),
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
