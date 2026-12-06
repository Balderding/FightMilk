import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/backup.dart';
import 'package:workout/data/past_workouts.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/domain/meet_day.dart';
import 'package:workout/ui/meet_day_screen.dart' show saveMeetDay;
import 'package:workout/ui/meet_screen.dart' show saveMeet;

/// Makes test/fixtures/v0130.db, v0130_backup.json and v0130_expect.json with FightMilk 0.13.0's
/// OWN code: run on git e80a234 (master after 0.13.0 = ae83866; lib/data and the backup code are
/// the same as in 0.13.0), BEFORE the Meal Plan changed the database and backup code:
///   flutter test tool/make_v0130_fixture_test.dart
/// Not part of the test suite (it lives in tool/). The same data as the 0.12.0 fixture plus a
/// Meet Day plan (0.13.0, kv 'meet_day'). The data covers what 0.12.0 can write: a free
/// past workout (day -1), a past plan day, a paused workout, deload / bad-day / star flags, a
/// second-slot lift (T2), cardio with distance and level, a per-lift unit and step, weigh-ins, a
/// pinned note and a meet date.
void main() {
  sqfliteFfiInit();
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (c) async => null);
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());

  test('make the 0.13.0 fixture', () async {
    final dir = Directory.systemTemp.createTempSync('mk0130');
    final path = '${dir.path}/workout.db';
    // ignore: invalid_use_of_visible_for_testing_member
    final s = await AppState.forTest(await Repo.open(path, factory: databaseFactoryFfi), PackStore(dir.path), lib);
    s.sounds.muted = true;
    await s.saveProfile(Profile(goal: Goal.both, days: 3, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg));
    await s.saveSettings(s.settings.copyWith(rest: 150, bodyUnit: 'lb', theme: 'light', setNudge: true, formula: 'brzycki', deloadEvery: 6));
    await s.usePlan(Plan(name: 'Fixture 0.13.0', source: 'mine', days: [
      const PlanDay(name: 'Day A', items: [
        PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90),
        PlanItem(exerciseId: 'back_squat', sets: 3, repLow: 5, repHigh: 5, restSec: 150),
        PlanItem(exerciseId: 'leg_press', sets: 2, repLow: 10, repHigh: 12, restSec: 90),
      ]),
      const PlanDay(name: 'Day B', items: [
        PlanItem(exerciseId: 'deadlift', sets: 1, repLow: 5, repHigh: 5, restSec: 180),
        PlanItem(exerciseId: 'back_squat', sets: 3, repLow: 8, repHigh: 8, restSec: 120, tier: 'T2'),
      ]),
    ]));
    await s.setExUnit('leg_press', Unit.lb);
    await s.setExStep('leg_press', 4.5);
    await s.repo.setExNote('back_squat', 'knees out, brace');
    await s.repo.logBody(82.4, fat: 18.5, at: DateTime(2026, 10, 30, 7));
    await s.repo.logBody(81.9, at: DateTime(2026, 11, 6, 7));
    await saveMeet(s, DateTime(2027, 3, 20));
    await saveMeetDay(s, MeetDay.fresh({'back_squat': 140, 'bench_press': 95, 'deadlift': 180}));

    // three live workouts, moved to fixed past dates
    final days = [DateTime(2026, 11, 2, 18), DateTime(2026, 11, 4, 18), DateTime(2026, 11, 6, 18)];
    for (var w = 0; w < 3; w++) {
      final ses = await s.startWorkout();
      if (w == 1) {
        await s.repo.kvSet('flags:${ses.id}', jsonEncode({'deload': true})); // as startWorkout writes it in a deload week
        await s.addToToday(lib.byId('treadmill')!);
      }
      for (final it in ses.day.items) {
        for (var i = 0; i < it.sets; i++) {
          final kg = switch (it.exerciseId) { 'bench_press' => 60.0, 'back_squat' => it.tier.isEmpty ? 100.0 : 70.0, 'deadlift' => 140.0, 'leg_press' => 90.72, _ => 0.0 };
          await s.repo.logSet(ses.id, it.exerciseId, kg + w * 2.5, it.repHigh, slot: liftKey(it), note: i == it.sets - 1 ? 'last one hard' : '');
        }
      }
      if (w == 1) await s.repo.logSet(ses.id, 'treadmill', 0, 20, secs: 1200, meters: 3000, level: 9, slot: 'treadmill');
      if (w == 1) {
        await s.repo.pauseSession(ses.id, at: DateTime.now().subtract(const Duration(minutes: 3)));
        await s.repo.resumeSession(ses.id);
      }
      await s.finishWorkout(excuse: w == 2, rating: w == 0 ? 5 : null);
      if (w == 1) {
        // a closed 20-minute pause, as the pause button writes it
        await s.repo.kvSet(pauseKey(ses.id), jsonEncode(const PauseInfo(ms: 20 * 60000).toJson()));
      }
      await s.repo.setSessionTimes(ses.id, days[w], days[w].add(const Duration(minutes: 70)));
    }

    // History -> Add a past workout: "Another workout (not in my plan)" (day -1) and a plan day
    final free = await s.repo.logPastSession(planId: s.plan!.id, dayIndex: -1, day: const PlanDay(name: 'Workout', items: []), started: DateTime(2026, 10, 28, 17), finished: DateTime(2026, 10, 28, 18));
    await s.repo.addPastSet(free, 'lat_pulldown', 50, 10);
    await s.repo.addPastSet(free, 'lat_pulldown', 50, 9);
    await s.historyChanged(['lat_pulldown']);
    final past = await s.repo.logPastSession(planId: s.plan!.id, dayIndex: 0, day: s.plan!.days[0], started: DateTime(2026, 10, 26, 18), finished: DateTime(2026, 10, 26, 19));
    await s.repo.addPastSet(past, 'bench_press', 57.5, 10);
    await s.historyChanged(['bench_press']);

    final backup = await exportBackup(s.repo);
    final kv = {for (final r in await s.repo.db.query('kv', orderBy: 'k')) r['k'] as String: r['v'] as String};
    final ls = {for (final r in await s.repo.db.query('lift_state', orderBy: 'exercise_id')) r['exercise_id'] as String: r['json'] as String};
    final counts = <String, int>{};
    for (final t in ['plan', 'lift_state', 'session', 'set_log', 'body', 'ex_note', 'kv']) {
      counts[t] = (await s.repo.db.rawQuery('SELECT COUNT(*) c FROM $t')).first['c'] as int;
    }
    final uv = (await s.repo.db.rawQuery('PRAGMA user_version')).first['user_version'];
    final history = (await s.repo.history(limit: 100000)).length;
    final dayIdx = [for (final r in await s.repo.db.query('session', orderBy: 'started')) r['day_index']];
    await s.repo.close();

    final out = Directory('test/fixtures');
    File(path).copySync('${out.path}/v0130.db');
    File('${out.path}/v0130_backup.json').writeAsStringSync(backup);
    File('${out.path}/v0130_expect.json').writeAsStringSync(const JsonEncoder.withIndent(' ').convert({
      'made_by': 'FightMilk 0.13.0 (git e80a234, data code = 0.13.0 ae83866), its own code',
      'user_version': uv,
      'counts': counts,
      'history': history,
      'day_index': dayIdx,
      'free_session': free.id,
      'paused_session': kv.keys.firstWhere((k) => k.startsWith('pause:')).substring(6),
      'lift_state': ls,
      'kv': kv,
    }));
  });
}
