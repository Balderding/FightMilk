import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/backup.dart';
import 'package:workout/data/export.dart';
import 'package:workout/data/past_workouts.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/meet_prep.dart';
import 'package:workout/domain/muscle_review.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/plates.dart' show defaultPlatesKg, defaultPlatesLb, platesFor, weightForReps;
import 'package:workout/domain/programs.dart';
import 'package:workout/domain/program.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/domain/progression.dart';
import 'package:workout/services/notify.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/history_screen.dart';
import 'package:workout/ui/lift_chart.dart';
import 'package:workout/ui/lift_kit.dart';
import 'package:workout/ui/log_screen.dart';
import 'package:workout/ui/past_workout_ui.dart';
import 'package:workout/ui/reports_screen.dart' show ReportsScreen;
import 'package:workout/domain/reports.dart' show Report;
import 'package:workout/ui/share_card.dart' show recapCard, workoutCard;
import 'package:workout/ui/theme.dart';

/// Wave 3 A (work/BRIEF-WAVE3-2026-12-04.md): data safety and correctness.
void main() {
  sqfliteFfiInit();
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (c) async => null);
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  const bench = PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90);
  final prof = Profile(goal: Goal.both, days: 3, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg);

  Future<AppState> app([List<PlanDay>? days]) async {
    final dir = Directory.systemTemp.createTempSync('w3a');
    final s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfi), PackStore(dir.path), lib);
    s.sounds.muted = true;
    await s.saveProfile(prof);
    await s.usePlan(Plan(name: 'T', source: 'mine', days: days ?? [const PlanDay(name: 'A', items: [bench])]));
    return s;
  }

  Future<AppState> empty() async {
    final dir = Directory.systemTemp.createTempSync('w3ae');
    return AppState.forTest(await Repo.open('${dir.path}/e.db', factory: databaseFactoryFfi), PackStore(dir.path), lib);
  }

  /// A finished workout of [sets] bench sets (kg, reps), moved to [day] 18:00-19:10.
  Future<String> workout(AppState s, DateTime day, List<(double, int)> sets, {bool deload = false, bool excuse = false, int? rating, int pausedMin = 0}) async {
    final ses = await s.startWorkout();
    if (deload) await s.repo.kvSet('flags:${ses.id}', jsonEncode({'deload': true}));
    for (final (kg, r) in sets) {
      await s.repo.logSet(ses.id, 'bench_press', kg, r, slot: 'bench_press');
    }
    await s.finishWorkout(excuse: excuse, rating: rating);
    if (pausedMin > 0) await s.repo.kvSet(pauseKey(ses.id), jsonEncode(PauseInfo(ms: pausedMin * 60000).toJson()));
    await s.repo.setSessionTimes(ses.id, day, day.add(const Duration(minutes: 70)));
    return ses.id;
  }

  group('A2: a backup keeps each workout\'s flags and paused time', () {
    Future<(AppState, List<String>)> made() async {
      final s = await app();
      final ids = [
        await workout(s, DateTime(2026, 11, 2, 18), [(80, 10), (80, 10), (80, 10)], rating: 5),
        await workout(s, DateTime(2026, 11, 4, 18), [(72.5, 10), (72.5, 10)], deload: true, pausedMin: 20),
        await workout(s, DateTime(2026, 11, 6, 18), [(85, 4), (85, 3), (85, 3)], excuse: true),
      ];
      await s.repo.rebuildLifts(['bench_press'], lib, Unit.kg);
      return (s, ids);
    }

    for (final replace in [true, false]) {
      test(replace ? 'Replace' : 'Merge into an empty phone', () async {
        final (s, ids) = await made();
        final lift = (await s.repo.lift('bench_press'))!.toJson()..remove('updated');
        final mins = {for (final w in await s.workouts()) w.id: w.minutes};
        expect(mins[ids[1]], 50, reason: '70 min less 20 paused');
        final t = await empty();
        await importBackup(t.repo, await exportBackup(s.repo), replace: replace);
        await t.reload();
        expect({for (final w in await t.workouts()) w.id: w.minutes}, mins);
        for (final id in ids) {
          expect(await t.repo.kvGet('flags:$id'), await s.repo.kvGet('flags:$id'), reason: 'flags of $id');
        }
        expect(jsonDecode((await t.repo.kvGet('flags:${ids[0]}'))!)['rating'], 5);
        await t.repo.rebuildLifts(['bench_press'], lib, Unit.kg);
        expect((await t.repo.lift('bench_press'))!.toJson()..remove('updated'), lift, reason: 'the deload and the bad day replay as they did');
      });
    }

    test('a merge that skips a workout (already on the phone) skips its flags and pause too', () async {
      final (s, ids) = await made();
      final t = await app();
      // the same paused workout already on this phone under another id
      final mine = await workout(t, DateTime(2026, 11, 4, 18), [(70, 10)]);
      await importBackup(t.repo, await exportBackup(s.repo), replace: false);
      expect(await t.repo.session(ids[1]), isNull);
      expect(await t.repo.kvGet('flags:${ids[1]}'), isNull);
      expect(await t.repo.kvGet(pauseKey(ids[1])), isNull);
      expect(await t.repo.session(mine), isNotNull);
      expect(await t.repo.kvGet('flags:${ids[0]}'), isNotNull);
    });
  });

  group('A9: backups say which database they come from', () {
    test('a new backup is schema 5 (Meal Plan); schema 3 and 4 files restore; a schema 6 file asks for an update', () async {
      final s = await app();
      await workout(s, DateTime(2026, 11, 2, 18), [(80, 10)]);
      final j = jsonDecode(await exportBackup(s.repo)) as Map<String, dynamic>;
      expect(j['schema'], 5);
      Future<String> as(int schema) async {
        final k = Map<String, dynamic>.from(j)..['schema'] = schema;
        k.remove('sha256');
        k['format'] = 1; // format 1 has no check, so the edited file still reads
        return jsonEncode(k);
      }

      await importBackup((await empty()).repo, await as(3), replace: true);
      await importBackup((await empty()).repo, await as(4), replace: true);
      await expectLater(importBackup((await empty()).repo, await as(6), replace: true), throwsA(predicate((e) => e is BackupError && e.message.contains('newer FightMilk'))));
    });
  });

  group('Q3: rebuildLifts after a history edit', () {
    const t1 = PlanItem(exerciseId: 'back_squat', sets: 3, repLow: 5, repHigh: 5, restSec: 150);
    const t2 = PlanItem(exerciseId: 'back_squat', sets: 3, repLow: 8, repHigh: 10, restSec: 120, tier: 'T2');
    const b2 = PlanItem(exerciseId: 'bench_press', sets: 2, repLow: 8, repHigh: 10, restSec: 90, tier: 'B');

    Future<String> slotWorkout(AppState s, DateTime day, double t1kg, double t2kg) async {
      final ses = await s.startWorkout();
      for (final it in ses.day.items) {
        final kg = liftKey(it) == 'back_squat' ? t1kg : (liftKey(it) == 'back_squat#T2' ? t2kg : 50.0);
        for (var i = 0; i < it.sets; i++) {
          await s.repo.logSet(ses.id, it.exerciseId, kg, it.repHigh, slot: liftKey(it));
        }
      }
      await s.finishWorkout();
      await s.repo.setSessionTimes(ses.id, day, day.add(const Duration(minutes: 60)));
      return ses.id;
    }

    test('second-slot lifts (T2, the same lift twice) are worked out again; a deleted only workout clears them', () async {
      final s = await app([const PlanDay(name: 'A', items: [t1, t2, bench, b2])]);
      final w1 = await slotWorkout(s, DateTime(2026, 11, 2, 18), 100, 70);
      final after1 = {for (final k in ['back_squat', 'back_squat#T2', 'bench_press#B']) k: (await s.repo.lift(k))?.workKg};
      expect(after1['back_squat#T2'], isNotNull);
      final w2 = await slotWorkout(s, DateTime(2026, 11, 4, 18), 102.5, 72.5);
      expect((await s.repo.lift('back_squat#T2'))!.workKg, greaterThan(after1['back_squat#T2']!));
      await s.repo.deleteSession(w2);
      await s.historyChanged(['back_squat', 'bench_press']);
      for (final e in after1.entries) {
        expect((await s.repo.lift(e.key))?.workKg, e.value, reason: '${e.key} goes back to its weight after the first workout');
      }
      await s.repo.deleteSession(w1);
      await s.historyChanged(['back_squat', 'bench_press']);
      expect(await s.repo.lift('back_squat#T2'), isNull);
      expect(await s.repo.lift('bench_press#B'), isNull);
    });

    test('a failure half-way changes no lift; a lift gone from the library keeps its state', () async {
      final s = await app([const PlanDay(name: 'A', items: [t1, t2])]);
      final w1 = await slotWorkout(s, DateTime(2026, 11, 2, 18), 100, 70);
      await slotWorkout(s, DateTime(2026, 11, 4, 18), 102.5, 72.5);
      final before = {for (final l in await s.repo.allLifts()) l.exerciseId: l.toJson()..remove('updated')};
      // a damaged workout row makes the replay throw
      final day = (await s.repo.db.query('session', where: 'id = ?', whereArgs: [w1])).single['day'];
      await s.repo.db.update('session', {'day': '{not json'}, where: 'id = ?', whereArgs: [w1]);
      await expectLater(s.repo.rebuildLifts(['back_squat'], lib, Unit.kg), throwsA(anything));
      expect({for (final l in await s.repo.allLifts()) l.exerciseId: l.toJson()..remove('updated')}, before);
      await s.repo.db.update('session', {'day': day}, where: 'id = ?', whereArgs: [w1]);
      // a library without the squat: its states stay
      final noSquat = Library([for (final e in lib.all) if (e.id != 'back_squat') e]);
      await s.repo.rebuildLifts(['back_squat'], noSquat, Unit.kg);
      expect({for (final l in await s.repo.allLifts()) l.exerciseId: l.toJson()..remove('updated')}, before);
    });

    test('a program lift (GZCLP): an edited set keeps the T1 stage and the training max; T2 is replayed', () async {
      final s = await app();
      await s.startProgram(buildProgram(templateById('gzclp')!, prof, lib), const {});
      final ses = await s.startWorkout();
      final d = ses.day;
      for (final (kg, r) in [(100.0, 3), (100.0, 3), (100.0, 3), (100.0, 2), (100.0, 2)]) {
        await s.repo.logSet(ses.id, 'back_squat', kg, r, slot: liftKey(d.items[0]));
      }
      for (var i = 0; i < 3; i++) {
        await s.repo.logSet(ses.id, 'bench_press', 60, 10, slot: liftKey(d.items[1]));
      }
      await s.finishWorkout();
      final t1Before = (await s.repo.lift('back_squat'))!;
      expect(t1Before.stage, 1);
      final set = (await s.repo.setsFor(ses.id)).first;
      await s.repo.updateSet(set.id, 100, 4);
      await s.historyChanged(['back_squat', 'bench_press']);
      final t1 = (await s.repo.lift('back_squat'))!;
      expect(t1.stage, 1, reason: 'the program stage is kept');
      expect(t1.tm, t1Before.tm, reason: 'the training max is kept');
      // pinned (wave 3 A): the replay works the weights out with the plain rules, not the
      // program's; the T2 slot is replayed too (before wave 3 it was never touched)
      expect((await s.repo.lift('bench_press#T2'))!.workKg, 62.5);
      expect(await s.repo.lift('bench_press'), isNull, reason: 'the T1 bench is untouched');
    });
  });

  group('A4: the own unit and step of a lift, everywhere', () {
    const press = PlanItem(exerciseId: 'leg_press', sets: 3, repLow: 10, repHigh: 12, restSec: 90);
    tearDown(() {
      exerciseUnits.clear();
      exerciseSteps.clear();
    });

    Future<void> settle(WidgetTester t, [int n = 8]) async {
      for (var i = 0; i < n; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await t.pump(const Duration(milliseconds: 50));
      }
    }

    Future<AppState> appW(WidgetTester t) async {
      t.view.physicalSize = const Size(1080, 2340);
      t.view.devicePixelRatio = 2.75;
      addTearDown(t.view.reset);
      late AppState s;
      await t.runAsync(() async {
        final dir = Directory.systemTemp.createTempSync('w3aw');
        s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
        s.sounds.muted = true;
        await s.saveProfile(prof);
        await s.usePlan(Plan(name: 'T', source: 'mine', days: [const PlanDay(name: 'A', items: [press])]));
      });
      return s;
    }

    test('the share card shows a lb lift in lb in a kg app', () {
      exerciseUnits['leg_press'] = Unit.lb;
      final sets = [SetLog(id: 'a', sessionId: 'w', exerciseId: 'leg_press', kg: lbToKg(100), reps: 10, ord: 0, at: DateTime(2026, 11, 2, 18))];
      final c = workoutCard('A', DateTime(2026, 11, 2, 18), DateTime(2026, 11, 2, 19), sets, lib, Unit.kg);
      expect(c.lines.single, 'Leg press: 1 × 100 lb × 10');
    });

    testWidgets('History detail: a lb lift shows lb, like its editor', (t) async {
      final s = await appW(t);
      late Session ses;
      await t.runAsync(() async {
        await s.setExUnit('leg_press', Unit.lb);
        ses = await s.startWorkout();
        await s.repo.logSet(ses.id, 'leg_press', lbToKg(100), 10, slot: 'leg_press');
        await s.finishWorkout();
        ses = (await s.repo.session(ses.id))!;
      });
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: SessionDetail(s: s, session: ses)));
      await settle(t);
      expect(find.text('100 × 10'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('workout screen: a 4.5 kg stack jumps by whole steps and lands on the stack', (t) async {
      final s = await appW(t);
      await t.runAsync(() async {
        await s.setExStep('leg_press', 4.5);
        await s.repo.saveLift(LiftState(exerciseId: 'leg_press', workKg: 13.5));
        await s.startWorkout();
      });
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: LogScreen(s: s)));
      await settle(t);
      final down = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
      await t.scrollUntilVisible(find.byKey(const Key('jumpChips')), 150, scrollable: down);
      final chips = find.descendant(of: find.byKey(const Key('jumpChips')), matching: find.byType(ActionChip));
      expect([for (var i = 0; i < 4; i++) ((t.widget(chips.at(i)) as ActionChip).label as Text).data], ['−4.5', '+4.5', '+9', '+18']);
      await t.tap(find.descendant(of: find.byKey(const Key('jumpChips')), matching: find.text('+4.5')));
      await settle(t, 2);
      expect(find.text('18'), findsWidgets, reason: '13.5 + 4.5 stays on the stack');
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('Plan sheet: a step picked in kg goes back to the usual when the lift switches to lb', (t) async {
      final s = await appW(t);
      t.view.physicalSize = const Size(1080, 3400);
      final kit = LiftKit.of(s, 'leg_press');
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: SingleChildScrollView(child: LiftKitRows(s: s, e: lib.byId('leg_press'), kit: kit)))));
      await t.tap(find.text('4.5 kg'));
      await t.pump();
      expect(kit.stepKg, 4.5);
      await t.tap(find.text('lb'));
      await t.pump();
      expect(kit.stepKg, isNull, reason: '4.5 kg is no lb pill: the usual lb step, not 9.92 lb');
      await t.tap(find.text('kg'));
      await t.pump();
      await t.tap(find.text('4.5 kg'));
      await t.pump();
      await t.tap(find.text('Same as the app (kg)'));
      await t.pump();
      expect(kit.stepKg, 4.5, reason: 'the same unit: the pick stays');
    });
  });

  group('A3: the workout notice clock leaves paused time out', () {
    test('base = start + paused time; while paused the clock stands still', () async {
      final s = await app();
      final ses = await s.startWorkout();
      final st = DateTime.now().subtract(const Duration(minutes: 30));
      await s.repo.db.update('session', {'started': st.millisecondsSinceEpoch}, where: 'id = ?', whereArgs: [ses.id]);
      s.session = await s.repo.session(ses.id);
      await s.repo.pauseSession(ses.id, at: st.add(const Duration(minutes: 5)));
      await s.repo.resumeSession(ses.id, at: st.add(const Duration(minutes: 15)));
      s.appPaused();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      var (base, paused) = s.lastWorkoutClock!;
      expect(paused, isFalse);
      expect(base.difference(st).inSeconds, closeTo(600, 2), reason: '10 paused minutes left out');
      s.appResumed();
      await s.repo.pauseSession(ses.id, at: DateTime.now().subtract(const Duration(minutes: 2)));
      s.appPaused();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      (base, paused) = s.lastWorkoutClock!;
      expect(paused, isTrue);
      expect(base.difference(st).inSeconds, closeTo(720, 3));
      final d = Notifier.workoutDetails(base, paused: true);
      expect((d.usesChronometer, d.showWhen), (false, false));
      expect(Notifier.workoutDetails(base).usesChronometer, isTrue);
      s.appResumed();
    });
  });

  group('A6: free past workouts do not move the plan week', () {
    test('three free past workouts on a 3-day plan: the week, deload and block stay', () async {
      final s = await app([for (final n in ['A', 'B', 'C']) PlanDay(name: n, items: const [bench])]);
      await workout(s, DateTime(2026, 11, 2, 18), [(80, 10)]);
      await s.reload();
      expect((s.finishedOnPlan, s.week), (1, 1));
      for (var i = 0; i < 3; i++) {
        final p = await s.repo.logPastSession(planId: s.plan!.id, dayIndex: -1, day: const PlanDay(name: 'Workout', items: []), started: DateTime(2026, 10, 20 + i, 18), finished: DateTime(2026, 10, 20 + i, 19));
        await s.repo.addPastSet(p, 'bench_press', 70, 10);
      }
      await s.historyChanged(['bench_press']);
      await s.reload();
      expect((s.finishedOnPlan, s.week), (1, 1), reason: 'not in the plan: the week does not move');
      // a past plan day is a plan workout and counts, as before
      final pd = await s.repo.logPastSession(planId: s.plan!.id, dayIndex: 1, day: s.plan!.days[1], started: DateTime(2026, 10, 30, 18), finished: DateTime(2026, 10, 30, 19));
      await s.repo.addPastSet(pd, 'bench_press', 70, 10);
      await s.reload();
      expect(s.finishedOnPlan, 2);
    });
  });

  group('A7 + A13: meet prep', () {
    test('a meet under 3 weeks away: the meet week is the meet, the program is that short', () {
      for (final w in [1, 2]) {
        final t = meetTemplate(w);
        expect(t.weeks.length, w);
        expect(t.weeks.last.first.name, 'Openers', reason: 'weeks $w: the openers in the meet week');
        final plan = buildProgram(t, prof, lib);
        expect(plan.weeksPerCycle, w);
        double top(List<TDay> week) => [
              for (final d in week)
                for (final it in d.items) ...parseSets(it.sets).map((x) => x.pct ?? 0)
            ].reduce((a, b) => a > b ? a : b);
        expect(top(t.weeks.first), lessThanOrEqualTo(0.90), reason: 'weeks $w: no 95% single in the last 2 weeks');
      }
    });

    test('a long strength block never gets lighter week to week', () {
      final t = meetTemplate(16);
      final heavy = [
        for (final wk in t.weeks.take(11)) parseSets(wk.first.items.first.sets).first.pct!,
      ];
      for (var i = 1; i < heavy.length; i++) {
        expect(heavy[i], greaterThanOrEqualTo(heavy[i - 1]), reason: 'strength week ${i + 1}');
      }
      expect(heavy.last, closeTo(0.825, 1e-9));
      // the first six weeks as before
      expect(meetTemplate(9).weeks.first.first.items.first.sets, '4x6@70');
    });
  });

  testWidgets('A8: a treadmill set added to a past workout saves its time, not 20 reps', (t) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    late AppState s;
    late Session ses;
    await t.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('w3a8');
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      await s.saveProfile(prof);
      await s.usePlan(Plan(name: 'T', source: 'mine', days: [const PlanDay(name: 'A', items: [bench])]));
      ses = await s.repo.logPastSession(planId: s.plan!.id, dayIndex: -1, day: const PlanDay(name: 'Workout', items: [PlanItem(exerciseId: 'treadmill', sets: 1, repLow: 20, repHigh: 20, restSec: 120)]),
          started: DateTime(2026, 11, 1, 18), finished: DateTime(2026, 11, 1, 19));
    });
    bool? added;
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Builder(builder: (c) => Scaffold(body: TextButton(onPressed: () async => added = await addSetToPast(c, s, ses), child: const Text('go'))))));
    await t.tap(find.text('go'));
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 100));
    }
    await t.tap(find.byKey(const Key('pastEx:treadmill')));
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const Key('cardioInputs')), findsOneWidget, reason: 'minutes, distance and level, no weight');
    await t.tap(find.descendant(of: find.byKey(const Key('cardioDist')), matching: find.byIcon(Icons.add)).first);
    await t.pump();
    await t.tap(find.byKey(const Key('pastSetSave')));
    for (var i = 0; i < 8; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(added, isTrue);
    final x = (await t.runAsync(() => s.repo.setsFor(ses.id)))!.single;
    expect((x.exerciseId, x.kg, x.reps, x.secs, x.meters), ('treadmill', 0.0, 20, 1200, 100.0));
  });

  test('A10: exports leave paused time out of workout lengths', () async {
    final s = await app();
    await workout(s, DateTime(2026, 11, 4, 18), [(80, 10)], pausedMin: 20); // 70 min, 20 paused
    Future<String> text(ExportKind k, {bool range = false}) async =>
        utf8.decode((await buildExport(k, s.repo, lib, ExportOptions(unit: Unit.kg, from: range ? DateTime(2026, 11, 1) : null, to: range ? DateTime(2026, 11, 30) : null))).bytes);
    expect(await text(ExportKind.strong), contains('"50m"'), reason: 'the full Strong file');
    expect(await text(ExportKind.strong, range: true), contains('"50m"'), reason: 'Strong for some dates');
    expect(await text(ExportKind.tcx), contains('<TotalTimeSeconds>3000</TotalTimeSeconds>'));
    expect(await text(ExportKind.text), contains('(50 min)'));
  });

  test('A11: the recap card shows the body-weight change in the body unit', () {
    final r = Report(DateTime(2026, 11, 1), DateTime(2026, 12, 1), workouts: 3, sets: 30, volume: 9000, records: 2, bodyChange: -lbToKg(3));
    expect(recapCard('November', r, Unit.kg, body: true, bodyUnit: BodyUnit.lb).text, contains('Body weight −3 lb'));
    expect(recapCard('November', r, Unit.kg, body: true, bodyUnit: BodyUnit.st).text, contains('Body weight −3 lb'), reason: 'small changes read in pounds for stone');
    expect(recapCard('November', r, Unit.lb, body: true, bodyUnit: BodyUnit.kg).text, contains('Body weight −1.4 kg'));
  });

  test('A12: a block review leaves assisted machines out (more help is a bigger number)', () {
    final p = Plan(name: 'P', days: const [
      PlanDay(name: 'A', items: [bench, PlanItem(exerciseId: 'assisted_pull_up', sets: 3, repLow: 8, repHigh: 10, restSec: 90)]),
    ]);
    final log = [
      SetLog(exerciseId: 'bench_press', kg: 80, reps: 5, at: DateTime(2026, 1, 3)),
      SetLog(exerciseId: 'bench_press', kg: 85, reps: 5, at: DateTime(2026, 2, 1)),
      SetLog(exerciseId: 'assisted_pull_up', kg: 40, reps: 8, at: DateTime(2026, 1, 3)),
      SetLog(exerciseId: 'assisted_pull_up', kg: 30, reps: 8, at: DateTime(2026, 2, 1)), // better, but a smaller number
    ];
    expect([for (final r in reviewLifts(p, log, lib, DateTime(2026, 1, 1), DateTime(2026, 2, 5))) r.id], ['bench_press']);
  });

  group('A14: an effort target ("3x8@rpe8") still counts as plain sets', () {
    final rpe = PlanItem.of('bench_press', parseSets('3x8@rpe8'), rest: 90);
    final rir = PlanItem.of('bench_press', parseSets('3x8-12@rir2'), rest: 90);

    test('even sets with one effort target; % sets, pyramids and mixed targets are not', () {
      expect(rpe.perSet, isNotNull);
      expect((rpe.effortOnly, rpe.evenSets, rir.effortOnly), (true, true, true));
      expect(bench.evenSets, isTrue);
      expect(PlanItem.of('bench_press', parseSets('1x5@85@rpe8')).effortOnly, isFalse, reason: '% sets');
      expect(PlanItem.of('bench_press', parseSets('1x8@rpe7 1x6@rpe8')).evenSets, isFalse, reason: 'a pyramid');
    });

    test('a set change keeps the effort target on every set', () {
      final four = rir.withSets(4);
      expect(four.specs.length, 4);
      expect(four.specs.every((x) => x.rir == 2 && x.reps == 8 && x.hi == 12), isTrue);
      final six = rpe.withSets(6, lo: 3, hi: 3);
      expect([for (final x in six.specs) (x.reps, x.hi, x.rpe)], List.filled(6, (3, null, 8.0)));
      expect(bench.withSets(4).sets, 4);
      // feedback / block review: the effort item gets the extra set
      final d = withMuscleSets(PlanDay(name: 'A', items: [rpe]), {'chest': 1}, lib);
      expect(d.items.single.specs.length, 4);
      expect(d.items.single.specs.last.rpe, 8);
    });
  });

  testWidgets('Q6: the lift chart opens a point older than the newest 500 workouts', (t) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    late AppState s;
    final now = DateTime.now();
    await t.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('w3aq6');
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      await s.saveProfile(prof);
      await s.usePlan(Plan(name: 'T', source: 'mine', days: [const PlanDay(name: 'A', items: [bench])]));
      final b = s.repo.db.batch();
      final day = jsonEncode(s.plan!.days.first.toJson());
      for (var i = 0; i < 502; i++) {
        final st = i < 2 ? now.subtract(Duration(days: 160, hours: 2 * i)) : now.subtract(const Duration(days: 150)).add(Duration(hours: 7 * i)); // w0, w1: older than the newest 500, on a day of their own
        b.insert('session', {'id': 'w$i', 'plan_id': s.plan!.id, 'day_index': 0, 'day': day, 'started': st.millisecondsSinceEpoch, 'finished': st.add(const Duration(minutes: 45)).millisecondsSinceEpoch});
        b.insert('set_log', {'id': 'x$i', 'session_id': 'w$i', 'exerciseId': null, 'exercise_id': 'bench_press', 'kg': 60.0 + (i % 7), 'reps': 8, 'ord': 0, 'at': st.add(const Duration(minutes: 5)).millisecondsSinceEpoch}..remove('exerciseId'));
      }
      await b.commit(noResult: true);
    });
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: SingleChildScrollView(child: LiftChart(s: s, e: lib.byId('bench_press')!)))));
    for (var i = 0; i < 10; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await t.pump(const Duration(milliseconds: 50));
    }
    final chart = find.byWidgetPredicate((w) => w is CustomPaint && w.painter is ChartPainter);
    expect(chart, findsOneWidget);
    final r = t.getRect(chart);
    await t.tapAt(Offset(r.left + 45, r.top + 100)); // the oldest point, the 502nd newest workout
    await t.pump();
    expect(find.widgetWithText(TextButton, 'Open'), findsOneWidget);
    await t.tap(find.widgetWithText(TextButton, 'Open'));
    for (var i = 0; i < 10; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(SessionDetail), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    for (var i = 0; i < 3; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await t.pump(const Duration(milliseconds: 50));
    }
  });

  group('Q10: one formula in the calculator and the share card', () {
    tearDown(() => e1rmFormula = 'epley');

    test('rep maxes run the active formula backwards: a round trip gives the weight back', () {
      for (final f in ['epley', 'brzycki']) {
        e1rmFormula = f;
        for (var r = 1; r <= 12; r++) {
          expect(repsAt(e1rm(100, r), r), closeTo(100, 1e-9), reason: '$f, $r reps');
          expect(weightForReps(e1rm(100, r), r), closeTo(100, 1e-9), reason: '$f, $r reps (the calculator table)');
        }
      }
    });

    test('the share card picks the best set with the active formula', () {
      final sets = [
        SetLog(id: 'a', sessionId: 'w', exerciseId: 'bench_press', kg: 105, reps: 1, ord: 0, at: DateTime(2026, 11, 2, 18)),
        SetLog(id: 'b', sessionId: 'w', exerciseId: 'bench_press', kg: 60, reps: 20, ord: 1, at: DateTime(2026, 11, 2, 18, 5)),
      ];
      String line() => workoutCard('A', DateTime(2026, 11, 2, 18), DateTime(2026, 11, 2, 19), sets, lib, Unit.kg).lines.single;
      expect(line(), endsWith('105 kg × 1'), reason: 'Epley: 105 beats 60 x 20 (100)');
      e1rmFormula = 'brzycki';
      expect(line(), endsWith('60 kg × 20'), reason: 'Brzycki: 60 x 20 (127) beats 105');
    });
  });

  group('Gap 9: plates you own (A5)', () {
    test('two pairs of 25s, plenty of the rest, 300 kg: the capped greedy load', () {
      final (plates, made) = platesFor(300, 20, defaultPlatesKg, Unit.kg, pairs: {25.0: 2});
      expect(plates, [25.0, 25.0, 20.0, 20.0, 20.0, 20.0, 10.0]);
      expect(made, closeTo(300, 1e-9));
      // the speed itself is wave 3 B's (plate search); this only pins the answer
    });

    test('a total below the bar with pairs set: the bar alone', () {
      final (plates, made) = platesFor(15, 20, defaultPlatesKg, Unit.kg, pairs: {25.0: 1, 20.0: 1});
      expect(plates, isEmpty);
      expect(made, 20);
    });

    test('lb plates on a kg bar', () {
      final (plates, made) = platesFor(lbToKg(135), 20, defaultPlatesLb, Unit.lb);
      expect(plates, [45.0]);
      expect(toUnit(made, Unit.lb), closeTo(toUnit(20, Unit.lb) + 90, 1e-9));
      final (p2, m2) = platesFor(lbToKg(135), 20, defaultPlatesLb, Unit.lb, pairs: {45.0: 0});
      expect(p2, [35.0, 10.0], reason: 'no 45s: the best mix at or under the total');
      expect(toUnit(m2, Unit.lb), closeTo(toUnit(20, Unit.lb) + 90, 1e-9));
    });
  });

  testWidgets('Gap 12: a damaged workout row shows a message on History and Reports, not an endless spinner', (t) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    late AppState s;
    await t.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('w3a12');
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      await s.saveProfile(prof);
      await s.usePlan(Plan(name: 'T', source: 'mine', days: [const PlanDay(name: 'A', items: [bench])]));
      final ses = await s.startWorkout();
      await s.repo.logSet(ses.id, 'bench_press', 60, 8, slot: 'bench_press');
      await s.finishWorkout();
      await s.repo.db.update('session', {'day': '{damaged'}, where: 'id = ?', whereArgs: [ses.id]);
    });
    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
        await t.pump(const Duration(milliseconds: 50));
      }
    }

    for (final w in <Widget>[HistoryScreen(s: s), ReportsScreen(s: s)]) {
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: w)));
      await settle();
      expect(find.byKey(const Key('loadFailed')), findsOneWidget, reason: '${w.runtimeType}');
      expect(find.byType(CircularProgressIndicator), findsNothing, reason: '${w.runtimeType}');
      await t.pumpWidget(const SizedBox());
      await settle();
    }
  });

  test('Gap 13: a version 3 database (slot, no level) upgrades to 4; cardio and a backup round trip work', () async {
    final dir = Directory.systemTemp.createTempSync('w3av3');
    final path = '${dir.path}/v3.db';
    // the tables as 0.11 (database v3) made them
    final old = await databaseFactoryFfi.openDatabase(path, options: OpenDatabaseOptions(version: 3, onCreate: (db, v) async {
      for (final q in [
        'CREATE TABLE kv (k TEXT PRIMARY KEY, v TEXT NOT NULL)',
        'CREATE TABLE plan (id TEXT PRIMARY KEY, json TEXT NOT NULL, active INTEGER NOT NULL, created INTEGER NOT NULL)',
        'CREATE TABLE lift_state (exercise_id TEXT PRIMARY KEY, json TEXT NOT NULL)',
        'CREATE TABLE session (id TEXT PRIMARY KEY, plan_id TEXT NOT NULL, day_index INTEGER NOT NULL, day TEXT NOT NULL, started INTEGER NOT NULL, finished INTEGER, note TEXT NOT NULL DEFAULT "")',
        'CREATE TABLE set_log (id TEXT PRIMARY KEY, session_id TEXT NOT NULL, exercise_id TEXT NOT NULL, kg REAL NOT NULL, reps INTEGER NOT NULL, ord INTEGER NOT NULL, at INTEGER NOT NULL)',
        'CREATE INDEX set_by_session ON set_log(session_id)',
        'CREATE INDEX set_by_ex ON set_log(exercise_id)',
        "ALTER TABLE set_log ADD COLUMN type TEXT NOT NULL DEFAULT 'work'",
        'ALTER TABLE set_log ADD COLUMN effort INTEGER',
        'ALTER TABLE set_log ADD COLUMN rpe REAL',
        "ALTER TABLE set_log ADD COLUMN note TEXT NOT NULL DEFAULT ''",
        'ALTER TABLE set_log ADD COLUMN rest INTEGER',
        "ALTER TABLE set_log ADD COLUMN side TEXT NOT NULL DEFAULT ''",
        'ALTER TABLE set_log ADD COLUMN secs INTEGER',
        'ALTER TABLE set_log ADD COLUMN meters REAL',
        "CREATE TABLE body (id TEXT PRIMARY KEY, at INTEGER NOT NULL, kg REAL, fat REAL, json TEXT NOT NULL DEFAULT '{}')",
        'CREATE TABLE ex_note (exercise_id TEXT PRIMARY KEY, note TEXT NOT NULL)',
        'ALTER TABLE set_log ADD COLUMN slot TEXT',
      ]) {
        await db.execute(q);
      }
    }));
    final at = DateTime(2026, 11, 2, 18).millisecondsSinceEpoch;
    await old.insert('session', {'id': 'w1', 'plan_id': 'p', 'day_index': 0, 'day': jsonEncode(const PlanDay(name: 'A', items: [bench]).toJson()), 'started': at, 'finished': at + 3600000});
    await old.insert('set_log', {'id': 's1', 'session_id': 'w1', 'exercise_id': 'bench_press', 'kg': 80.0, 'reps': 8, 'ord': 0, 'at': at + 60000, 'slot': 'bench_press#B'});
    await old.insert('set_log', {'id': 's2', 'session_id': 'w1', 'exercise_id': 'treadmill', 'kg': 0.0, 'reps': 20, 'ord': 1, 'at': at + 120000, 'secs': 1200, 'meters': 3000.0});
    await old.close();

    final r = await Repo.open(path, factory: databaseFactoryFfi);
    expect((await r.db.rawQuery('PRAGMA user_version')).first['user_version'], 5); // up to 4, then the Meal Plan's 5
    final sets = await r.setsFor('w1');
    expect(sets.first.slot, 'bench_press#B');
    expect(sets.last.level, isNull, reason: 'old rows have no level');
    await r.updateCardio('s2', 1500, 4000, 8.5);
    final c = (await r.setsFor('w1')).last;
    expect((c.secs, c.reps, c.meters, c.level), (1500, 25, 4000.0, 8.5));
    final r2 = await Repo.open('${dir.path}/back.db', factory: databaseFactoryFfi);
    await importBackup(r2, await exportBackup(r), replace: true);
    final back = await r2.setsFor('w1');
    expect([for (final x in back) (x.id, x.slot, x.secs, x.meters, x.level)], [for (final x in await r.setsFor('w1')) (x.id, x.slot, x.secs, x.meters, x.level)]);
    await r.close();
    await r2.close();
  });
}
