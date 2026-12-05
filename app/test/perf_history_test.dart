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

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/reports.dart';
import 'package:workout/domain/stats.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/domain/volume.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/data/past_workouts.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/history_screen.dart';
import 'package:workout/ui/lift_chart.dart';
import 'package:workout/ui/past_workout_ui.dart' show lengthText;
import 'package:workout/ui/reports_screen.dart' show ReportsScreen;
import 'package:workout/ui/theme.dart';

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

/// Wave 3 B (screens with years of history, same rules: about 3x the time after the fix, never under
/// 300 ms), from opening the screen until it shows the numbers. Before -> after the fix: History
/// first build 336 -> 320 ms, one search letter 801 -> 160 ms (it read every workout again, one
/// query each), Reports Year tab 2152 -> 220 ms, the lift chart 113 -> 115 ms (already
/// quick; its budget guards it).
const budgetHistoryMs = 1000;
const budgetSearchMs = 500;
const budgetYearMs = 700;
const budgetChartMs = 400;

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
  Future<AppState> fiveYears({DatabaseFactory? factory}) async {
    final s = await AppState.forTest(await Repo.open('${dir.path}/perf.db', factory: factory ?? databaseFactoryFfi), PackStore(dir.path), lib);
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

  /// Reports as they were worked out before wave 3 B (a copy): each report walks all sets once per
  /// lift, and a year's best month is twelve whole reports. The fast ones must give the same.
  Report oldReportFor(DateTime from, DateTime to, List<Workout> ws, List<SetLog> sets, Library lib, {List<(DateTime, double)> body = const []}) {
    bool inside(DateTime t) => !t.isBefore(from) && t.isBefore(to);
    final w = [for (final x in ws) if (inside(x.start)) x];
    final ids = {for (final x in w) x.id};
    final s = [for (final x in sets) if (x.counts && ids.contains(x.sessionId) && lib.byId(x.exerciseId)?.cardio != true) x];
    final muscles = <String, double>{};
    final count = <String, int>{};
    for (final x in s) {
      count[x.exerciseId] = (count[x.exerciseId] ?? 0) + 1;
      final e = lib.byId(x.exerciseId);
      if (e == null) continue;
      for (final m in setShare(e).entries) {
        muscles[m.key] = (muscles[m.key] ?? 0) + m.value;
      }
    }
    var records = 0;
    final improved = <(Exercise, double)>[];
    for (final id in count.keys) {
      final e = lib.byId(id);
      if (e == null) continue;
      final all = [for (final x in sets) if (x.exerciseId == id) x];
      records += {for (final r in recordHistory(all, e)) if (r.before != null && inside(r.at)) r.session}.length;
      if (e.bodyweight || e.timed || e.assisted) continue;
      final per = seriesOf([for (final x in all) if (x.at != null && inside(x.at!)) x], ChartKind.e1rm);
      if (per.length >= 2) improved.add((e, per.last.v - per.first.v));
    }
    improved.sort((a, b) => b.$2.compareTo(a.$2));
    final done = [for (final e in count.entries) if (lib.byId(e.key) != null) (lib.byId(e.key)!, e.value)]..sort((a, b) => b.$2.compareTo(a.$2));
    final b = [for (final x in body) if (inside(x.$1)) x]..sort((a, c) => a.$1.compareTo(c.$1));
    return Report(from, to,
        workouts: w.length,
        sets: s.length,
        reps: s.fold(0, (a, x) => a + x.reps),
        minutes: w.fold(0, (a, x) => a + x.minutes),
        records: records,
        volume: s.fold(0.0, (a, x) => a + x.kg * x.reps),
        muscles: muscles,
        mostDone: done.take(5).toList(),
        mostImproved: [for (final x in improved) if (x.$2 > 0.05) x].take(5).toList(),
        bodyChange: b.length >= 2 ? b.last.$2 - b.first.$2 : null);
  }

  YearWrap oldYearWrap(int year, List<Workout> ws, List<SetLog> sets, Library lib, {int perWeek = 3}) {
    final r = oldReportFor(DateTime(year), DateTime(year + 1), ws, sets, lib);
    DateTime? best;
    var bestV = 0.0;
    for (var m = 1; m <= 12; m++) {
      final v = oldReportFor(DateTime(year, m), DateTime(year, m + 1), ws, sets, lib).volume;
      if (v > bestV) {
        bestV = v;
        best = DateTime(year, m);
      }
    }
    final inYear = [for (final x in ws) if (x.start.year == year) x];
    return YearWrap(year,
        workouts: r.workouts, records: r.records, longestStreak: longestWeekStreak(inYear, perWeek: perWeek), volume: r.volume, minutes: r.minutes, bestMonth: best, favourite: r.mostDone.isEmpty ? null : r.mostDone.first.$1);
  }

  String said(Report r) => [
        r.workouts, r.sets, r.reps, r.minutes, r.records, r.volume, r.bodyChange, //
        [for (final m in r.muscles.entries) '${m.key}=${m.value}'].join(','),
        [for (final x in r.mostDone) '${x.$1.id}:${x.$2}'].join(','),
        [for (final x in r.mostImproved) '${x.$1.id}:${x.$2}'].join(','),
      ].join(' | ');

  test('five years: History and Reports give the same numbers as the slow way before (wave 3 B)', () async {
    final s = await fiveYears();
    // a few notes, a dumbbell lift (counted twice in History), a paused workout
    final h = await s.repo.history(limit: 100000);
    final some = await s.repo.setsFor(h[3].id);
    await s.repo.updateSetInfo(some.first.id, note: 'Grip slipped');
    await s.repo.db.update('session', {'note': 'Felt strong'}, where: 'id = ?', whereArgs: [h[7].id]);
    await s.repo.logSet(h[5].id, 'db_bench_press', 22.5, 10);
    await s.repo.kvSet('pause:${h[2].id}', jsonEncode({'ms': 600000}));

    // History: every card's line, and what each search finds
    final (rows, paused) = await loadHistory(s);
    final hist = await s.repo.history(limit: 100000);
    expect([for (final r in rows) r.ses.id], [for (final x in hist) x.id]);
    final setsOf = {for (final x in hist) x.id: await s.repo.setsFor(x.id)};
    final oldPaused = await s.repo.pausedMsAll();
    for (final r in rows) {
      final sets = setsOf[r.ses.id]!;
      final ses = r.ses;
      final old = '${sets.length} sets · ${fmtNum(toUnit(sets.fold<double>(0, (a, x) => a + volumeOf(x, s.lib.byId(x.exerciseId))), s.unit))} ${unitLabel(s.unit)} lifted'
          '${ses.finished != null ? ' · ${lengthText(ses.started, ses.finished, oldPaused[ses.id] ?? 0)}' : ''}';
      expect(historyLine(r, s, paused), old, reason: r.ses.id);
      expect(r.volume, sets.fold<double>(0, (a, x) => a + volumeOf(x, s.lib.byId(x.exerciseId))), reason: r.ses.id);
    }
    bool oldMatch(Session ses, List<SetLog> sets, String q) {
      if (q.trim().isEmpty) return true;
      final t = q.trim().toLowerCase();
      return ses.day.name.toLowerCase().contains(t) ||
          ses.note.toLowerCase().contains(t) ||
          fmtDate(ses.started).toLowerCase().contains(t) ||
          sets.any((y) => (s.lib.byId(y.exerciseId)?.name.toLowerCase().contains(t) ?? false) || y.note.toLowerCase().contains(t));
    }

    for (final q in ['', 'bench', 'Squat', ' row ', 'dumbbell', 'mon', 'dec 1', 'grip', 'strong', 'zzz', 'a']) {
      final now = [for (final r in rows) if (historyMatches(r, q, s)) r.ses.id];
      expect(now, [for (final x in hist) if (oldMatch(x, setsOf[x.id]!, q)) x.id], reason: q);
    }

    // Reports: every year's wrap, every month's report and the all-time one
    final ws = await s.workouts(), sets = await s.allSets(), body = [(DateTime.now().subtract(const Duration(days: 400)), 80.0), (DateTime.now().subtract(const Duration(days: 20)), 82.5)];
    final ix = ReportIndex(sets);
    for (final y in {for (final w in ws) w.start.year}) {
      final a = yearWrap(y, ws, sets, lib, perWeek: s.perWeekGoal, ix: ix), b = oldYearWrap(y, ws, sets, lib, perWeek: s.perWeekGoal);
      expect([a.workouts, a.records, a.longestStreak, a.volume, a.minutes, a.bestMonth, a.favourite?.id], [b.workouts, b.records, b.longestStreak, b.volume, b.minutes, b.bestMonth, b.favourite?.id], reason: '$y');
      expect(said(reportFor(DateTime(y), DateTime(y + 1), ws, sets, lib, body: body, ix: ix)), said(oldReportFor(DateTime(y), DateTime(y + 1), ws, sets, lib, body: body)), reason: '$y');
    }
    expect(yearWrap(DateTime.now().year - 2, ws, sets, lib, ix: ix).records, greaterThan(0));
    for (final m in monthsWithWorkouts(ws)) {
      final to = DateTime(m.year, m.month + 1);
      expect(said(reportFor(m, to, ws, sets, lib, ix: ix)), said(oldReportFor(m, to, ws, sets, lib)), reason: '$m');
    }
    final end = DateTime.now().add(const Duration(days: 1));
    expect(said(reportFor(DateTime(2000), end, ws, sets, lib, ix: ix)), said(oldReportFor(DateTime(2000), end, ws, sets, lib)));
    // an index of other sets is not used: the same answer as without one
    final few = sets.take(500).toList();
    expect(said(reportFor(DateTime(2000), end, ws, few, lib, ix: ix)), said(oldReportFor(DateTime(2000), end, ws, few, lib)));
    // the other max formula: the records are worked out again, not kept from the first
    e1rmFormula = 'brzycki';
    try {
      final y = DateTime.now().year - 2;
      expect(said(reportFor(DateTime(y), DateTime(y + 1), ws, sets, lib, ix: ix)), said(oldReportFor(DateTime(y), DateTime(y + 1), ws, sets, lib)));
    } finally {
      e1rmFormula = 'epley';
    }
    await s.repo.close();
  }, timeout: const Timeout(Duration(minutes: 5)));

  /// Pumps until [done] (each round lets the database answer), returns the wall time in ms.
  Future<int> until(WidgetTester t, String what, bool Function() done, {Stopwatch? sw}) async {
    sw ??= Stopwatch()..start();
    var rounds = 0;
    while (!done() && rounds < 400) {
      await t.runAsync(() => Future<void>.delayed(Duration.zero));
      await t.pump(const Duration(milliseconds: 16));
      rounds++;
    }
    expect(done(), isTrue, reason: what);
    print('perf: $what ${sw.elapsedMilliseconds} ms ($rounds rounds)');
    return sw.elapsedMilliseconds;
  }

  testWidgets('five years of history: History, a search keystroke, Reports Year and the lift chart stay quick', (t) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    late AppState s;
    await t.runAsync(() async {
      s = await fiveYears(factory: databaseFactoryFfiNoIsolate);
    });
    final spin = find.byType(CircularProgressIndicator);
    // the parts on their own (printed, to see where the time goes)
    await t.runAsync(() async {
      final h = await timed('History load (two reads)', () => loadHistory(s));
      final rows = (await loadHistory(s)).$1;
      final f = Stopwatch()..start();
      final n = rows.where((r) => historyMatches(r, 'b', s)).length;
      print('perf: History filter one letter ${f.elapsedMilliseconds} ms ($n of ${rows.length})');
      final ws = await s.workouts(), sets = await s.allSets();
      final years = {for (final w in ws) w.start.year};
      await timed('Year tab numbers (${years.length} years, a new index each run)', () async {
        final ix = ReportIndex(sets);
        for (final yr in years) {
          yearWrap(yr, ws, sets, lib, perWeek: s.perWeekGoal, ix: ix);
        }
      });
      print('perf: (history load $h ms)');
    });
    Future<void> clear() async {
      await t.pumpWidget(const SizedBox());
      await t.pump(const Duration(seconds: 1));
    }

    // History: the first build, then one letter typed in its search
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: HistoryScreen(s: s))));
    final history = await until(t, 'History first build', () => spin.evaluate().isEmpty && find.byType(Card).evaluate().isNotEmpty);
    final sw = Stopwatch()..start();
    await t.enterText(find.byType(TextField), 'b');
    await t.pump();
    final search = await until(t, 'History search keystroke', () => spin.evaluate().isEmpty && find.byType(Card).evaluate().isNotEmpty, sw: sw);
    await clear();

    // Reports: open it, then the Year tab
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: ReportsScreen(s: s)));
    await until(t, 'Reports open (Week tab)', () => spin.evaluate().isEmpty && find.byType(Card).evaluate().isNotEmpty);
    final sw2 = Stopwatch()..start();
    await t.tap(find.text('Year'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    final year = await until(t, 'Reports Year tab', () => find.text('${DateTime.now().year} wrapped').evaluate().isNotEmpty, sw: sw2);
    await clear();

    // the lift chart of the most done lift
    final ex = lib.byId(s.plan!.days.first.items.first.exerciseId)!;
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: SingleChildScrollView(child: LiftChart(s: s, e: ex)))));
    final chart = await until(t, 'lift chart load (${ex.id})', () => spin.evaluate().isEmpty && find.byWidgetPredicate((w) => w is CustomPaint && w.painter is ChartPainter).evaluate().isNotEmpty);
    await clear();
    await t.runAsync(() => s.repo.close());

    expect(history, lessThan(budgetHistoryMs));
    expect(search, lessThan(budgetSearchMs));
    expect(year, lessThan(budgetYearMs));
    expect(chart, lessThan(budgetChartMs));
  }, timeout: const Timeout(Duration(minutes: 5)));
}
