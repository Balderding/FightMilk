import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/backup.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/cardio.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/meet_prep.dart';
import 'package:workout/domain/methods.dart';
import 'package:workout/domain/program.dart';
import 'package:workout/domain/programs.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/progression.dart';
import 'package:workout/domain/reports.dart';
import 'package:workout/domain/stats.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/domain/volume.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/services/notify.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/ex_photos.dart';
import 'package:workout/ui/pickers.dart' show exerciseInfo;
import 'package:workout/ui/log_screen.dart';
import 'package:workout/ui/meet_screen.dart';
import 'package:workout/ui/theme.dart';

/// Wave 2, group K: more kinds of training.
/// C17 cardio machines, C18 your own exercise photo, C22 the workout notification, B13 meet prep.
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  final tread = lib.byId('treadmill')!;
  final bench = lib.byId('bench_press')!;

  // ---------------- C17: cardio machines ----------------
  group('C17 cardio', () {
    test('four cardio machines: timed, no weight, a pseudo-muscle, their own icons', () {
      final c = [for (final e in lib.all) if (e.cardio) e.id];
      expect(c, unorderedEquals(['treadmill', 'exercise_bike', 'rowing_machine', 'elliptical']));
      for (final id in c) {
        final e = lib.byId(id)!;
        expect(e.timed && e.bodyweight && !e.compound, isTrue, reason: id);
        expect(e.primary, ['cardio']);
        expect(File('assets/icons/${e.icon}.svg').existsSync(), isTrue, reason: id);
      }
      expect(bench.cardio, isFalse);
    });

    test('never picked for plans, swaps or programs; added by hand as one 20-minute stretch', () {
      expect(lib.usable(tread, Equipment.values.toSet(), {}), isFalse);
      expect(lib.available(Equipment.values.toSet(), {}).where((e) => e.cardio), isEmpty);
      final it = cardioItem(tread);
      expect((it.sets, it.repLow, it.repHigh), (1, 20, 20));
      expect(dayMinutes(PlanDay(name: 'C', items: [it]), lib), 21, reason: 'a day with 20 minutes of cardio takes about 21 minutes');
    });

    test('a cardio set adds no muscle sets and no volume', () {
      expect(setShare(tread), isEmpty);
      final now = DateTime(2026, 12, 3, 12);
      final strength = [for (var i = 0; i < 3; i++) SetLog(id: 'b$i', sessionId: 'w', exerciseId: 'bench_press', kg: 80, reps: 8, at: now)];
      final cardio = SetLog(id: 'c', sessionId: 'w', exerciseId: 'treadmill', kg: 0, reps: 30, secs: 1800, meters: 5000, level: 10, at: now);
      final a = weeklyMuscles(strength, lib, now, 1), b = weeklyMuscles([...strength, cardio], lib, now, 1);
      expect(b.sets, a.sets);
      expect(b.kg, a.kg);
    });

    test('progression leaves cardio alone, and bench progression is the same with cardio in the log', () {
      final st = LiftState(exerciseId: 'treadmill', workKg: 0, workReps: 20);
      final c = [SetLog(exerciseId: 'treadmill', kg: 0, reps: 30, secs: 1800)];
      expect(identical(nextLift(st, tread, c, Unit.kg), st), isTrue);
      expect(identical(nextLiftBy(st, tread, c, Unit.kg), st), isTrue);
    });

    test('records: longest and farthest (km), never a weight record', () {
      final l = [
        SetLog(id: 'a', sessionId: 'w1', exerciseId: 'treadmill', kg: 0, reps: 20, secs: 1200, meters: 3000, at: DateTime(2026, 11, 1)),
        SetLog(id: 'b', sessionId: 'w2', exerciseId: 'treadmill', kg: 0, reps: 30, secs: 1800, meters: 5200, at: DateTime(2026, 11, 8)),
      ];
      expect(recordKinds(tread, l), [RecordKind.longestHold, RecordKind.farthest]);
      final cur = currentRecords(recordHistory(l, tread));
      expect(recordText(cur[RecordKind.longestHold]!, Unit.kg), '30:00');
      expect(recordText(cur[RecordKind.farthest]!, Unit.kg), '5.2 km');
    });

    test('words: one set, distances in km or miles, the treadmill speed in mph for lb users', () {
      final x = SetLog(exerciseId: 'treadmill', kg: 0, reps: 25, secs: 1500, meters: 4200, level: 9.5);
      expect(cardioSetText(x, tread, Unit.kg), '25:00 · 4.2 km · 9.5 km/h');
      expect(cardioSetText(x, tread, Unit.lb), '25:00 · 2.61 mi · 5.9 mph');
      final bike = lib.byId('exercise_bike')!;
      expect(cardioSetText(SetLog(exerciseId: bike.id, kg: 0, reps: 30, secs: 1800, level: 8), bike, Unit.kg), '30:00 · level 8');
      expect(levelStored(levelShown(10, tread, Unit.lb), tread, Unit.lb), closeTo(10, 1e-9));
      expect(fromDist(toDist(1234, Unit.lb), Unit.lb), closeTo(1234, 1e-9));
      expect(repsSuffix(tread), ' min');
      expect(repsSuffix(lib.byId('plank')!), ' s');
      expect(repsSuffix(bench), '');
    });

    test('reports: strength numbers are the same with cardio; cardio has its own weeks', () {
      final now = DateTime(2026, 12, 3, 18);
      final t0 = DateTime(2026, 12, 2, 10);
      final ws = [Workout('w', t0, 60)];
      final strength = [for (var i = 0; i < 3; i++) SetLog(id: 'b$i', sessionId: 'w', exerciseId: 'bench_press', kg: 80, reps: 8, at: t0)];
      final cardio = SetLog(id: 'c', sessionId: 'w', exerciseId: 'rowing_machine', kg: 0, reps: 20, secs: 1200, meters: 4000, at: t0);
      final a = reportFor(DateTime(2026, 11, 30), now, ws, strength, lib), b = reportFor(DateTime(2026, 11, 30), now, ws, [...strength, cardio], lib);
      expect((b.sets, b.reps, b.volume, b.records), (a.sets, a.reps, a.volume, a.records));
      expect(b.muscles, a.muscles);
      final weeks = cardioWeeks([...strength, cardio], lib, now, 4);
      expect(weeks.length, 4);
      expect((weeks.last.sessions, weeks.last.minutes, weeks.last.meters), (1, 20, 4000));
      expect(weeks.first.isEmpty, isTrue);
      expect(cardioWeeksSummary(weeks, Unit.kg), 'This week: 1 workout · 20 min · 4 km. Average over 4 weeks: 5 min a week.');
      expect(cardioWeeksSummary(cardioWeeks(strength, lib, now, 4), Unit.kg), 'No cardio logged in these weeks.');
    });

    test('the level column: logged, changed, kept by a backup; the database is at version 4', () async {
      final dir = Directory.systemTemp.createTempSync('w2k');
      final r = await Repo.open('${dir.path}/c.db', factory: databaseFactoryFfi);
      expect((await r.db.rawQuery('PRAGMA user_version')).first['user_version'], 5); // 5 since the Meal Plan
      final day = PlanDay(name: 'A', items: [cardioItem(tread)]);
      final ses = await r.startSession(Plan(name: 'T', source: 'mine', days: [day]), 0, day);
      final x = await r.logSet(ses.id, 'treadmill', 0, 30, secs: 1800, meters: 5000, level: 10);
      var back = (await r.setsFor(ses.id)).single;
      expect((back.secs, back.meters, back.level, back.kg), (1800, 5000.0, 10.0, 0.0));
      await r.updateCardio(x.id, 1500, 4000, 9);
      back = (await r.setsFor(ses.id)).single;
      expect((back.secs, back.reps, back.meters, back.level), (1500, 25, 4000.0, 9.0));
      final file = await exportBackup(r);
      final r2 = await Repo.open('${dir.path}/d.db', factory: databaseFactoryFfi);
      await importBackup(r2, file, replace: true);
      final again = (await r2.setsFor(ses.id)).single;
      expect((again.secs, again.meters, again.level), (1500, 4000.0, 9.0));
      await r.close();
      await r2.close();
    });

    test('a workout with cardio: the bench lifts the same next time as without it', () async {
      Future<LiftState?> run(bool withCardio) async {
        final dir = Directory.systemTemp.createTempSync('w2k');
        final s = await AppState.forTest(await Repo.open('${dir.path}/a.db', factory: databaseFactoryFfi), PackStore(dir.path), lib);
        await s.saveProfile(Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg));
        await s.usePlan(Plan(name: 'T', source: 'mine', days: [
          PlanDay(name: 'A', items: [PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90)]),
        ]));
        await s.startWorkout();
        if (withCardio) await s.addToToday(tread);
        final it = s.session!.day.items.first;
        for (var i = 0; i < 3; i++) {
          await s.repo.logSet(s.session!.id, 'bench_press', 80, 10, slot: liftKey(it));
        }
        if (withCardio) {
          expect(s.session!.day.items.last.exerciseId, 'treadmill');
          await s.repo.logSet(s.session!.id, 'treadmill', 0, 20, secs: 1200, meters: 3000, level: 9, slot: 'treadmill');
        }
        await s.finishWorkout();
        final st = await s.repo.lift(liftKey(it));
        if (withCardio) {
          final c = await s.repo.lift('treadmill');
          expect(c == null || c.workKg == 0, isTrue, reason: 'no weight for cardio');
        }
        await s.repo.close();
        return st;
      }

      final a = await run(false), b = await run(true);
      expect(b!.workKg, a!.workKg);
      expect(b.workKg, greaterThan(80));
      expect(b.why, a.why);
    });

    testWidgets('the workout screen: minutes, distance and level instead of weight and reps; Done logs them', (t) async {
      final dir = Directory.systemTemp.createTempSync('w2kw');
      late AppState s;
      await t.runAsync(() async {
        s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
        s.sounds.muted = true;
        await s.saveProfile(Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg));
        await s.usePlan(Plan(name: 'T', source: 'mine', days: [
          PlanDay(name: 'A', items: [cardioItem(tread), PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90)]),
        ]));
        await s.startWorkout();
      });
      t.view.physicalSize = const Size(1080, 2340);
      t.view.devicePixelRatio = 2.75;
      addTearDown(t.view.reset);
      Future<void> settle([int n = 8]) async {
        for (var i = 0; i < n; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
          await t.pump(const Duration(milliseconds: 50));
        }
      }

      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: LogScreen(s: s)));
      await settle();
      expect(find.byKey(const Key('cardioInputs')), findsOneWidget);
      expect(find.byKey(const Key('jumpChips')), findsNothing);
      expect(find.text('Target 1 × 20 min'), findsOneWidget);
      final down = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
      await t.scrollUntilVisible(find.byKey(const Key('cardioLevel')), 150, scrollable: down);
      await t.drag(down, const Offset(0, -150)); // clear of the bottom bar
      await settle(2);
      // distance +0.1 twice, level +0.5 (treadmill speed) four times
      for (final (k, n) in const [('cardioDist', 2), ('cardioLevel', 4)]) {
        final plus = find.descendant(of: find.byKey(Key(k)), matching: find.byIcon(Icons.add));
        for (var i = 0; i < n; i++) {
          await t.tap(plus.first);
          await t.pump();
        }
      }
      await t.tap(find.text('Done set'));
      await settle();
      late List<SetLog> sets;
      await t.runAsync(() async => sets = await s.repo.setsFor(s.session!.id));
      final x = sets.single;
      expect((x.exerciseId, x.kg, x.reps, x.secs, x.meters, x.level), ('treadmill', 0.0, 20, 1200, 200.0, 2.0));
      await t.pumpWidget(const SizedBox());
      await settle(2);
      await t.runAsync(() => s.repo.close());
    });
  });

  // ---------------- C18: your own photo of a machine or exercise ----------------
  group('C18 exercise photo', () {
    Future<AppState> app(Directory dir, {DatabaseFactory? f}) async {
      final s = await AppState.forTest(await Repo.open('${dir.path}/p.db', factory: f ?? databaseFactoryFfi), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg));
      return s;
    }

    test('kept in the app folder, replaced by a new one, removed on request; survives a reload', () async {
      final dir = Directory.systemTemp.createTempSync('w2kp');
      final s = await app(dir);
      expect(s.exPhotos.pathOf('leg_press'), isNull);
      await s.exPhotos.set('leg_press', [1, 2, 3]);
      final first = s.exPhotos.pathOf('leg_press')!;
      expect(File(first).readAsBytesSync(), [1, 2, 3]);
      expect(first, startsWith(s.exPhotos.dir));
      await s.exPhotos.set('leg_press', [4, 5]);
      final second = s.exPhotos.pathOf('leg_press')!;
      expect(second, isNot(first));
      expect(File(first).existsSync(), isFalse, reason: 'the old copy is replaced');
      await s.reload();
      expect(s.exPhotos.pathOf('leg_press'), second);
      await s.exPhotos.remove('leg_press');
      expect(s.exPhotos.pathOf('leg_press'), isNull);
      expect(File(second).existsSync(), isFalse);
      await s.repo.close();
    });

    test('never in a backup file; a restore keeps the photos on this phone', () async {
      final dir = Directory.systemTemp.createTempSync('w2kp');
      final s = await app(dir);
      await s.exPhotos.set('treadmill', [9, 9]);
      final file = await exportBackup(s.repo);
      expect(file, isNot(contains('ex_photos')));
      await importBackup(s.repo, file, replace: true);
      await s.reload();
      expect(s.exPhotos.pathOf('treadmill'), isNotNull);
      expect(deviceOnlyKeys, contains('ex_photos'));
      await s.repo.close();
    });

    testWidgets('Add photo in the exercise info; the workout screen shows it', (t) async {
      final dir = Directory.systemTemp.createTempSync('w2kpw');
      late AppState s;
      await t.runAsync(() async {
        s = await app(dir, f: databaseFactoryFfiNoIsolate);
        await s.usePlan(Plan(name: 'T', source: 'mine', days: [
          PlanDay(name: 'A', items: [PlanItem(exerciseId: 'leg_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90)]),
        ]));
      });
      final keep = pickExPhoto;
      addTearDown(() => pickExPhoto = keep);
      pickExPhoto = () async => [1, 2, 3, 4];
      t.view.physicalSize = const Size(1080, 2340);
      t.view.devicePixelRatio = 2.75;
      addTearDown(t.view.reset);
      Future<void> settle([int n = 6]) async {
        for (var i = 0; i < n; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
          await t.pump(const Duration(milliseconds: 50));
        }
      }

      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Builder(builder: (c) => TextButton(onPressed: () => exerciseInfo(c, s, lib.byId('leg_press')!), child: const Text('info')))));
      await t.tap(find.text('info'));
      await settle();
      expect(find.byKey(const Key('exPhotoRow')), findsOneWidget);
      expect(find.text('Add photo'), findsOneWidget);
      await t.ensureVisible(find.byKey(const Key('exPhotoAdd')));
      await t.pump();
      await t.tap(find.byKey(const Key('exPhotoAdd')));
      await settle(12);
      expect(s.exPhotos.pathOf('leg_press'), isNotNull);
      expect(find.text('Change'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await t.runAsync(() => s.startWorkout());
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: LogScreen(s: s)));
      await settle();
      expect(find.byKey(const Key('exPhotoThumb')), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await settle(2);
      await t.runAsync(() => s.repo.close());
    });
  });

  // ---------------- C22: the workout notification ----------------
  group('C22 workout notification', () {
    test('quiet and ongoing, with a clock from the start', () {
      final t0 = DateTime(2026, 12, 3, 18);
      final d = Notifier.workoutDetails(t0);
      expect(d.channelId, 'workout_live');
      expect((d.ongoing, d.playSound, d.enableVibration, d.usesChronometer), (true, false, false, true));
      expect(d.importance, Importance.low);
      expect(d.when, t0.millisecondsSinceEpoch);
    });

    testWidgets('only while a workout runs: the set and its target, then the next exercise; a switch turns it off', (t) async {
      final dir = Directory.systemTemp.createTempSync('w2kn');
      late AppState s;
      await t.runAsync(() async {
        s = await AppState.forTest(await Repo.open('${dir.path}/n.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
        s.sounds.muted = true;
        await s.saveProfile(Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg));
        await s.usePlan(Plan(name: 'T', source: 'mine', days: [
          PlanDay(name: 'Push', items: [
            PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90),
            PlanItem(exerciseId: 'overhead_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90),
          ]),
        ]));
      });
      expect(s.settings.workoutNotice, isTrue, reason: 'on by default');
      expect(s.workoutNoticeText, isNull, reason: 'no workout running');
      await t.runAsync(() => s.startWorkout());
      expect(s.workoutNoticeText, ('Workout: Push', 'Workout running: tap to go back to your sets'));
      t.view.physicalSize = const Size(1080, 2340);
      t.view.devicePixelRatio = 2.75;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: LogScreen(s: s)));
      for (var i = 0; i < 8; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await t.pump(const Duration(milliseconds: 50));
      }
      final (title, body) = s.workoutNoticeText!;
      expect(title, 'Workout: Push');
      expect(body, startsWith('Bench press · Set 1/3 · '));
      expect(body, endsWith('. Then: Overhead press'));
      s.appPaused(); // the notifier is not started in tests: this only must not throw
      s.appResumed();
      await t.runAsync(() => s.saveSettings(s.settings.copyWith(workoutNotice: false)));
      expect(s.workoutNoticeText, isNull, reason: 'turned off in Settings');
      await t.runAsync(() => s.saveSettings(s.settings.copyWith(workoutNotice: true)));
      await t.pumpWidget(const SizedBox());
      await t.runAsync(() => s.throwAwayWorkout());
      expect(s.workoutNoticeText, isNull);
      expect(s.workoutLine, isEmpty);
      await t.runAsync(() => s.repo.close());
    });
  });

  // ---------------- B13: count back from a meet date ----------------
  group('B13 meet prep', () {
    final profile = Profile(goal: Goal.powerlifting, days: 3, minutes: 75, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg);

    test('weeks to the meet count the meet week; a past meet is 0', () {
      final wed = DateTime(2026, 12, 3, 20);
      expect(weeksToMeet(wed, DateTime(2026, 12, 3)), 1);
      expect(weeksToMeet(wed, DateTime(2026, 12, 9)), 1);
      expect(weeksToMeet(wed, DateTime(2026, 12, 10)), 2);
      expect(weeksToMeet(wed, DateTime(2027, 2, 25)), 13);
      expect(weeksToMeet(wed, DateTime(2026, 12, 1)), 0);
    });

    test('phases count back from the meet: meet week, 1 taper, up to 3 peak, the rest strength', () {
      expect(meetPhases(10), [...List.filled(5, 'strength'), 'peak', 'peak', 'peak', 'taper', 'meet']);
      expect(meetPhases(4), ['peak', 'peak', 'taper', 'meet']);
      expect(meetPhases(3), ['peak', 'taper', 'meet']);
      expect(meetPhases(2), ['taper', 'meet'], reason: 'too close: only the last weeks, so the meet week is the meet (wave 3 A)');
      expect(meetPhases(1), ['meet']);
      expect(meetPhases(0), ['meet'], reason: 'a past date: the shortest layout');
      expect(meetPhases(30).length, meetMaxWeeks);
    });

    test('every length builds a program: sets parse, the heaviest single is 95% in the last peak week, the meet week is light', () {
      for (var w = meetMinWeeks; w <= meetMaxWeeks; w++) {
        final t = meetTemplate(w);
        expect(t.weeks.length, w);
        expect(t.tmBasis, '1rm');
        final plan = buildProgram(t, profile, lib);
        expect(plan.program!.id, 'meet_prep');
        expect(plan.weeksPerCycle, w);
        double top(List<TDay> week) => [
              for (final d in week)
                for (final it in d.items) ...parseSets(it.sets).map((x) => x.pct ?? 0)
            ].reduce((a, b) => a > b ? a : b);
        final tops = [for (final wk in t.weeks) top(wk)];
        expect(tops.reduce((a, b) => a > b ? a : b), closeTo(0.95, 1e-9), reason: 'weeks $w');
        expect(tops[w - 3], closeTo(0.95, 1e-9), reason: 'the last peak week is the heaviest');
        expect(tops.last, lessThanOrEqualTo(0.85), reason: 'the meet week is light');
        expect(t.weeks.last.first.name, 'Openers');
        expect(programMaxes(plan).keys, containsAll(meetLifts));
      }
    });

    test('opt-in: not in the program library, so no plan changes until it is started', () {
      expect(programTemplates.where((t) => t.id == 'meet_prep'), isEmpty);
      expect(templateById('meet_prep'), isNull);
    });

    test('attempt picks: about 91, 96 and 101%, on 2.5 kg', () {
      final a = attemptPicks(200);
      expect((a.opener, a.second, a.third), (180.0, 190.0, 202.5));
      expect(attemptsText(200, Unit.kg), 'Opener 180 · second 190 · third 202.5 kg');
      final b = attemptPicks(143);
      for (final v in [b.opener, b.second, b.third]) {
        expect(v % 2.5, 0);
      }
    });

    testWidgets('started from its 1-rep maxes, the meet date kept (backup too), the screen shows weeks to go and attempts', (t) async {
      final dir = Directory.systemTemp.createTempSync('w2km');
      late AppState s;
      final meet = DateTime.now().add(const Duration(days: 7 * 8));
      await t.runAsync(() async {
        s = await AppState.forTest(await Repo.open('${dir.path}/m.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
        s.sounds.muted = true;
        await s.saveProfile(profile);
        await s.makeBuiltInPlan();
        await s.startProgram(buildProgram(meetTemplate(weeksToMeet(DateTime.now(), meet)), profile, lib), {'back_squat': 200, 'bench_press': 140, 'deadlift': 240});
        await saveMeet(s, meet);
      });
      expect(s.plan!.program!.id, 'meet_prep');
      late DateTime? back;
      late String file;
      await t.runAsync(() async {
        back = await savedMeet(s);
        file = await exportBackup(s.repo);
      });
      expect(back, DateTime(meet.year, meet.month, meet.day));
      expect(file, contains('"meet"'));
      t.view.physicalSize = const Size(1080, 2340);
      t.view.devicePixelRatio = 2.75;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: MeetScreen(s: s)));
      for (var i = 0; i < 8; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(find.byKey(const Key('meetStatus')), findsOneWidget);
      expect(find.textContaining('Meet in '), findsOneWidget);
      await t.scrollUntilVisible(find.byKey(const Key('attempts-deadlift')), 150, scrollable: find.byType(Scrollable).first);
      await t.pump();
      expect(find.text('Opener 180 · second 190 · third 202.5 kg  (max 200)'), findsOneWidget);
      expect(find.textContaining('a 9-week program'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await t.runAsync(() => s.repo.close());
    });
  });
}
