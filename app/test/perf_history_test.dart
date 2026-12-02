// Speed with years of history (item #6, low-end phones).
//
// Run alone:   flutter test --concurrency=1 --tags perf test/perf_history_test.dart
// It is also part of the normal suite (no tag is excluded there); the budgets are loose enough
// to pass on a busy PC. Leave it out of a run with: flutter test --exclude-tags perf
@Tags(['perf'])
library;

// ignore_for_file: avoid_print, invalid_use_of_visible_for_testing_member
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/reports.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';

/// Time budgets, in ms, on this PC (a fast desktop), median of 3 runs. Each is about 3x the time
/// measured after the item #6 fix, rounded up, and never under 300 ms, so a busy PC does not make
/// the test flaky. After the fix: start 12, reload 12, Today 80, Finish 168, widget 39 ms; before
/// it (all history read): start 39, reload 37, Today 337, Finish 867, widget 798 ms. A cheap phone
/// is several times slower than this PC: the budgets catch a return to "read all history", they
/// are not the phone's own speed.
const budgetStartMs = 300;
const budgetReloadMs = 300;
const budgetTodayMs = 300;
const budgetFinishMs = 600;
const budgetWidgetMs = 300;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  final profile = Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg);

  late Directory dir;
  setUpAll(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (c) async => null);
  });
  setUp(() => dir = Directory.systemTemp.createTempSync('perf'));
  tearDown(() {
    try {
      dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  /// Median of [n] timed runs of [f], in ms.
  Future<int> timed(String what, Future<void> Function() f, {int n = 3}) async {
    final ms = <int>[];
    for (var i = 0; i < n; i++) {
      final sw = Stopwatch()..start();
      await f();
      ms.add(sw.elapsedMilliseconds);
    }
    ms.sort();
    print('perf: $what ${ms[n ~/ 2]} ms (runs $ms)');
    return ms[n ~/ 2];
  }

  /// Five years of history written straight into the tables (the schema the app writes): about
  /// 1,000 finished workouts of 25 sets each, four days a week, a few weeks missed in the older
  /// years; the last 40 weeks are all kept, so the week streak is long.
  Future<(int, int)> fill(AppState s) async {
    final plan = s.plan!;
    final rng = Random(6);
    final now = DateTime.now();
    final thisMonday = weekOf(now);
    var workouts = 0, sets = 0;
    final batch = s.repo.db.batch();
    for (var back = 260; back >= 1; back--) {
      if (back >= 40 && rng.nextDouble() < 0.04) continue; // a missed week
      final monday = addDays(thisMonday, -7 * back);
      for (final (k, wd) in const [0, 1, 3, 4].indexed) {
        if (back >= 40 && rng.nextDouble() < 0.03) continue; // a missed day
        final di = (workouts) % plan.days.length;
        final day = plan.days[di];
        final started = addDays(monday, wd).add(Duration(hours: 18, minutes: k));
        final id = 'h$back-$k';
        batch.insert('session', {
          'id': id,
          'plan_id': back > 52 ? 'old-plan' : plan.id,
          'day_index': di,
          'day': jsonEncode(day.toJson()),
          'started': started.millisecondsSinceEpoch,
          'finished': started.add(const Duration(minutes: 75)).millisecondsSinceEpoch,
          'note': '',
        });
        final items = day.items;
        for (var i = 0; i < 25; i++) {
          final it = items[i % items.length];
          final warm = i < items.length; // the first pass: one warm-up each
          final e = lib.byId(it.exerciseId);
          final base = e == null || e.bodyweight ? 0.0 : 20.0 + (it.exerciseId.hashCode % 40);
          final kg = base == 0 ? 0.0 : ((base + (260 - back) * 0.4) * (warm ? 0.5 : 1) / 2.5).round() * 2.5;
          final x = SetLog(
              id: '$id-$i',
              sessionId: id,
              exerciseId: it.exerciseId,
              kg: kg,
              reps: warm ? 8 : 4 + rng.nextInt(5),
              ord: i,
              at: started.add(Duration(minutes: 2 * i)),
              type: warm ? SetType.warmup : SetType.work,
              effort: warm ? null : 1 + rng.nextInt(4),
              slot: liftKey(it) == it.exerciseId ? null : liftKey(it));
          batch.insert('set_log', {...x.toJson(), 'at': x.at!.millisecondsSinceEpoch});
          sets++;
        }
        workouts++;
      }
    }
    await batch.commit(noResult: true);
    return (workouts, sets);
  }

  /// What the Today screen waits for: the week strip card, each item's target, the recovery,
  /// graduate and stall hints.
  Future<void> buildToday(AppState s) async {
    final now = DateTime.now();
    final ws = await s.workoutDates(); // WeekStripCard's load
    weekStrip(ws, now);
    weekStreak(ws, now, perWeek: s.perWeekGoal);
    for (final it in s.today!.items) {
      await s.targetFor(it);
    }
    await s.recoveryHint();
    await s.graduateHint();
    await s.stalling();
  }

  /// One workout the normal way: start, four sets, Finish.
  Future<void> oneWorkout(AppState s) async {
    await s.startWorkout();
    for (final it in s.session!.day.items.take(4)) {
      await s.repo.logSet(s.session!.id, it.exerciseId, 60, 5, slot: liftKey(it));
    }
    await s.finishWorkout();
  }

  /// The app with five years of history and one workout finished the normal way today (lift
  /// states and the badges seen are written as in use).
  Future<AppState> fiveYears() async {
    final s = await AppState.forTest(await Repo.open('${dir.path}/perf.db', factory: databaseFactoryFfi), PackStore(dir.path), lib);
    await s.saveProfile(profile);
    await s.makeBuiltInPlan();
    final (nw, ns) = await fill(s);
    print('perf: history $nw workouts, $ns sets');
    expect(nw, inInclusiveRange(950, 1050));
    expect(ns, inInclusiveRange(23000, 27000));
    await oneWorkout(s);
    return s;
  }

  test('five years of history: start, Today, Finish and the widget line stay quick', () async {
    var s = await fiveYears();
    final repo = s.repo;
    final start = await timed('start (AppState open + reload)', () async => s = await AppState.forTest(repo, PackStore(dir.path), lib));
    final reload = await timed('reload', () => s.reload());
    final today = await timed('build Today', () => buildToday(s));
    final finish = await timed('Finish a workout', () => oneWorkout(s));
    final widget = await timed('home-widget lines', () => s.widgetLines());

    expect(start, lessThan(budgetStartMs));
    expect(reload, lessThan(budgetReloadMs));
    expect(today, lessThan(budgetTodayMs));
    expect(finish, lessThan(budgetFinishMs));
    expect(widget, lessThan(budgetWidgetMs));
    await s.repo.close();
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('the quick reads give the same answers as reading all history', () async {
    final s = await fiveYears();
    final now = DateTime.now();
    final fullWs = await s.workouts(); // all history, as before item #6
    final fullSets = await s.allSets();
    final light = await s.workoutDates();
    expect([for (final w in light) '${w.id} ${w.start} ${w.minutes}']..sort(), [for (final w in fullWs) '${w.id} ${w.start} ${w.minutes}']..sort());

    // the week strip, the week streak (long: the last 40 weeks were all kept)
    expect(weekStrip(light, now), weekStrip(fullWs, now));
    final streak = weekStreak(fullWs, now, perWeek: s.perWeekGoal);
    expect(streak, greaterThanOrEqualTo(39));
    expect(weekStreak(light, now, perWeek: s.perWeekGoal), streak);

    // this week and last week against the full report
    final (a, b, _) = weekReports(now, fullWs, fullSets, lib);
    expect(a.workouts, 1, reason: "today's workout");
    expect(b.workouts, greaterThan(0), reason: 'last week, Monday to today');
    final w = await s.weekCounts(now);
    expect([w.workouts, w.sets, w.lastWorkouts, w.lastSets], [a.workouts, a.sets, b.workouts, b.sets]);
    for (final back in [3, 10, 30, 200]) {
      // other days, older weeks too: the same counts
      final t = now.subtract(Duration(days: back));
      final (x, y, _) = weekReports(t, fullWs, fullSets, lib);
      final v = await s.weekCounts(t);
      expect([v.workouts, v.sets, v.lastWorkouts, v.lastSets], [x.workouts, x.sets, y.workouts, y.sets], reason: '$back days back');
    }

    // the home-widget line and the AI's week line, word for word
    final goal = s.perWeekGoal;
    expect((await s.widgetLines(now: now)).week, '${a.workouts} of $goal this week${streak > 0 ? ' · $streak-week streak' : ''}');
    expect(await s.weekLine(), 'This week: ${a.workouts} of $goal workouts, ${a.sets} sets (last week ${b.workouts} workouts, ${b.sets} sets); week streak $streak.');

    // badges: nothing seen, the record seen, all but a few seen: the same new ones as from all sets
    final full = badgesEarned(fullWs, fullSets, lib, perWeek: goal);
    final ids = [for (final x in full) x.id];
    expect(ids, containsAll(['w500', 't1', 'pr', 's26']), reason: '$ids');
    expect([for (final x in await s.badgesNotSeen(light, {})) x.id], ids);
    for (final seen in [
      {'pr'},
      {'pr', 'first', 'w10', 't1'},
      {for (final x in ids) if (x != 's52' && x != 't1' && x != 'w500') x},
    ]) {
      expect([for (final x in await s.badgesNotSeen(light, seen)) if (!seen.contains(x.id)) x.id], [for (final x in ids) if (!seen.contains(x)) x], reason: '$seen');
    }
    expect(await s.repo.liftedKgSince(DateTime(2000)), closeTo(fullSets.where((x) => x.counts).fold<double>(0, (a, x) => a + x.kg * x.reps), 1e-6));

    // the plan's workouts in the newest 500 (the week number), old plan and new
    for (final id in [s.plan!.id, 'old-plan']) {
      expect(await s.repo.finishedOn(id), (await s.repo.history()).where((h) => h.planId == id).length, reason: id);
    }
    expect(s.finishedOnPlan, (await s.repo.history()).where((h) => h.planId == s.plan!.id).length);
    await s.repo.close();
  }, timeout: const Timeout(Duration(minutes: 5)));
}
