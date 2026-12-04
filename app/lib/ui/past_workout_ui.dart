import 'package:flutter/material.dart';

import '../data/past_workouts.dart';
import '../data/repo.dart';
import '../domain/exercise.dart';
import '../domain/plan.dart';
import '../domain/units.dart';
import 'app_state.dart';
import 'pickers.dart';
import 'theme.dart';
import 'widgets.dart';

/// Wave 2 item A3, the screens: log a past workout, change a finished workout's date and times,
/// add a set to a finished workout. The data side is in data/past_workouts.dart.

String fmtClock(BuildContext context, DateTime d) => MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(d));

String fmtDay(BuildContext context, DateTime d) => MaterialLocalizations.of(context).formatMediumDate(d);

/// "52 min" or "52 min (10 min paused)".
String lengthText(DateTime started, DateTime? finished, int pausedMs) {
  if (finished == null) return '';
  final m = activeMinutes(started, finished, pausedMs);
  final p = Duration(milliseconds: pausedMs).inMinutes;
  return '$m min${p > 0 ? ' ($p min paused)' : ''}';
}

DateTime _at(DateTime day, TimeOfDay t) => DateTime(day.year, day.month, day.day, t.hour, t.minute);

/// Picks a day, a start and an end. Returns null when cancelled. The end may not be before the
/// start or after now (these are workouts already done).
Future<(DateTime, DateTime)?> pickWorkoutTimes(BuildContext context, {required String title, required DateTime start, required DateTime end, String save = 'Save'}) {
  var day = DateTime(start.year, start.month, start.day);
  var from = TimeOfDay.fromDateTime(start);
  var to = TimeOfDay.fromDateTime(end);
  return showModalBottomSheet<(DateTime, DateTime)>(
    context: context,
    backgroundColor: C.card,
    isScrollControlled: true,
    builder: (c) => StatefulBuilder(builder: (c, set) {
      final a = _at(day, from);
      var b = _at(day, to);
      if (!b.isAfter(a)) b = b.add(const Duration(days: 1)); // an end before the start: it went past midnight
      final why = b.isAfter(DateTime.now()) ? 'That end is still to come. Pick a time already past.' : null;
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            ListTile(
              key: const Key('ptDate'),
              leading: const Icon(Icons.event),
              title: const Text('Date'),
              trailing: Text(fmtDay(c, day)),
              onTap: () async {
                final n = DateTime.now();
                final d = await showDatePicker(context: c, initialDate: day.isAfter(n) ? n : day, firstDate: DateTime(2000), lastDate: n);
                if (d != null) set(() => day = d);
              },
            ),
            ListTile(
              key: const Key('ptStart'),
              leading: const Icon(Icons.play_arrow_outlined),
              title: const Text('Start'),
              trailing: Text(from.format(c)),
              onTap: () async {
                final t = await showTimePicker(context: c, initialTime: from);
                if (t != null) set(() => from = t);
              },
            ),
            ListTile(
              key: const Key('ptEnd'),
              leading: const Icon(Icons.stop_outlined),
              title: const Text('End'),
              trailing: Text(to.format(c)),
              onTap: () async {
                final t = await showTimePicker(context: c, initialTime: to);
                if (t != null) set(() => to = t);
              },
            ),
            Dim(why ?? 'Length: ${b.difference(a).inMinutes} min${b.day != a.day ? ' (ends the next day)' : ''}'),
            const SizedBox(height: 12),
            FilledButton(key: const Key('ptSave'), onPressed: why != null ? null : () => Navigator.pop(c, (a, b)), child: Text(save)),
          ]),
        ),
      );
    }),
  );
}

/// History → Add a past workout: which day it was, when, then its sets on the workout's page.
/// Returns the new workout, or null when cancelled. The plan's rotation does not move.
Future<Session?> logPastWorkout(BuildContext context, AppState s) async {
  final days = s.plan?.days ?? const <PlanDay>[];
  final pick = await showModalBottomSheet<int>(
    context: context,
    backgroundColor: C.card,
    isScrollControlled: true,
    builder: (c) => SafeArea(
      child: ListView(shrinkWrap: true, children: [
        const ListTile(title: Text('Which workout was it?', style: TextStyle(fontWeight: FontWeight.w700))),
        for (var i = 0; i < days.length; i++) ListTile(key: Key('pastDay$i'), leading: const Icon(Icons.fitness_center), title: Text(days[i].name), onTap: () => Navigator.pop(c, i)),
        ListTile(key: const Key('pastDayFree'), leading: const Icon(Icons.add), title: const Text('Another workout (not in my plan)'), onTap: () => Navigator.pop(c, -1)),
      ]),
    ),
  );
  if (pick == null || !context.mounted) return null;
  final y = DateTime.now().subtract(const Duration(days: 1));
  final t = await pickWorkoutTimes(context,
      title: 'When was it?', start: DateTime(y.year, y.month, y.day, 18), end: DateTime(y.year, y.month, y.day, 19), save: 'Next: add its sets');
  if (t == null) return null;
  final day = pick >= 0 ? days[pick] : const PlanDay(name: 'Workout', items: []);
  return s.repo.logPastSession(planId: s.plan?.id ?? '', dayIndex: pick >= 0 ? pick : -1, day: day, started: t.$1, finished: t.$2);
}

