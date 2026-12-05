import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/past_workouts.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/meet_prep.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/program.dart';
import 'package:workout/domain/programs.dart';
import 'package:workout/domain/progression.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/history_screen.dart';
import 'package:workout/ui/log_screen.dart';
import 'package:workout/ui/meet_screen.dart';
import 'package:workout/ui/muscle_review_screen.dart';
import 'package:workout/ui/past_workout_ui.dart';
import 'package:workout/ui/pickers.dart';
import 'package:workout/ui/theme.dart';
import 'package:workout/ui/today_screen.dart';
import 'package:workout/ui/type_number.dart';

/// Wave 3, agent C (2026-12-04): fewer taps (work/research-2026-12-04/2-ux.md items 2, 4, 6, 7,
/// 8, 9, 12, 13, 16, 18, 21).
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  const benchId = 'bench_press';
  const benchItem = PlanItem(exerciseId: benchId, sets: 3, repLow: 8, repHigh: 10, restSec: 90);
  final prof = Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg);

  setUp(() => restDimAfter = const Duration(hours: 1)); // no dark rest screen mid-test
  tearDown(() {
    restDimAfter = const Duration(seconds: 8);
    progressRules = const ProgressRules();
  });

  Future<AppState> make(WidgetTester t, {List<PlanItem> items = const [benchItem], List<(double, int)> past = const [(60, 8)], int days = 1}) async {
    final dir = Directory.systemTemp.createTempSync('w3c');
    late AppState s;
    await t.runAsync(() async {
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(prof);
      await s.usePlan(Plan(name: 'Test', source: 'mine', days: [for (var i = 0; i < days; i++) PlanDay(name: 'Day ${i + 1}', items: items)]));
      for (final (kg, reps) in past) {
        await s.startWorkout();
        for (final it in s.session!.day.items) {
          for (var i = 0; i < it.sets; i++) {
            await s.repo.logSet(s.session!.id, it.exerciseId, kg, reps, slot: liftKey(it));
          }
        }
        await s.finishWorkout();
      }
    });
    return s;
  }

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

  Future<void> open(WidgetTester t, AppState s) async {
    phone(t);
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: LogScreen(s: s)));
    await settle(t);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  Finder downList() => find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
  String doneLine(WidgetTester t) => t.widget<Text>(find.byKey(const Key('doneSetLine'))).data!;
  Future<List<SetLog>> setsNow(WidgetTester t, AppState s) async => (await t.runAsync(() => s.repo.setsFor(s.session!.id)))!;

  // ---------- UX 2: reps left ----------

  test('UX 2: the reps-left row is on by default, and settings saved before it read it as on', () {
    expect(const Settings().repsLeftRow, isTrue);
    final old = Map<String, dynamic>.from(const Settings().toJson())..remove('repsLeftRow');
    expect(Settings.fromJson(jsonDecode(jsonEncode(old)) as Map<String, dynamic>).repsLeftRow, isTrue);
  });

  testWidgets('UX 2: after a set with a reps-left target, one tap in the bottom bar: saved as the RPE, and the next set follows it', (t) async {
    final s = await make(t, items: [PlanItem.of(benchId, parseSets('3x8@rir2'), rest: 90)]);
    await t.runAsync(() async {
      await s.saveSettings(s.settings.copyWith(setNudge: true));
      await s.startWorkout();
    });
    s.setFills(liftKey(s.session!.day.items.first), {0: (60, 8)});
    await open(t, s);
    expect(find.byKey(const Key('repsLeftRow')), findsNothing, reason: 'nothing to answer before a set');
    await t.tap(find.text('Done set'));
    await settle(t, 12);
    expect(find.byKey(const Key('repsLeftRow')), findsOneWidget);
    final base = doneLine(t);
    await t.tap(find.byKey(const Key('repsLeft-4')));
    await settle(t, 6);
    var x = (await setsNow(t, s)).single;
    expect((x.rpe, x.effort), (6.0, 1), reason: '4+ left = RPE 6, an easy set');
    expect(doneLine(t), isNot(base), reason: '4+ left against an aim of 2: the next set goes up');
    await t.tap(find.byKey(const Key('repsLeft-2')));
    await settle(t, 6);
    x = (await setsNow(t, s)).single;
    expect((x.rpe, x.effort), (8.0, 2));
    expect(doneLine(t), base, reason: 'on target: back to where it was');
    await close(t);
  });

  testWidgets('UX 2: no row with the switch off, nor on a lift with no target', (t) async {
    final s = await make(t, items: [PlanItem.of(benchId, parseSets('3x8@rir2'), rest: 90)]);
    await t.runAsync(() async {
      await s.saveSettings(s.settings.copyWith(repsLeftRow: false));
      await s.startWorkout();
    });
    await open(t, s);
    await t.tap(find.text('Done set'));
    await settle(t, 12);
    expect(s.restLeft, isNotNull);
    expect(find.byKey(const Key('repsLeftRow')), findsNothing);
    await close(t);

    final s2 = await make(t);
    await t.runAsync(() => s2.startWorkout());
    await open(t, s2);
    await t.tap(find.text('Done set'));
    await settle(t, 12);
    expect(find.byKey(const Key('repsLeftRow')), findsNothing, reason: 'a plain 3 x 8-10: as before');
    await close(t);
  });

  // ---------- UX 7 / 21: Undo ----------

  test('UX 7: the Undo list keeps the newest 10 sets of the running workout, and forgets deleted ones', () async {
    final dir = Directory.systemTemp.createTempSync('w3cu');
    final repo = await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate);
    final s = await AppState.forTest(repo, PackStore(dir.path), lib);
    await s.saveProfile(prof);
    await s.usePlan(Plan(name: 'T', source: 'mine', days: [const PlanDay(name: 'A', items: [benchItem])]));
    expect(s.lastUndo, isNull);
    await s.startWorkout();
    for (var i = 0; i < 12; i++) {
      s.pushUndo('set$i', benchId);
    }
    expect(s.lastUndo, ('set11', benchId));
    s.dropUndo('set11');
    expect(s.lastUndo, ('set10', benchId));
    s.keepUndo({'set2', 'set3', 'set9'});
    expect(s.lastUndo, ('set9', benchId));
    s.dropUndo('set9');
    expect(s.lastUndo, ('set3', benchId));
    s.dropUndo('set3');
    expect(s.lastUndo, ('set2', benchId));
    s.dropUndo('set2');
    expect(s.lastUndo, isNull, reason: 'only the newest 10 were kept: set0 and set1 had gone');
    // kept with the workout: a killed app still has it
    s.pushUndo('a', benchId);
    await s.undoSaving;
    final s2 = await AppState.forTest(repo, PackStore(dir.path), lib);
    expect(s2.lastUndo, ('a', benchId));
    // another workout: nothing to undo
    await s2.finishWorkout();
    await s2.startWorkout();
    expect(s2.lastUndo, isNull);
    await repo.close();
  });

  testWidgets('UX 7: the last-set Undo is still there after leaving the workout screen, and goes back step by step', (t) async {
    final s = await make(t);
    await t.runAsync(() => s.startWorkout());
    await open(t, s);
    await t.tap(find.text('Done set'));
    await settle(t, 12);
    await t.tap(find.text('Done set'));
    await settle(t, 12);
    expect((await setsNow(t, s)).length, 2);
    await close(t); // to Today and back
    await open(t, s);
    expect(find.byTooltip('Undo last set'), findsOneWidget, reason: 'it used to live in the screen and was lost');
    await t.tap(find.byTooltip('Undo last set'));
    await settle(t, 8);
    expect((await setsNow(t, s)).length, 1);
    expect(find.byTooltip('Undo last set'), findsOneWidget, reason: 'one more step back');
    await t.tap(find.byTooltip('Undo last set'));
    await settle(t, 8);
    expect(await setsNow(t, s), isEmpty);
    expect(find.byTooltip('Undo last set'), findsNothing);
    await close(t);
  });

  testWidgets('UX 6 + 7: the workout edit sheet types a weight, and Delete set has an Undo', (t) async {
    final s = await make(t);
    await t.runAsync(() => s.startWorkout());
    s.setFills(liftKey(s.session!.day.items.first), {0: (60, 8)});
    await open(t, s);
    await t.tap(find.text('Done set'));
    await settle(t, 12);
    final row = find.byKey(const Key('setRowSem0'));
    await t.scrollUntilVisible(row, 150, scrollable: downList());
    await t.runAsync(() => Scrollable.ensureVisible(t.element(row), alignment: 0.4));
    await settle(t, 3);
    await t.tap(row);
    await settle(t, 6);
    expect(find.text('Change this set'), findsOneWidget);
    await t.tap(find.descendant(of: find.byType(BottomSheet), matching: find.text('60')));
    await settle(t, 4);
    await t.enterText(find.byKey(const Key('typeWeightField')), '57,5');
    await t.tap(find.byKey(const Key('typeOk')));
    await settle(t, 4);
    expect(find.descendant(of: find.byType(BottomSheet), matching: find.text('57.5')), findsOneWidget);
    await t.tap(find.text('Save'));
    await settle(t, 8);
    expect((await setsNow(t, s)).single.kg, 57.5);
    // delete it, then Undo
    await t.runAsync(() => Scrollable.ensureVisible(t.element(row), alignment: 0.4));
    await settle(t, 3);
    await t.tap(row);
    await settle(t, 6);
    await t.tap(find.text('Delete set'));
    await settle(t, 8);
    expect(await setsNow(t, s), isEmpty);
    expect(find.text('Set deleted'), findsOneWidget);
    await t.tap(find.text('Undo'));
    await settle(t, 8);
    expect((await setsNow(t, s)).single.kg, 57.5);
    await close(t);
  });

  testWidgets('UX 7: the × on a planned set has an Undo', (t) async {
    final s = await make(t);
    await t.runAsync(() => s.startWorkout());
    await open(t, s);
    final x = find.byTooltip('Remove set 3');
    await t.scrollUntilVisible(x, 150, scrollable: downList());
    await t.runAsync(() => Scrollable.ensureVisible(t.element(x), alignment: 0.4)); // clear of the bottom bar
    await settle(t, 3);
    await t.tap(x);
    await settle(t, 8);
    expect(s.session!.day.items.first.sets, 2);
    expect(find.text('Set removed: 2 today.'), findsOneWidget);
    await t.tap(find.text('Undo'));
    await settle(t, 8);
    expect(s.session!.day.items.first.sets, 3);
    await close(t);
  });

  testWidgets('UX 21: "Fill the rest" says how many it logged, with one Undo for all', (t) async {
    final s = await make(t);
    await t.runAsync(() => s.startWorkout());
    await open(t, s);
    await t.tap(find.byType(PopupMenuButton<String>).first);
    await settle(t, 4);
    await t.tap(find.text('Fill the rest of this exercise'));
    await settle(t, 4);
    await t.tap(find.text('Fill'));
    await settle(t, 10);
    expect((await setsNow(t, s)).length, 3);
    expect(find.text('Logged 3 sets'), findsOneWidget);
    expect(find.byTooltip('Undo last set'), findsOneWidget, reason: 'the bottom Undo has them too');
    await t.tap(find.text('Undo'));
    await settle(t, 10);
    expect(await setsNow(t, s), isEmpty);
    expect(find.byTooltip('Undo last set'), findsNothing);
    await close(t);
  });

  // ---------- UX 9 ----------

  testWidgets('UX 9: "How did it feel?" sits in the bottom bar, in sight, and goes with the next set', (t) async {
    final s = await make(t, items: const [PlanItem(exerciseId: benchId, sets: 1, repLow: 8, repHigh: 10, restSec: 90), PlanItem(exerciseId: 'barbell_row', sets: 2, repLow: 8, repHigh: 10, restSec: 90)], past: const [(40, 10)]);
    await t.runAsync(() => s.startWorkout());
    expect(await t.runAsync(() => s.catchUpDue(s.session!.day.items.first)), isTrue, reason: 'the test needs a lift in its first workouts');
    await open(t, s);
    await t.tap(find.text('Done set'));
    await settle(t, 12);
    final card = find.byKey(const Key('catchUpCard'));
    expect(card, findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('bottomBar')), matching: card), findsOneWidget, reason: 'not under the next lift, below the fold');
    await close(t);
  });

  // ---------- UX 4 / 6: past workouts ----------

  testWidgets('UX 4: History has "Add a past workout" up top; a new past workout offers its planned sets in one tap', (t) async {
    phone(t);
    final s = await make(t, items: const [benchItem, PlanItem(exerciseId: 'barbell_row', sets: 2, repLow: 8, repHigh: 10, restSec: 90)]);
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: HistoryScreen(s: s))));
    await settle(t);
    expect(find.byKey(const Key('addPastWorkoutTop')), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    late Session ses;
    await t.runAsync(() async {
      ses = await s.repo.logPastSession(planId: s.plan!.id, dayIndex: 0, day: s.plan!.days.first, started: DateTime(2026, 11, 2, 18), finished: DateTime(2026, 11, 2, 19));
    });
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: SessionDetail(s: s, session: ses, offerPlanned: true)));
    await settle(t, 10);
    expect(find.byKey(const Key('plannedCard')), findsOneWidget);
    await t.ensureVisible(find.byKey(const Key('logPlanned-1')));
    await t.pump();
    await t.tap(find.byKey(const Key('logPlanned-1')));
    await settle(t, 10);
    var sets = (await t.runAsync(() => s.repo.setsFor(ses.id)))!;
    expect([for (final x in sets) x.exerciseId], ['barbell_row', 'barbell_row']);
    expect(find.byKey(const Key('logAllPlanned')), findsNothing, reason: 'one lift left');
    await t.ensureVisible(find.byKey(const Key('logPlanned-0')));
    await t.pump();
    await t.tap(find.byKey(const Key('logPlanned-0')));
    await settle(t, 10);
    sets = (await t.runAsync(() => s.repo.setsFor(ses.id)))!;
    expect(sets.where((x) => x.exerciseId == benchId).length, 3);
    expect(sets.where((x) => x.exerciseId == benchId).every((x) => x.kg > 0 && x.reps >= 8), isTrue, reason: "today's target");
    expect(find.byKey(const Key('plannedCard')), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);

    // an older workout opened from the list: no card
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: SessionDetail(s: s, session: ses)));
    await settle(t, 6);
    expect(find.byKey(const Key('plannedCard')), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('UX 4: "Log all as planned" logs every planned lift', (t) async {
    phone(t);
    final s = await make(t, items: const [benchItem, PlanItem(exerciseId: 'barbell_row', sets: 2, repLow: 8, repHigh: 10, restSec: 90)]);
    late Session ses;
    await t.runAsync(() async {
      ses = await s.repo.logPastSession(planId: s.plan!.id, dayIndex: 0, day: s.plan!.days.first, started: DateTime(2026, 11, 2, 18), finished: DateTime(2026, 11, 2, 19));
    });
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: SessionDetail(s: s, session: ses, offerPlanned: true)));
    await settle(t, 10);
    await t.ensureVisible(find.byKey(const Key('logAllPlanned')));
    await t.pump();
    await t.tap(find.byKey(const Key('logAllPlanned')));
    await settle(t, 12);
    final sets = (await t.runAsync(() => s.repo.setsFor(ses.id)))!;
    expect(sets.length, 5);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('UX 4 + 6: Add a set to a past workout: type the weight, "Same again" keeps the sheet open', (t) async {
    phone(t);
    final s = await make(t);
    late Session ses;
    await t.runAsync(() async {
      ses = await s.repo.logPastSession(planId: s.plan!.id, dayIndex: 0, day: s.plan!.days.first, started: DateTime(2026, 11, 2, 18), finished: DateTime(2026, 11, 2, 19));
    });
    bool? added;
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Builder(builder: (c) => Scaffold(body: TextButton(onPressed: () async => added = await addSetToPast(c, s, ses), child: const Text('go'))))));
    await t.tap(find.text('go'));
    await settle(t, 6);
    await t.tap(find.byKey(const Key('pastEx:$benchId')));
    await settle(t, 6);
    final shown = fmtWeight((await t.runAsync(() => s.repo.lift(benchId)))?.workKg ?? 0, Unit.kg);
    await t.tap(find.descendant(of: find.byType(BottomSheet), matching: find.text(shown)));
    await settle(t, 4);
    await t.enterText(find.byKey(const Key('typeWeightField')), '42.5');
    await t.tap(find.byKey(const Key('typeOk')));
    await settle(t, 4);
    await t.tap(find.byKey(const Key('pastSetAgain')));
    await settle(t, 4);
    await t.tap(find.byKey(const Key('pastSetAgain')));
    await settle(t, 4);
    expect(find.text('2 sets added'), findsOneWidget);
    await t.tap(find.byKey(const Key('pastSetSave')));
    await settle(t, 8);
    expect(added, isTrue);
    final sets = (await t.runAsync(() => s.repo.setsFor(ses.id)))!;
    expect([for (final x in sets) x.kg], [42.5, 42.5, 42.5]);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('UX 6 + 7: History\'s edit sheet types the reps, and Delete set has an Undo', (t) async {
    phone(t);
    final s = await make(t, items: const [PlanItem(exerciseId: benchId, sets: 1, repLow: 8, repHigh: 10, restSec: 90)]);
    final ses = (await t.runAsync(() => s.repo.history()))!.single;
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: SessionDetail(s: s, session: ses)));
    await settle(t, 8);
    await t.tap(find.text('60 × 8'));
    await settle(t, 6);
    await t.tap(find.descendant(of: find.byType(BottomSheet), matching: find.text('8')));
    await settle(t, 4);
    await t.enterText(find.byKey(const Key('typeRepsField')), '11');
    await t.tap(find.byKey(const Key('typeOk')));
    await settle(t, 4);
    await t.tap(find.text('Save'));
    await settle(t, 8);
    expect((await t.runAsync(() => s.repo.setsFor(ses.id)))!.single.reps, 11);
    await t.tap(find.text('60 × 11'));
    await settle(t, 6);
    await t.tap(find.text('Delete set'));
    await settle(t, 8);
    expect((await t.runAsync(() => s.repo.setsFor(ses.id)))!, isEmpty);
    await t.tap(find.text('Undo'));
    await settle(t, 8);
    expect((await t.runAsync(() => s.repo.setsFor(ses.id)))!.single.reps, 11);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  test('UX 6: typed weights read with a comma or a point; nonsense is no number', () {
    expect(readWeight('57,5'), 57.5);
    expect(readWeight(' 102.5 '), 102.5);
    expect(readWeight(''), isNull);
    expect(readWeight('abc'), isNull);
    expect(readWeight('-5'), isNull);
    expect(readWeight('5000'), isNull);
    expect(readWeight(null), isNull);
  });

  // ---------- UX 8 ----------

  testWidgets("UX 8: the info sheet sets a lift's own unit, also in Simple mode", (t) async {
    phone(t);
    final s = await make(t);
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(simple: true)));
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () => exerciseInfo(c, s, lib.byId('leg_press')!), child: const Text('info'))))));
    await t.tap(find.text('info'));
    await settle(t, 6);
    final tile = find.byKey(const Key('liftSetup'));
    await t.ensureVisible(tile);
    await t.pump();
    await t.tap(find.text("This lift's setup"));
    await settle(t, 6);
    final lb = find.descendant(of: find.byKey(const Key('exUnitPills')), matching: find.text('lb'));
    await t.ensureVisible(lb);
    await t.pump();
    await t.tap(lb);
    await t.pump();
    await t.ensureVisible(find.byKey(const Key('liftSetupSave')));
    await t.pump();
    await t.tap(find.byKey(const Key('liftSetupSave')));
    await settle(t, 6);
    expect(s.exUnit['leg_press'], 'lb');
    expect(s.unitFor('leg_press'), Unit.lb);
    expect(s.exUnit.containsKey(benchId), isFalse, reason: 'only that lift');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  // ---------- UX 13 ----------

  testWidgets('UX 13: the exercise picker has a cardio chip', (t) async {
    phone(t);
    final s = await make(t, past: const []);
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: ExercisePicker(s: s)));
    await settle(t, 6);
    await t.tap(find.widgetWithText(ChoiceChip, 'cardio'));
    await settle(t, 4);
    expect(find.textContaining('4 exercises'), findsOneWidget);
    expect(find.text('Treadmill'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('UX 13: Quick workout makes a cardio-only workout of the minutes picked', (t) async {
    phone(t);
    final s = await make(t, past: const []);
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () => quickWorkout(c, s), child: const Text('quick'))))));
    await t.tap(find.text('quick'));
    await settle(t, 6);
    await t.tap(find.byKey(const Key('quickCardio')));
    await t.pump();
    await t.tap(find.byKey(const Key('quickMachine-exercise_bike')));
    await t.pump();
    await t.tap(find.text('30 min'));
    await t.pump();
    await t.tap(find.byKey(const Key('quickGo')));
    await settle(t, 8);
    final d = s.today!;
    expect(d.name, 'Cardio: Exercise bike');
    expect([for (final it in d.items) (it.exerciseId, it.sets, it.repLow)], [('exercise_bike', 1, 30)]);
    expect(s.plan!.days.first.items.single.exerciseId, benchId, reason: 'the plan stays');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  // ---------- UX 12 + 18: Today ----------

  testWidgets('UX 18 + 12: Today shows the meet countdown (tap: the meet page) and "Review now" for a block review', (t) async {
    phone(t);
    final dir = Directory.systemTemp.createTempSync('w3cm');
    late AppState s;
    final meet = DateTime.now().add(const Duration(days: 7 * 8));
    await t.runAsync(() async {
      s = await AppState.forTest(await Repo.open('${dir.path}/m.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(prof);
      await s.makeBuiltInPlan();
      await s.startProgram(buildProgram(meetTemplate(weeksToMeet(DateTime.now(), meet)), prof, lib), {'back_squat': 200, 'bench_press': 140, 'deadlift': 240});
      await saveMeet(s, meet);
    });
    s.programNotes = ['Block done: look back at it in Plan → Block review'];
    s.blockReviewDue = true;
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: ListenableBuilder(listenable: s, builder: (c, _) => TodayScreen(s: s)))));
    await settle(t, 8);
    expect(find.byKey(const Key('meetLine')), findsOneWidget);
    expect(find.textContaining('Meet in 56 days'), findsOneWidget);
    expect(find.byKey(const Key('reviewNow')), findsOneWidget);
    await t.tap(find.byKey(const Key('meetLine')));
    await settle(t, 8);
    expect(find.byType(MeetScreen), findsOneWidget);
    await t.pageBack();
    await settle(t, 20);
    await t.ensureVisible(find.byKey(const Key('reviewNow')));
    await t.pump();
    await t.tap(find.byKey(const Key('reviewNow')));
    await settle(t, 8);
    expect(find.byType(BlockReviewScreen), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('UX 18: no meet line without the meet program', (t) async {
    phone(t);
    final s = await make(t, past: const []);
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: TodayScreen(s: s))));
    await settle(t, 6);
    expect(find.byKey(const Key('meetLine')), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}
