import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/export.dart' show workoutText;
import 'package:workout/data/past_workouts.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/history_screen.dart';
import 'package:workout/ui/log_screen.dart';
import 'package:workout/ui/share_card.dart' show workoutCard;
import 'package:workout/ui/theme.dart';

/// Wave 2 group F (work/BRIEF-WAVE2-2026-12-03.md, item A3): log a past workout; change a
/// finished workout's date, start and end; pause a running workout.
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  const benchItem = PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90);
  final noBody = Profile(goal: Goal.both, days: 3, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg);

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

  Future<AppState> app() async {
    final dir = Directory.systemTemp.createTempSync('w2f');
    final s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
    s.sounds.muted = true;
    await s.saveProfile(noBody);
    await s.usePlan(Plan(name: 'Test', source: 'mine', days: [
      const PlanDay(name: 'Day 1', items: [benchItem]),
      const PlanDay(name: 'Day 2', items: [PlanItem(exerciseId: 'squat', sets: 3, repLow: 5, repHigh: 5, restSec: 120)]),
    ]));
    return s;
  }

  Future<AppState> appT(WidgetTester t) async {
    late AppState s;
    await t.runAsync(() async => s = await app());
    return s;
  }

  group('pause', () {
    test('pause and resume add up; a second pause or resume changes nothing; a bad row reads as none', () async {
      final s = await app();
      final ses = await s.startWorkout();
      final t0 = DateTime(2026, 12, 1, 18);
      await s.repo.pauseSession(ses.id, at: t0);
      await s.repo.pauseSession(ses.id, at: t0.add(const Duration(minutes: 3))); // already paused
      var p = await s.repo.resumeSession(ses.id, at: t0.add(const Duration(minutes: 5)));
      expect(p.paused, isFalse);
      expect(p.ms, 5 * 60000);
      p = await s.repo.resumeSession(ses.id, at: t0.add(const Duration(minutes: 9))); // not paused
      expect(p.ms, 5 * 60000);
      await s.repo.pauseSession(ses.id, at: t0.add(const Duration(minutes: 20)));
      p = await s.repo.resumeSession(ses.id, at: t0.add(const Duration(minutes: 22)));
      expect(p.ms, 7 * 60000);
      expect((await s.repo.pausedMsAll())[ses.id], 7 * 60000);
      expect(PauseInfo.parse('not json').ms, 0);
      expect(activeMinutes(t0, t0.add(const Duration(minutes: 60)), 7 * 60000), 53);
      expect(activeMinutes(t0, t0.add(const Duration(minutes: 5)), 7 * 60000), 0, reason: 'never below zero');
      expect(activeMinutes(t0, null, 0), 0);
      // copy as text and the share card leave paused time out too
      final end = t0.add(const Duration(minutes: 60));
      expect(workoutText('Day 1', t0, end, const [], lib, Unit.kg, pausedMs: 7 * 60000), contains('(53 min)'));
      expect(workoutCard('Day 1', t0, end, const [], lib, Unit.kg, pausedMs: 7 * 60000).stats.first.$2, '53');
    });

    test('a workout finished while paused: the pause ends at the finish; reports leave paused time out', () async {
      final s = await app();
      final ses = await s.startWorkout();
      await s.repo.logSet(ses.id, 'bench_press', 60, 8, slot: 'bench_press');
      // started 70 min ago, paused 30 min of it (20 closed, 10 still running at the finish)
      final st = DateTime.now().subtract(const Duration(minutes: 70));
      await s.repo.db.update('session', {'started': st.millisecondsSinceEpoch}, where: 'id = ?', whereArgs: [ses.id]);
      await s.repo.pauseSession(ses.id, at: st.add(const Duration(minutes: 10)));
      await s.repo.resumeSession(ses.id, at: st.add(const Duration(minutes: 30)));
      await s.repo.pauseSession(ses.id, at: DateTime.now().subtract(const Duration(minutes: 10)));
      await s.finishWorkout();
      final p = await s.repo.pauseOf(ses.id);
      expect(p.paused, isFalse, reason: 'finishing ends the pause');
      expect(p.ms, closeTo(30 * 60000, 5000));
      final w = (await s.workouts()).singleWhere((x) => x.id == ses.id);
      expect(w.minutes, inInclusiveRange(39, 40));
      final d = (await s.workoutDates()).singleWhere((x) => x.id == ses.id);
      expect(d.minutes, w.minutes);
    });

    testWidgets('workout screen: Pause in the menu shows the banner and "Paused" on the clock; Resume ends it', (t) async {
      phone(t);
      final s = await appT(t);
      await t.runAsync(() => s.startWorkout());
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: LogScreen(s: s)));
      await settle(t);
      expect(find.byKey(const Key('pausedBanner')), findsNothing);
      await t.tap(find.byType(PopupMenuButton<String>).first);
      await settle(t, 12);
      expect(find.text('Pause workout'), findsOneWidget);
      await t.tap(find.text('Pause workout'));
      await settle(t);
      expect(find.byKey(const Key('pausedBanner')), findsOneWidget);
      expect(find.textContaining('Paused 0:'), findsOneWidget);
      expect((await t.runAsync(() => s.repo.pauseOf(s.session!.id)))!.paused, isTrue);
      await t.tap(find.byKey(const Key('resumeWorkout')));
      await settle(t);
      expect(find.byKey(const Key('pausedBanner')), findsNothing);
      expect((await t.runAsync(() => s.repo.pauseOf(s.session!.id)))!.paused, isFalse);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  });

  group('past workouts', () {
    test('a past workout: finished, in history with its sets timed inside it; the rotation does not move; the lift is worked out', () async {
      final s = await app();
      final before = await s.repo.lastDayIndex(s.plan!.id);
      final st = DateTime(2026, 11, 20, 18), end = DateTime(2026, 11, 20, 19);
      final ses = await s.repo.logPastSession(planId: s.plan!.id, dayIndex: 0, day: s.plan!.days[0], started: st, finished: end);
      for (var i = 0; i < 3; i++) {
        await s.repo.addPastSet(ses, 'bench_press', 80, 10);
      }
      await s.historyChanged(['bench_press']);
      final h = await s.repo.history();
      expect(h.single.id, ses.id);
      expect(h.single.finished, end);
      final sets = await s.repo.setsFor(ses.id);
      expect(sets.length, 3);
      expect([for (final x in sets) x.ord], [0, 1, 2]);
      for (final x in sets) {
        expect(!x.at!.isBefore(st) && !x.at!.isAfter(end), isTrue);
      }
      expect(await s.repo.lastDayIndex(s.plan!.id), before);
      expect(await s.repo.lift('bench_press'), isNotNull, reason: 'the sets moved the lift like any workout');
      expect(await s.repo.setsOf('bench_press'), hasLength(3));
    });

    test('an end before the start keeps a one-minute workout; sets never land after the end', () async {
      final s = await app();
      final st = DateTime(2026, 11, 20, 18);
      final ses = await s.repo.logPastSession(planId: '', dayIndex: -1, day: const PlanDay(name: 'Workout', items: []), started: st, finished: st);
      expect(ses.finished, st.add(const Duration(minutes: 1)));
      for (var i = 0; i < 4; i++) {
        await s.repo.addPastSet(ses, 'squat', 100, 5);
      }
      for (final x in await s.repo.setsFor(ses.id)) {
        expect(x.at!.isAfter(ses.finished!), isFalse);
      }
    });

    test('change the date and times: the sets move with the start and stay inside; a running workout is left alone', () async {
      final s = await app();
      final ses = await s.startWorkout();
      await s.repo.logSet(ses.id, 'bench_press', 60, 8, slot: 'bench_press');
      await s.repo.logSet(ses.id, 'bench_press', 60, 8, slot: 'bench_press');
      expect((await s.repo.setSessionTimes(ses.id, DateTime(2026, 1, 1), DateTime(2026, 1, 1, 1)))!.started.millisecondsSinceEpoch, ses.started.millisecondsSinceEpoch,
          reason: 'still running');
      await s.finishWorkout();
      final old = (await s.repo.session(ses.id))!;
      final oldSets = await s.repo.setsFor(ses.id);
      final ns = DateTime(2026, 11, 2, 7, 30), ne = DateTime(2026, 11, 2, 8, 15);
      final moved = (await s.repo.setSessionTimes(ses.id, ns, ne))!;
      expect(moved.started, ns);
      expect(moved.finished, ne);
      final sets = await s.repo.setsFor(ses.id);
      for (var i = 0; i < sets.length; i++) {
        final want = oldSets[i].at!.add(ns.difference(old.started));
        final clamp = want.isAfter(ne) ? ne : (want.isBefore(ns) ? ns : want);
        expect(sets[i].at, clamp);
      }
      // the week reports read the new date
      expect((await s.workoutDates()).single.start, ns);
      expect((await s.workouts()).single.minutes, 45);
    });

    testWidgets('History → Add a past workout: pick the day, keep yesterday 18:00-19:00, then its page with Add a set', (t) async {
      phone(t);
      final s = await appT(t);
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: HistoryScreen(s: s))));
      await settle(t);
      expect(find.byKey(const Key('addPastWorkout')), findsOneWidget);
      await t.tap(find.byKey(const Key('addPastWorkout')));
      await settle(t, 4);
      await t.tap(find.byKey(const Key('pastDay1')));
      await settle(t, 4);
      expect(find.byKey(const Key('ptSave')), findsOneWidget);
      await t.tap(find.byKey(const Key('ptSave')));
      await settle(t, 10);
      expect(find.byType(SessionDetail), findsOneWidget);
      expect(find.byKey(const Key('addPastSet')), findsOneWidget);
      expect(find.byKey(const Key('sesTimes')), findsOneWidget);
      expect(find.text('60 min'), findsOneWidget);
      final h = (await t.runAsync(() => s.repo.history()))!;
      expect(h.single.day.name, 'Day 2');
      final y = DateTime.now().subtract(const Duration(days: 1));
      expect(h.single.started, DateTime(y.year, y.month, y.day, 18));
      // add a set of the day's exercise
      await t.tap(find.byKey(const Key('addPastSet')));
      await settle(t, 4);
      await t.tap(find.byKey(const Key('pastEx:squat')));
      await settle(t, 4);
      await t.tap(find.byKey(const Key('pastSetSave')));
      await settle(t, 10);
      final sets = (await t.runAsync(() => s.repo.setsFor(h.single.id)))!;
      expect(sets.single.exerciseId, 'squat');
      expect(sets.single.reps, 5);
      // the menu has the date and time change
      await t.tap(find.byType(PopupMenuButton<String>));
      await settle(t, 12);
      expect(find.text('Change date and time'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  });
}