/// Adds one set to a finished workout: the exercise (the day's own first, any other through the
/// picker), its weight and reps. Returns whether a set was added; the lifts are worked out again.
Future<bool> addSetToPast(BuildContext context, AppState s, Session ses) async {
  final ids = <String>[];
  for (final id in [for (final it in ses.day.items) it.exerciseId, for (final x in await s.repo.setsFor(ses.id)) x.exerciseId]) {
    if (!ids.contains(id)) ids.add(id);
  }
  if (!context.mounted) return false;
  final exId = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: C.card,
    isScrollControlled: true,
    builder: (c) => SafeArea(
      child: ListView(shrinkWrap: true, children: [
        const ListTile(title: Text('Which exercise?', style: TextStyle(fontWeight: FontWeight.w700))),
        for (final id in ids) ListTile(key: Key('pastEx:$id'), title: Text(s.lib.byId(id)?.name ?? id), onTap: () => Navigator.pop(c, id)),
        ListTile(
          key: const Key('pastExOther'),
          leading: const Icon(Icons.search),
          title: const Text('Another exercise'),
          onTap: () async {
            final e = await Navigator.push<Exercise>(c, MaterialPageRoute(builder: (_) => ExercisePicker(s: s, title: 'Add a set of')));
            if (e != null && c.mounted) Navigator.pop(c, e.id);
          },
        ),
      ]),
    ),
  );
  if (exId == null || !context.mounted) return false;
  final e = s.lib.byId(exId);
  final step = e == null ? 2.5 : stepKg(e.step, s.unit);
  final prev = [for (final x in await s.repo.setsFor(ses.id)) if (x.exerciseId == exId) x];
  var k = prev.isNotEmpty ? prev.last.kg : ((await s.repo.lift(exId))?.workKg ?? 0);
  final planned = ses.day.items.where((it) => it.exerciseId == exId).firstOrNull;
  var r = prev.isNotEmpty ? prev.last.reps : (planned?.repLow ?? e?.repLow ?? 8);
  if (!context.mounted) return false;
  final ok = await showModalBottomSheet<bool>(
    context: context,
    backgroundColor: C.card,
    builder: (c) => StatefulBuilder(
      builder: (c, set) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(e?.name ?? exId, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            BigStepper(value: fmtWeight(k, s.unit), unit: unitLabel(s.unit), onMinus: () => set(() => k = (k - step).clamp(0, 2000)), onPlus: () => set(() => k += step)),
            const SizedBox(height: 8),
            BigStepper(value: '$r', unit: 'reps', onMinus: () => set(() => r = (r - 1).clamp(0, 500)), onPlus: () => set(() => r++)),
            const SizedBox(height: 12),
            FilledButton(key: const Key('pastSetSave'), onPressed: () => Navigator.pop(c, true), child: const Text('Add set')),
          ]),
        ),
      ),
    ),
  );
  if (ok != true) return false;
  await s.repo.addPastSet(ses, exId, k, r);
  await s.historyChanged([exId]);
  return true;
}

/// The paused line on the workout screen: the clock is stopped until Resume (or the next set).
class PausedBanner extends StatelessWidget {
  final VoidCallback onResume;
  const PausedBanner({super.key, required this.onResume});

  @override
  Widget build(BuildContext context) => Card(
        key: const Key('pausedBanner'),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
          child: Row(children: [
            Icon(Icons.pause_circle_outline, color: C.gold),
            const SizedBox(width: 10),
            const Expanded(child: Text('Paused. The workout clock is stopped; logging a set goes on.')),
            TextButton(key: const Key('resumeWorkout'), onPressed: onResume, child: const Text('Resume')),
          ]),
        ),
      );
}
