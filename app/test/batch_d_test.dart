import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/explain.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/progression.dart';
import 'package:workout/domain/stats.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/coaching_screen.dart';
import 'package:workout/ui/lift_chart.dart';
import 'package:workout/ui/log_screen.dart';
import 'package:workout/ui/setup_screen.dart';
import 'package:workout/ui/theme.dart';
import 'package:workout/ui/today_screen.dart';
import 'package:workout/ui/widgets.dart';

/// Batch D of "do them all" (user 2026-12-03, work/BRIEF-ALL-2026-12-03.md): a beginner's first
/// two weeks (work/RESEARCH-2026-12-03.md section 2, all 11 items).
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  final bench = lib.byId('bench_press')!;
  const benchItem = PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90);
  final noBody = Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg);

  setUp(() => restDimAfter = const Duration(hours: 1)); // no dark rest screen mid-test
  tearDown(() {
    restDimAfter = const Duration(seconds: 8);
    progressRules = const ProgressRules();
  });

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

  Finder downList() => find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;

  /// An app with [p] and a plan of [items] (none: no profile, no plan, as on a new phone).
  Future<AppState> app({Profile? p, List<PlanItem>? items, int days = 1}) async {
    final dir = Directory.systemTemp.createTempSync('batchd');
    final s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
    s.sounds.muted = true;
    if (p != null) await s.saveProfile(p);
    if (items != null) await s.usePlan(Plan(name: 'Test', source: 'mine', days: [for (var i = 0; i < days; i++) PlanDay(name: 'Day ${i + 1}', items: items)]));
    return s;
  }

  Future<AppState> appT(WidgetTester t, {Profile? p, List<PlanItem>? items, int days = 1}) async {
    late AppState s;
    await t.runAsync(() async => s = await app(p: p, items: items, days: days));
    return s;
  }

  /// One workout of [it]: [n] sets at [kg] × [reps], an optional catch-up answer, finished.
  Future<void> workout(AppState s, double kg, int reps, {String? answer, PlanItem it = benchItem}) async {
    await s.startWorkout();
    for (var i = 0; i < it.sets; i++) {
      await s.repo.logSet(s.session!.id, it.exerciseId, kg, reps, slot: liftKey(it));
    }
    if (answer != null) await s.answerCatchUp(liftKey(it), answer);
    await s.finishWorkout();
  }

  // ---------- #1, #2, #6: setup ----------
  group('setup', () {
    testWidgets('#1/#6: "New to lifting?" comes first, Skip waits for it; "Yes, new" = 3 days, Machine starter, Simple mode', (t) async {
      phone(t);
      final s = await appT(t);
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: SetupScreen(s: s, firstRun: true)));
      await settle(t);
      expect(find.text('New to lifting?'), findsOneWidget);
      expect(t.widget<OutlinedButton>(find.ancestor(of: find.text('Skip: use the defaults'), matching: find.byType(OutlinedButton))).onPressed, isNull, reason: 'Skip must not go round the question');
      await t.tap(find.text('Yes, new'));
      await settle(t);
      expect(find.textContaining('Machine starter'), findsWidgets);
      await t.tap(find.byKey(const Key('skipSetup')));
      await settle(t, 20);
      expect(s.profile!.experience, 'new');
      expect(s.profile!.days, 3);
      expect(s.plan!.program?.id, 'machine_starter');
      expect(s.settings.simple, isTrue, reason: 'Simple mode on for a new lifter');
      expect(s.startDay, isNotNull, reason: 'the first weeks count from the setup day');
      await close(t);
    });

    testWidgets('#2/#6: body weight and sex up front; "Up to 2 years" keeps 4 days, the built-in plan and Simple mode off', (t) async {
      phone(t);
      final s = await appT(t);
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: SetupScreen(s: s, firstRun: true)));
      await settle(t);
      await t.tap(find.text('Up to 2 years'));
      await settle(t);
      expect(find.byKey(const Key('bodyWeight')), findsOneWidget, reason: 'not hidden under More choices');
      await t.scrollUntilVisible(find.text('kg'), 200, scrollable: downList());
      await t.tap(find.text('kg')); // the test's phone may be in pounds
      await settle(t);
      await t.scrollUntilVisible(find.byKey(const Key('bodyWeight')), -200, scrollable: downList());
      expect(find.text('Rather not say'), findsOneWidget);
      await t.enterText(find.byKey(const Key('bodyWeight')), '80');
      await settle(t);
      await t.scrollUntilVisible(find.byKey(const Key('makePlan')), 300, scrollable: downList());
      await t.tap(find.byKey(const Key('makePlan')));
      await settle(t, 20);
      expect(s.profile!.bodyKg, 80);
      expect(s.profile!.days, 4);
      expect(s.plan!.program, isNull);
      expect(s.settings.simple, isFalse);
      // "Rather not say": half-way between the two guesses (80 × 0.5 × 0.85 × 1.25 = 42.5)
      expect(s.startGuess(lib.byId('back_squat')!), 42.5);
      await t.runAsync(() => s.saveProfile(s.profile!.copyWith(sex: 'm')));
      expect(s.startGuess(lib.byId('back_squat')!), 50);
      await close(t);
    });

    testWidgets('an existing install: the setup from Settings has no new question, and the old guess stays', (t) async {
      phone(t);
      final s = await appT(t, p: noBody.copyWith(bodyKg: 80), items: const [benchItem]);
      expect(s.startDay, isNull, reason: 'set up before batch D');
      expect(s.startGuess(lib.byId('back_squat')!), 50, reason: 'no sex given: the guess it always had');
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: SetupScreen(s: s)));
      await settle(t);
      expect(find.text('New to lifting?'), findsNothing);
      await t.scrollUntilVisible(find.byKey(const Key('makePlan')), 300, scrollable: downList());
      expect(t.widget<FilledButton>(find.byKey(const Key('makePlan'))).onPressed, isNotNull);
      await close(t);
    });
  });

  // ---------- #3: anchors ----------
  test('#3: no guess on a new install: the empty bar, near the lightest pin; nothing for dumbbells or assisted', () async {
    final s = await app(p: noBody, items: const [benchItem]);
    PlanItem it(String id) => PlanItem(exerciseId: id, sets: 3, repLow: 10, repHigh: 12, restSec: 60);
    expect((await s.targetFor(it('bench_press'))).kg, isNull, reason: 'an older install keeps "Pick weight"');
    await s.markStart();
    final b = await s.targetFor(it('bench_press'));
    expect(b.kg, 20);
    expect(b.why, contains('Start with the empty bar (20 kg)'));
    final m = await s.targetFor(it('leg_extension'));
    expect(m.kg, 5);
    expect(m.why, contains('Start near the lightest pin'));
    expect((await s.targetFor(it('triceps_pushdown'))).kg, 5);
    expect((await s.targetFor(it('db_curl'))).kg, isNull);
    expect((await s.targetFor(it('assisted_pull_up'))).kg, isNull, reason: 'the lightest pin is the most help there is not');
    await s.saveProfile(s.profile!.copyWith(unit: Unit.lb));
    expect((await s.targetFor(it('bench_press'))).why, contains('(45 lb)'));
  });

  // ---------- #4: catch-up ----------
  group('#4 catch-up', () {
    List<SetLog> sets(double kg, int reps) => [for (var i = 0; i < 3; i++) SetLog(exerciseId: 'bench_press', kg: kg, reps: reps)];
    test('the rule: Easy 2 steps (3 at the top of the range), Hard no jump, Good and assisted unchanged', () {
      final st = LiftState(exerciseId: 'bench_press', workKg: 42.5);
      expect(catchUpNext(st, bench, sets(40, 10), 'easy', Unit.kg, repLow: 8, repHigh: 10)!.workKg, 47.5);
      expect(catchUpNext(st, bench, sets(40, 9), 'easy', Unit.kg, repLow: 8, repHigh: 10)!.workKg, 45);
      expect(catchUpNext(st, bench, sets(40, 7), 'easy', Unit.kg, repLow: 8, repHigh: 10), isNull, reason: 'a short set was not easy');
      expect(catchUpNext(st, bench, sets(40, 10), 'hard', Unit.kg, repLow: 8, repHigh: 10)!.workKg, 40);
      expect(catchUpNext(st, bench, sets(40, 10), 'good', Unit.kg, repLow: 8, repHigh: 10), isNull);
      final assisted = lib.byId('assisted_pull_up')!;
      expect(catchUpNext(st, assisted, sets(40, 10), 'easy', Unit.kg, repLow: 8, repHigh: 10), isNull, reason: 'less help is the progress there');
    });

    test('the first 3 workouts ask; Easy jumps at the finish, Hard holds, the 4th asks no more', () async {
      final s = await app(p: noBody, items: const [benchItem]);
      await s.startWorkout();
      expect(await s.catchUpDue(benchItem), isTrue);
      await s.throwAwayWorkout();
      await workout(s, 40, 10, answer: 'easy');
      expect((await s.repo.lift('bench_press'))!.workKg, 47.5, reason: '40 + 3 steps, not the usual + 1');
      expect(s.programNotes.join(), contains('felt easy'));
      await workout(s, 47.5, 10, answer: 'hard');
      expect((await s.repo.lift('bench_press'))!.workKg, 47.5, reason: 'Hard: no jump');
      await workout(s, 47.5, 10, answer: 'good');
      expect((await s.repo.lift('bench_press'))!.workKg, 50, reason: 'Good: the usual rule');
      await s.startWorkout();
      expect(await s.catchUpDue(benchItem), isFalse, reason: 'three workouts done');
    });

    test('never with the switch off, a return ramp, Keep my weights, a bad day, or an assisted lift', () async {
      final s = await app(p: noBody, items: const [benchItem]);
      await s.startWorkout();
      await s.saveSettings(s.settings.copyWith(catchUp: false));
      expect(await s.catchUpDue(benchItem), isFalse);
      await s.saveSettings(s.settings.copyWith(catchUp: true));
      s.back = {'bench_press': {'pre': 60.0, 'f': 0.8, 'away': 30, 'from': s.session!.id}};
      expect(await s.catchUpDue(benchItem), isFalse, reason: 'the return ramp has its own climb');
      s.back = {};
      expect(await s.catchUpDue(benchItem), isTrue);
      expect(await s.catchUpDue(const PlanItem(exerciseId: 'assisted_pull_up', sets: 3, repLow: 8, repHigh: 10, restSec: 90)), isFalse);
      progressRules = ProgressRules(scheme: const {'bench_press': 'keep'});
      expect(await s.catchUpDue(benchItem), isFalse);
      progressRules = const ProgressRules();
      // a bad day: the answer is kept but nothing jumps
      for (var i = 0; i < 3; i++) {
        await s.repo.logSet(s.session!.id, 'bench_press', 40, 10);
      }
      await s.answerCatchUp('bench_press', 'easy');
      await s.finishWorkout(excuse: true);
      expect((await s.repo.lift('bench_press'))!.workKg, lessThan(47.5));
    });

    testWidgets('the card after the lift\'s last set: Easy is saved with the workout', (t) async {
      final s = await appT(t, p: noBody, items: const [PlanItem(exerciseId: 'bench_press', sets: 1, repLow: 8, repHigh: 10, restSec: 90)]);
      await t.runAsync(() async {
        await s.startWorkout();
        await s.repo.logSet(s.session!.id, 'bench_press', 40, 10);
        await s.finishWorkout();
        await s.startWorkout();
      });
      phone(t);
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: LogScreen(s: s)));
      await settle(t);
      expect(find.byKey(const Key('catchUpCard')), findsNothing);
      await t.tap(find.text('Done set'));
      await settle(t, 12);
      await t.dragUntilVisible(find.byKey(const Key('catchUpCard')), downList(), const Offset(0, -200));
      await t.drag(downList(), const Offset(0, -300)); // clear of the bottom bar
      await settle(t);
      expect(find.text('How did ${bench.name} feel?'), findsOneWidget);
      await t.tap(find.byKey(const Key('catchUp-easy')));
      await settle(t);
      expect(s.catchUps['bench_press'], 'easy');
      expect(find.byKey(const Key('catchUpCard')), findsNothing);
      // the answer survives a killed app
      await t.runAsync(() => s.reload());
      expect(s.catchUps['bench_press'], 'easy');
      await close(t);
    });
  });

  // ---------- #5: Simple mode words ----------
  testWidgets('#5: Simple mode opens charts on the heaviest weight and leaves "est. 1-rep max" out of records', (t) async {
    expect(defaultChartKind(bench), ChartKind.e1rm);
    expect(defaultChartKind(bench, simple: true), ChartKind.heaviest);
    expect(defaultChartKind(lib.byId('assisted_pull_up')!, simple: true), ChartKind.heaviest);
    final s = await appT(t, p: noBody, items: const [benchItem]);
    await t.runAsync(() async {
      await workout(s, 40, 10);
      await s.saveSettings(s.settings.copyWith(simple: true));
    });
    final sets = (await t.runAsync(() => s.repo.setsOf('bench_press')))!;
    phone(t);
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: ListView(children: [LiftRecords(s: s, e: bench, sets: sets)]))));
    await settle(t);
    expect(find.text('Est. 1-rep max'), findsNothing);
    expect(find.text('Heaviest'), findsOneWidget);
    expect(find.text('Best set'), findsOneWidget);
    await close(t);
  });

  // ---------- #7: day-ordered tips ----------
  testWidgets('#7: the first 14 days have their own tips in order, also in Simple mode; older installs keep the tip of the day', (t) async {
    expect(firstTips.length, 14);
    expect(firstTips.first, contains('Start light'));
    final s = await appT(t, p: noBody, items: const [benchItem]);
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(simple: true)));
    phone(t);
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: TipCard(s: s))));
    await settle(t);
    expect(find.byKey(const Key('tipCard')), findsNothing, reason: 'an older install in Simple mode: no tips, as before');
    await t.runAsync(() => s.markStart());
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: TipCard(s: s))));
    await settle(t);
    expect(find.text('Tip for day 1'), findsOneWidget);
    expect(find.text(firstTips.first), findsOneWidget);
    s.startDay = s.startDay!.subtract(const Duration(days: 6));
    expect(s.firstTip, firstTips[6]);
    s.startDay = s.startDay!.subtract(const Duration(days: 8));
    expect(s.firstTip, isNull, reason: 'day 15: the tip of the day again');
    await close(t);
  });

  // ---------- #8, #9: first-week cards ----------
  group('#8/#9 first weeks', () {
    final today = DateTime(2026, 12, 10); // a Thursday
    test('a missed planned day: set weekdays, or a gap longer than the plan\'s rhythm; never once trained since', () {
      bool missed({required DateTime start, List<DateTime> w = const [], List<int> days = const [], int per = 3}) =>
          AppState.missedPlannedDay(start: start, today: today, workouts: w, weekdays: days, perWeek: per);
      // Mon/Wed/Fri, set up on Monday the 7th: Wednesday the 9th passed with nothing
      expect(missed(start: DateTime(2026, 12, 7), days: [1, 3, 5]), isTrue);
      expect(missed(start: DateTime(2026, 12, 7), w: [DateTime(2026, 12, 9, 18)], days: [1, 3, 5]), isFalse, reason: 'Wednesday was done');
      expect(missed(start: DateTime(2026, 12, 9), days: [1, 3, 5]), isFalse, reason: 'the setup day itself does not count');
      expect(missed(start: DateTime(2026, 12, 7), w: [DateTime(2026, 12, 10, 7)], days: [1, 3, 5]), isFalse, reason: 'trained today');
      // no weekdays, 3 a week: more than 4 days with nothing
      expect(missed(start: DateTime(2026, 12, 5)), isTrue);
      expect(missed(start: DateTime(2026, 12, 7)), isFalse);
      expect(missed(start: DateTime(2026, 12, 1), w: [DateTime(2026, 12, 8)]), isFalse);
    });

    testWidgets('the cards on Today on a new install, once each; never on an older install', (t) async {
      final s = await appT(t, p: noBody, items: const [benchItem]);
      await t.runAsync(() async {
        await workout(s, 40, 10);
        await s.reload();
      });
      expect(s.week1Card, isNull, reason: 'an older install (no setup day)');
      await t.runAsync(() async {
        final n = DateTime.now();
        await s.repo.kvSet('start_day', AppState.dateKey(DateTime(n.year, n.month, n.day).subtract(const Duration(days: 2))));
        await s.reload();
      });
      expect(s.week1Card, isNotNull, reason: 'the plan has 1 day a week and it was done');
      expect(s.week1Card!.workouts, 1);
      expect(s.week1Card!.sets, 3);
      phone(t);
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: ListenableBuilder(listenable: s, builder: (c, _) => TodayScreen(s: s)))));
      await settle(t);
      expect(find.byKey(const Key('week1Card')), findsOneWidget);
      expect(find.text('Week 1 done'), findsOneWidget);
      await t.tap(find.descendant(of: find.byKey(const Key('week1Card')), matching: find.text('OK')));
      await settle(t);
      expect(find.byKey(const Key('week1Card')), findsNothing);
      await t.runAsync(() => s.reload());
      expect(s.week1Card, isNull, reason: 'once');
      // a missed day: 3 days a week, set up 6 days ago, nothing done since then
      await t.runAsync(() async {
        await s.usePlan(Plan(name: 'Three', source: 'mine', days: const [PlanDay(name: 'A', items: [benchItem]), PlanDay(name: 'B', items: [benchItem]), PlanDay(name: 'C', items: [benchItem])]));
        final n = DateTime.now();
        await s.repo.kvSet('start_day', AppState.dateKey(DateTime(n.year, n.month, n.day).add(const Duration(days: 1))));
        await s.reload();
      });
      expect(s.missedCard, isFalse);
      await t.runAsync(() async {
        // the workout done today is older than the setup day here: nothing since a week ago
        final n = DateTime.now();
        await s.repo.db.update('session', {'started': n.subtract(const Duration(days: 7)).millisecondsSinceEpoch});
        await s.repo.kvSet('start_day', AppState.dateKey(DateTime(n.year, n.month, n.day).subtract(const Duration(days: 6))));
        await s.reload();
      });
      expect(s.missedCard, isTrue);
      await t.pumpWidget(const SizedBox());
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: ListenableBuilder(listenable: s, builder: (c, _) => TodayScreen(s: s)))));
      await settle(t);
      expect(find.textContaining('A missed workout is not lost progress'), findsOneWidget);
      await t.tap(find.descendant(of: find.byKey(const Key('missedCard')), matching: find.text('OK')));
      await settle(t);
      await t.runAsync(() => s.reload());
      expect(s.missedCard, isFalse, reason: 'once');
      await close(t);
    });
  });

  // ---------- #10, #6: the tour ----------
  testWidgets('#10/#6: the tour says a guess is fine and points to the how-to; "Show everything" ends Simple mode', (t) async {
    final s = await appT(t, p: noBody, items: const [benchItem]);
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(simple: true)));
    s.showTour = true;
    phone(t);
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: ListenableBuilder(listenable: s, builder: (c, _) => TodayScreen(s: s)))));
    await settle(t);
    expect(find.textContaining('a guess is fine'), findsOneWidget);
    expect(find.textContaining('Tap an exercise for how to do it'), findsOneWidget);
    await t.tap(find.byKey(const Key('tourShowAll')));
    await settle(t);
    expect(s.settings.simple, isFalse);
    expect(find.byKey(const Key('tourShowAll')), findsNothing);
    await close(t);
  });

  // ---------- #11: RPE words ----------
  testWidgets('#11: the set sheet says "Reps left in the tank" and the chips count reps left (saved as RPE)', (t) async {
    final s = await appT(t, p: noBody, items: const [benchItem]);
    await t.runAsync(() async {
      await workout(s, 40, 8);
      await s.startWorkout();
    });
    phone(t);
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: LogScreen(s: s)));
    await settle(t);
    await t.tap(find.text('Done set'));
    await settle(t, 12);
    await t.dragUntilVisible(find.text('✓'), downList(), const Offset(0, -200));
    await t.drag(downList(), const Offset(0, -300)); // clear of the bottom bar
    await settle(t);
    await t.tap(find.text('✓'));
    await settle(t);
    expect(find.text('Reps left in the tank'), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('rpe-8')), matching: find.text('2')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const ValueKey('rpe-6')), matching: find.text('4+')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('rpe-8')));
    await settle(t);
    await t.tap(find.text('Save'));
    await settle(t, 10);
    final l = (await t.runAsync(() => s.repo.setsFor(s.session!.id)))!;
    expect(l.single.rpe, 8);
    await close(t);
  });
}
