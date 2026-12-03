import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/backup.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/explain.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/progression.dart';
import 'package:workout/domain/reports.dart';
import 'package:workout/domain/stats.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/settings_screen.dart';
import 'package:workout/ui/theme.dart';
import 'package:workout/ui/today_screen.dart';

/// Batch E of "do them all" (user 2026-12-03, work/BRIEF-ALL-2026-12-03.md): staying with it
/// (work/RESEARCH-2026-12-03.md section 3, items #2-#10).
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  final bench = lib.byId('bench_press')!;
  final pullUp = lib.byId('pull_up')!;
  const benchItem = PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90);
  final noBody = Profile(goal: Goal.both, days: 3, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg);

  tearDown(() => progressRules = const ProgressRules());

  Future<void> settle(WidgetTester t, [int n = 8]) async {
    for (var i = 0; i < n; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  void phone(WidgetTester t) {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  Future<AppState> app({List<PlanItem> items = const [benchItem]}) async {
    final dir = Directory.systemTemp.createTempSync('batche');
    final s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
    s.sounds.muted = true;
    await s.saveProfile(noBody);
    await s.usePlan(Plan(name: 'Test', source: 'mine', days: [PlanDay(name: 'Day 1', items: items)]));
    return s;
  }

  Future<AppState> appT(WidgetTester t, {List<PlanItem> items = const [benchItem]}) async {
    late AppState s;
    await t.runAsync(() async => s = await app(items: items));
    return s;
  }

  /// One finished workout of bench: 3 sets at [kg] × [reps], moved [daysAgo] back.
  Future<void> workout(AppState s, double kg, int reps, {int daysAgo = 0}) async {
    final ses = await s.startWorkout();
    for (var i = 0; i < 3; i++) {
      await s.repo.logSet(ses.id, 'bench_press', kg, reps, slot: 'bench_press');
    }
    await s.finishWorkout();
    if (daysAgo > 0) {
      final t = DateTime.now().subtract(Duration(days: daysAgo));
      await s.repo.db.update('session', {'started': t.millisecondsSinceEpoch, 'finished': t.add(const Duration(minutes: 40)).millisecondsSinceEpoch}, where: 'id = ?', whereArgs: [ses.id]);
      await s.repo.db.update('set_log', {'at': t.millisecondsSinceEpoch}, where: 'session_id = ?', whereArgs: [ses.id]);
    }
  }

  /// Bench last done [days] ago at [kg]: one workout then, and the lift's state dated then.
  Future<AppState> awayFor(WidgetTester t, int days, double kg) async {
    final s = await appT(t);
    await t.runAsync(() async {
      await workout(s, kg, 8, daysAgo: days);
      await s.repo.saveLift(LiftState(exerciseId: 'bench_press', workKg: kg, updated: DateTime.now().subtract(Duration(days: days))));
      await s.reload();
    });
    return s;
  }

  Future<(double?, int, String?)> target(WidgetTester t, AppState s) async {
    late (double?, int, String?) r;
    await t.runAsync(() async {
      await s.startWorkout();
      final it = s.session!.day.items[0];
      final tg = await s.targetFor(it);
      r = (tg.kg, it.sets, tg.why);
    });
    return r;
  }

  // ---------- #2: Welcome back ----------
  group('#2 welcome back', () {
    testWidgets('after 30 days: the card says the days, 20% lighter and the old weight; "Not lighter" starts at the old weight', (t) async {
      final s = await awayFor(t, 30, 100);
      expect(s.welcomeBack, isNotNull);
      expect(s.welcomeBack!.days, 30);
      expect(s.welcomeBack!.pct, 20);
      expect(s.welcomeBack!.old.single.$2, 100);
      expect(s.messageCard, 'back');
      phone(t);
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: ListenableBuilder(listenable: s, builder: (c, _) => TodayScreen(s: s)))));
      await settle(t);
      expect(find.byKey(const Key('welcomeBackCard')), findsOneWidget);
      expect(find.textContaining('30 days since your last workout'), findsOneWidget);
      expect(find.textContaining('20% lighter'), findsOneWidget);
      expect(find.textContaining('Bench press 100 kg'), findsOneWidget);
      await t.tap(find.byKey(const Key('notLighter')));
      await settle(t);
      expect(find.byKey(const Key('welcomeBackCard')), findsNothing);
      expect(s.back['bench_press']?['off'], isTrue);
      final tg = await target(t, s);
      expect(tg.$1, closeTo(100, 0.1), reason: 'not lighter');
      expect(tg.$2, 3, reason: 'no set fewer either');
      await t.runAsync(() async {
        await s.throwAwayWorkout();
        await s.reload();
      });
      expect(s.welcomeBack, isNull, reason: 'put away until the next long break');
      await close(t);
    });

    testWidgets('9 days away: no card; OK puts it away without changing the weights', (t) async {
      final s = await awayFor(t, 9, 100);
      expect(s.welcomeBack, isNull);
      final s2 = await awayFor(t, 12, 100);
      expect(s2.welcomeBack!.pct, 0, reason: 'under 2 weeks: no cut, the card only says hello');
      await t.runAsync(() => s2.hideWelcomeBack());
      expect(s2.welcomeBack, isNull);
      expect(s2.back['bench_press'], isNull);
    });

    test('one message card at a time: welcome back, then a missed day, then week 1, then the recap', () async {
      final s = await app();
      expect(s.messageCard, isNull);
      s.recapCard = (key: '2026-11', title: 'November 2026', from: DateTime(2026, 11), to: DateTime(2026, 12), workouts: 5);
      expect(s.messageCard, 'recap');
      s.week1Card = (workouts: 2, sets: 10);
      expect(s.messageCard, 'week1');
      s.missedCard = true;
      expect(s.messageCard, 'missed');
      s.welcomeBack = (days: 12, pct: 0, planned: false, old: const <(String, double)>[], lastId: 'x');
      expect(s.messageCard, 'back');
    });
  });

  // ---------- #3: weeks away ----------
  group('#3 weeks away', () {
    final now = DateTime(2026, 12, 3); // a Thursday
    final wk0 = weekOf(now);
    DateTime wk(int n) => addDays(wk0, 7 * n);
    final ws = [for (final n in [0, -1, -3]) Workout('w$n', addDays(wk(n), 1), 40)];

    test('an away week neither breaks the streak nor counts towards it', () {
      expect(weekStreak(ws, now, perWeek: 1), 2);
      expect(weekStreak(ws, now, perWeek: 1, away: {wk(-2)}), 3, reason: 'the gap was a holiday');
      expect(weekStreak(ws, now, perWeek: 1, away: {wk(-1)}), 1, reason: 'a week away does not count, even with a workout in it');
      expect(longestWeekStreak(ws, perWeek: 1), 2);
      expect(longestWeekStreak(ws, perWeek: 1, away: {wk(-2)}), 3);
      expect(weekStreak(ws, now, perWeek: 1, away: {wk(0)}), 1, reason: 'this week away: last week still counts');
    });

    test('a planned break is cut one step less', () {
      expect(AppState.backShare(20), closeTo(0.9, 1e-9));
      expect(AppState.backShare(20, planned: true), closeTo(1.0, 1e-9));
      expect(AppState.backShare(30, planned: true), closeTo(0.9, 1e-9));
      expect(AppState.backShare(70, planned: true), closeTo(0.8, 1e-9));
      expect(AppState.backShare(5, planned: true), 1.0);
    });

    testWidgets('marked away: kept, read back, in the backup, and the ramp after it starts at 90% instead of 80%', (t) async {
      final s = await awayFor(t, 30, 100);
      await t.runAsync(() async {
        await s.setAway(DateTime.now().subtract(const Duration(days: 14)), true);
        await s.reload();
      });
      expect(s.awayWeeks, contains(weekOf(DateTime.now().subtract(const Duration(days: 14)))));
      expect(s.welcomeBack!.planned, isTrue);
      expect(s.welcomeBack!.pct, 10);
      expect(exportKvRows([{'k': 'away_weeks', 'v': '[]'}], body: false), hasLength(1), reason: 'travels with the backup');
      final tg = await target(t, s);
      expect(tg.$1, closeTo(90, 1.3));
      expect(tg.$3, contains('planned break'));
      await t.runAsync(() async {
        await s.throwAwayWorkout();
        await s.setAway(DateTime.now().subtract(const Duration(days: 14)), false);
      });
      expect(s.awayWeeks, isEmpty);
    });

    testWidgets('Today: "Weeks away" in the menu opens the sheet; a tap marks this week', (t) async {
      final s = await appT(t);
      phone(t);
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: ListenableBuilder(listenable: s, builder: (c, _) => TodayScreen(s: s)))));
      await settle(t);
      await t.tap(find.byType(PopupMenuButton<String>));
      await settle(t);
      await t.tap(find.text('Weeks away (holiday, ill)'));
      await settle(t);
      await t.tap(find.text('This week'));
      await settle(t);
      expect(s.awayWeeks, {weekOf(DateTime.now())});
      final saved = (await t.runAsync(() => s.repo.kvGet('away_weeks')))!;
      expect(jsonDecode(saved), [AppState.dateKey(weekOf(DateTime.now()))]);
      await close(t);
    });
  });

  // ---------- #4: plateau advice ----------
  group('#4 plateau advice', () {
    final now = DateTime(2026, 12, 3);
    const st = Stall(5, 4);
    List<SetLog> benchSets(int perWeek) => [
          for (var w = 0; w < 4; w++)
            for (var i = 0; i < perWeek; i++) SetLog(id: '$w-$i', sessionId: 's$w', exerciseId: 'bench_press', kg: 80, reps: 8, at: now.subtract(Duration(days: 7 * w + 1)))
        ];

    test('falling body weight: holding strength is a win', () {
      final body = [(now.subtract(const Duration(days: 35)), 86.0), (now.subtract(const Duration(days: 20)), 84.5), (now.subtract(const Duration(days: 2)), 83.0)];
      final c = stallCause(bench, body: body, recent: benchSets(12), lib: lib, profile: noBody, now: now);
      expect(c.bodyDown, closeTo(3, 0.01));
      expect(stallAdvice(bench, st, cause: c), contains('holding your strength while you lose weight is a win'));
    });

    test('too few weekly sets for the muscle: add a set; enough: the usual advice', () {
      final low = stallCause(bench, body: const [], recent: benchSets(3), lib: lib, profile: noBody, now: now);
      expect(low.muscle, 'chest');
      expect(stallAdvice(bench, st, cause: low), contains('add a set to Bench press'));
      final ok = stallCause(bench, body: const [], recent: benchSets(14), lib: lib, profile: noBody, now: now);
      expect(ok.muscle, isNull);
      expect(stallAdvice(bench, st, cause: ok), contains('Try a variation for 4 weeks'));
      final flat = [(now.subtract(const Duration(days: 30)), 80.0), (now, 79.6)];
      expect(stallCause(bench, body: flat, recent: benchSets(14), lib: lib, profile: noBody, now: now).bodyDown, isNull, reason: 'a small wobble is no drop');
    });

    testWidgets('one tap: a lighter week for this lift, 90%, and its weight does not move', (t) async {
      final s = await appT(t);
      await t.runAsync(() async {
        await s.repo.saveLift(LiftState(exerciseId: 'bench_press', workKg: 100, updated: DateTime.now().subtract(const Duration(days: 3))));
        await s.lighterWeek('bench_press');
      });
      expect(s.light['bench_press'], 1, reason: 'the lift is on 1 day of the plan');
      final tg = await target(t, s);
      expect(tg.$1, closeTo(90, 1.3));
      expect(tg.$3, contains('Lighter week'));
      await t.runAsync(() async {
        for (var i = 0; i < 3; i++) {
          await s.repo.logSet(s.session!.id, 'bench_press', tg.$1!, 10, slot: 'bench_press'); // the top of the range
        }
        await s.finishWorkout();
      });
      expect(s.light, isEmpty);
      expect((await t.runAsync(() => s.repo.lift('bench_press')))!.workKg, 100, reason: 'progress stays where it was');
      final next = await target(t, s);
      expect(next.$1, closeTo(100, 0.1));
    });
  });

  // ---------- #5: "been a while" ----------
  group('#5 been a while', () {
    test('10 days after the last workout at the reminder time; an away week moves it; off by default', () {
      final last = DateTime(2026, 12, 1, 10);
      final now = DateTime(2026, 12, 3);
      expect(AppState.beenAWhileAt(last, 17 * 60 + 30, const {}, now), DateTime(2026, 12, 11, 17, 30));
      expect(AppState.beenAWhileAt(last, 17 * 60 + 30, {DateTime(2026, 12, 7)}, now), DateTime(2026, 12, 14, 17, 30), reason: 'not on a holiday');
      expect(AppState.beenAWhileAt(last, 17 * 60 + 30, const {}, DateTime(2026, 12, 12)), isNull, reason: 'already past');
      expect(AppState.beenAWhileAt(null, 17 * 60 + 30, const {}, now), isNull);
      expect(const Settings().beenAWhile, isFalse);
    });

    testWidgets('its own switch in Settings → Reminders, found by the search', (t) async {
      final s = await appT(t);
      phone(t);
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: SettingsScreen(s: s))));
      await settle(t);
      await t.enterText(find.byType(TextField).first, 'been a while');
      await settle(t);
      await t.tap(find.text('Reminders'));
      await settle(t);
      final sw = find.byKey(const Key('beenAWhileSwitch'));
      await t.scrollUntilVisible(sw, 200, scrollable: find.byType(Scrollable).last);
      expect(t.widget<SwitchListTile>(sw).value, isFalse);
      await t.tap(sw);
      await settle(t);
      expect(s.settings.beenAWhile, isTrue);
      await close(t);
    });
  });

  // ---------- #6: looking back ----------
  test('#6: where you started and this time last year, by each workout\'s best set', () {
    final now = DateTime(2026, 12, 3);
    SetLog x(String ses, int daysAgo, double kg, int reps) => SetLog(id: '$ses$kg$reps', sessionId: ses, exerciseId: 'bench_press', kg: kg, reps: reps, at: now.subtract(Duration(days: daysAgo)));
    final sets = [x('a', 500, 40, 10), x('a', 500, 42, 3), x('b', 370, 60, 8), x('b', 370, 50, 10), x('c', 2, 80, 8)];
    final l = lookBack(sets, now);
    expect((l.first!.kg, l.first!.reps), (40, 10), reason: '40×10 beats 42×3 by est. 1-rep max');
    expect((l.yearAgo!.kg, l.yearAgo!.reps), (60, 8));
    final young = lookBack([x('a', 10, 40, 10), x('c', 2, 45, 10)], now);
    expect(young.first, isNull, reason: 'too new to look back on');
    expect(young.yearAgo, isNull);
  });

  // ---------- #7: the recap card ----------
  testWidgets('#7: a closed month with 3+ workouts brings its recap card to Today, once; January brings the year', (t) async {
    final s = await appT(t);
    await t.runAsync(() async {
      for (final d in [3, 4, 5]) {
        await workout(s, 60, 8);
        final day = DateTime(2026, 11, d * 3, 18);
        await s.repo.db.update('session', {'started': day.millisecondsSinceEpoch, 'finished': day.add(const Duration(minutes: 40)).millisecondsSinceEpoch}, where: 'started > ?', whereArgs: [DateTime(2026, 11, 30).millisecondsSinceEpoch]);
      }
    });
    final dec = (await t.runAsync(() => s.recapDue(DateTime(2026, 12, 5))))!;
    expect(dec!.title, 'November 2026');
    expect(dec.workouts, 3);
    expect(await t.runAsync(() => s.recapDue(DateTime(2026, 12, 12))), isNull, reason: 'only the first 10 days');
    final jan = (await t.runAsync(() => s.recapDue(DateTime(2027, 1, 4))))!;
    expect(jan!.title, '2026');
    s.welcomeBack = null;
    s.recapCard = dec;
    phone(t);
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: ListenableBuilder(listenable: s, builder: (c, _) => TodayScreen(s: s)))));
    await settle(t);
    expect(find.byKey(const Key('recapCard')), findsOneWidget);
    expect(find.text('November 2026 done'), findsOneWidget);
    await t.tap(find.byTooltip('Put away'));
    await settle(t);
    expect(find.byKey(const Key('recapCard')), findsNothing);
    expect(await t.runAsync(() => s.recapDue(DateTime(2026, 12, 5))), isNull, reason: 'once');
    await close(t);
  });

  // ---------- #8: badges ----------
  test('#8: "Came back", "1 year of training", "Every month of <year>"', () {
    Workout w(DateTime d) => Workout('${d.millisecondsSinceEpoch}', d, 40);
    final year = [for (var m = 1; m <= 12; m++) w(DateTime(2025, m, 10))];
    expect(stayingBadges(year).map((b) => b.id), ['back', 'months_2025'], reason: 'monthly workouts are 3+ weeks apart: a come-back; Jan 10 to Dec 10 is not a year');
    final ids = stayingBadges([...year, w(DateTime(2026, 1, 12))]).map((b) => b.id).toSet();
    expect(ids, containsAll(['y1', 'months_2025']));
    final weekly = [for (var i = 0; i < 10; i++) w(DateTime(2026, 1, 5 + 7 * i))];
    expect(stayingBadges(weekly), isEmpty);
    final all = badgesFrom([...weekly, w(DateTime(2026, 5, 1))], liftedKg: 0, record: false, tops: const {});
    expect(all.map((b) => b.name), contains('Came back'));
  });

  // ---------- #9: records in the finish summary ----------
  group('#9 finish summary records', () {
    final t0 = DateTime(2026, 11, 1);
    SetLog x(String ses, double kg, int reps, {String ex = 'bench_press'}) => SetLog(sessionId: ses, exerciseId: ex, kg: kg, reps: reps, at: t0);
    final before = [x('a', 80, 5), x('a', 80, 5), x('a', 80, 5), x('b', 60, 8), x('b', 60, 8)];

    test('no new max, but more reps at a weight and more lifted: both named', () {
      final l = workoutRecordLines(bench, before, [x('n', 60, 10), x('n', 60, 10), x('n', 60, 10), x('n', 60, 9)], Unit.kg);
      expect(l, ['Bench press: 10 reps at 60 kg, your most at that weight', 'Bench press: most lifted in one workout, 2340 kg']);
    });

    test('a new max: est. 1RM, or in Simple mode the heaviest yet; nothing the first time', () {
      expect(workoutRecordLines(bench, before, [x('n', 90, 5)], Unit.kg).single, startsWith('Bench press: est. 1RM'));
      expect(workoutRecordLines(bench, before, [x('n', 90, 5)], Unit.kg, simple: true).single, 'Bench press: heaviest yet, 90 kg');
      expect(workoutRecordLines(bench, const [], [x('n', 90, 5)], Unit.kg), isEmpty);
    });

    test('bodyweight lifts: most reps in a set, else in a workout', () {
      final b = [x('a', 0, 8, ex: 'pull_up'), x('a', 0, 6, ex: 'pull_up')];
      expect(workoutRecordLines(pullUp, b, [x('n', 0, 9, ex: 'pull_up')], Unit.kg), ['${pullUp.name}: most reps in a set, 9']);
      expect(workoutRecordLines(pullUp, b, [x('n', 0, 8, ex: 'pull_up'), x('n', 0, 8, ex: 'pull_up')], Unit.kg), ['${pullUp.name}: most reps in one workout, 16']);
    });
  });

  // ---------- #10: strength against body weight ----------
  test('#10: strength as % of where each lift started, against the month\'s body weight', () {
    SetLog x(String ex, DateTime at, double kg, int reps) => SetLog(sessionId: '$at', exerciseId: ex, kg: kg, reps: reps, at: at);
    final rows = strengthVsBody({
      'bench_press': [x('bench_press', DateTime(2026, 9, 5), 60, 1), x('bench_press', DateTime(2026, 10, 5), 66, 1)],
      'back_squat': [x('back_squat', DateTime(2026, 9, 6), 100, 1), x('back_squat', DateTime(2026, 10, 6), 100, 1)],
    }, [(DateTime(2026, 9, 1), 90.0), (DateTime(2026, 9, 20), 88.0), (DateTime(2026, 10, 1), 86.0)], heaviest: true);
    expect(rows.length, 2);
    expect(rows[0].$2, closeTo(100, 1e-9));
    expect(rows[1].$2, closeTo(105, 1e-9), reason: 'bench +10 %, squat +0 %: 105 on average');
    expect(rows[0].$3, closeTo(89, 1e-9));
    expect(rows[1].$3, closeTo(86, 1e-9));
  });

  test('the Reminders section the README names is real', () {
    final readme = File('../README.md').readAsStringSync();
    expect(readme, contains('Settings → Reminders, off by default'));
    expect(File('lib/ui/settings_screen.dart').readAsStringSync(), contains("'Reminders',"));
  });
}
