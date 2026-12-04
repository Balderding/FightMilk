import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/gym.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/plates.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/gyms_screen.dart';
import 'package:workout/ui/lift_kit.dart';
import 'package:workout/ui/theme.dart';

/// Wave 2 group G: A4 (a unit and a step for one lift; body units of their own) and A5 (plates
/// you own; the bar per lift: trap bar, EZ bar, your own).
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  Exercise ex(String id) => lib.byId(id)!;

  tearDown(() {
    exerciseUnits.clear();
    exerciseSteps.clear();
  });

  group('A4 domain: a lift of its own', () {
    test('a 4.5 kg stack keeps its own multiples, the usual step otherwise', () {
      final m = ex('leg_press');
      expect(roundEx(13.5, m, Unit.kg), 15, reason: 'no own step: the 5 kg machine step');
      exerciseSteps['leg_press'] = 4.5;
      expect(roundEx(13.5, m, Unit.kg), closeTo(13.5, 1e-9));
      expect(roundEx(15, m, Unit.kg), closeTo(13.5, 1e-9));
      expect(stepOfEx(m, Unit.kg), 4.5);
    });

    test('a lb machine in a kg app rounds in pounds', () {
      final m = ex('leg_press');
      exerciseUnits['leg_press'] = Unit.lb;
      expect(unitOfEx(m, Unit.kg), Unit.lb);
      expect(unitOfEx(ex('bench_press'), Unit.kg), Unit.kg);
      final r = roundEx(50, m, Unit.kg); // 110.2 lb -> the 10 lb machine step: 110 lb
      expect(toUnit(r, Unit.lb), closeTo(110, 1e-6));
      expect(stepOfEx(m, Unit.kg), closeTo(lbToKg(10), 1e-9));
    });

    test('body weight in stone, sizes in inches', () {
      expect(bodyUnitOf('', Unit.kg), BodyUnit.kg);
      expect(bodyUnitOf('', Unit.lb), BodyUnit.lb);
      expect(bodyUnitOf('st', Unit.kg), BodyUnit.st);
      expect(lenUnitOf('in', Unit.kg), Unit.lb);
      expect(lenUnitOf('', Unit.kg), Unit.kg);
      expect(fmtBody(lbToKg(14 * 12 + 4), BodyUnit.st), '12 st 4 lb');
      expect(fmtBody(lbToKg(14 * 13), BodyUnit.st), '13 st');
      expect(fmtBody(80, BodyUnit.kg), '80 kg');
      expect(parseBody('12 4', BodyUnit.st), closeTo(lbToKg(172), 1e-9));
      expect(parseBody('12st 4lb', BodyUnit.st), closeTo(lbToKg(172), 1e-9));
      expect(parseBody('12.5', BodyUnit.st), closeTo(lbToKg(175), 1e-9));
      expect(parseBody('12 15', BodyUnit.st), isNull, reason: '15 lb is more than a stone');
      expect(parseBody('80,5', BodyUnit.kg), 80.5);
      expect(parseBody('abc', BodyUnit.lb), isNull);
      expect(fmtBodyChange(lbToKg(3), BodyUnit.st), '3 lb');
      expect(fmtLen(2.54 * 33, lenUnitOf('in', Unit.kg)), '33 in');
    });

    test('Settings keep the body units, and a bad one falls back', () {
      const st = Settings(bodyUnit: 'st', lenUnit: 'in');
      final back = Settings.fromJson(st.toJson());
      expect(back.bodyUnit, 'st');
      expect(back.lenUnit, 'in');
      final bad = <String>[];
      final odd = Settings.fromJson({...st.toJson(), 'bodyUnit': 'furlong', 'lenUnit': 7}, bad: bad);
      expect(odd.bodyUnit, '');
      expect(odd.lenUnit, '');
    });
  });

  group('A5 domain: plates you own, bars per lift', () {
    test('no counts: the plate maths is the same as before', () {
      final (pl, made) = platesFor(100, 20, defaultPlatesKg, Unit.kg);
      expect(pl, [25.0, 15.0]);
      expect(made, 100);
      final (pl2, _) = platesFor(100, 20, defaultPlatesKg, Unit.kg, pairs: {});
      expect(pl2, [25.0, 15.0]);
    });

    test('counted plates: never more than you own, the best mix below the total', () {
      // one pair of each: 40 a side wanted, 20+10+5+2.5+1.25 = 38.75 is the most there is
      final (pl, made) = platesFor(100, 20, const [20, 10, 5, 2.5, 1.25], Unit.kg, pairs: {20.0: 1, 10.0: 1, 5.0: 1, 2.5: 1, 1.25: 1});
      expect(pl, [20.0, 10.0, 5.0, 2.5, 1.25]);
      expect(made, closeTo(97.5, 1e-9));
      // biggest-first would take the 15 and stop at 15 a side; two 10s make the 20 asked for
      final (pl2, made2) = platesFor(60, 20, const [15, 10], Unit.kg, pairs: {15.0: 1, 10.0: 2});
      expect(pl2, [10.0, 10.0]);
      expect(made2, 60);
      // a size left out of the counts = plenty of it
      final (pl3, _) = platesFor(120, 20, const [20, 5], Unit.kg, pairs: {20.0: 1});
      expect(pl3, [20.0, 5.0, 5.0, 5.0, 5.0, 5.0, 5.0]);
      expect(plateLine(100, 20, const [20, 10], Unit.kg, pairs: {20.0: 1, 10.0: 1}), 'per side 20 + 10 ≈ 80');
    });

    test('trap bar and EZ bar weights', () {
      final trap = ex('trap_bar_deadlift'), ez = ex('ez_bar_curl'), bench = ex('bench_press');
      expect(barFor(trap, barKg: 20), 20, reason: 'not set: the barbell, as before');
      expect(barFor(trap, barKg: 20, trapKg: 27), 27);
      expect(barFor(ez, barKg: 20), isNull, reason: 'not set: a fixed-weight EZ bar, as before');
      expect(barFor(ez, barKg: 20, ezKg: 10), 10);
      expect(barFor(bench, barKg: 20, trapKg: 27, ezKg: 10), 20);
    });

    test('a gym keeps its counts and bars through JSON', () {
      final g = Gym(id: 'g', name: 'Garage', items: {'barbell', 'trap_bar', 'ez_bar'}, plates: [20, 10, 5], platesUnit: 'kg', pairs: {20.0: 2, 5.0: 1}, trapKg: 25, ezKg: 8);
      final back = Gym.fromJson(g.toJson());
      expect(back.pairs, {20.0: 2, 5.0: 1});
      expect(back.trapKg, 25);
      expect(back.ezKg, 8);
      const plain = Gym(id: 'h', name: 'Big gym', items: {'barbell'});
      expect(plain.toJson().containsKey('pairs'), isFalse);
      expect(Gym.fromJson(plain.toJson()).pairs, isNull);
      expect(Gym.fromJson({...g.toJson(), 'pairs': {'x': 2, '10': -1, '20': 'a'}}).pairs, isNull);
    });
  });

  group('app state', () {
    Future<AppState> make(Unit unit, {Gym? gym}) async {
      final dir = Directory.systemTemp.createTempSync('w2g');
      final s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: unit));
      if (gym != null) await s.saveGym(gym, use: true);
      await s.usePlan(Plan(name: 'Test', source: 'mine', days: [
        PlanDay(name: 'A', items: [
          PlanItem(exerciseId: 'leg_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90),
          PlanItem(exerciseId: 'trap_bar_deadlift', sets: 3, repLow: 5, repHigh: 8, restSec: 120),
        ]),
      ]));
      return s;
    }

    test('a lift in lb in a kg app: its unit sticks, targets round in lb', () async {
      final s = await make(Unit.kg);
      await s.setExUnit('leg_press', Unit.lb);
      expect(s.unitFor('leg_press'), Unit.lb);
      expect(s.unitFor('bench_press'), Unit.kg);
      await s.rebuildLib();
      expect(s.exUnit['leg_press'], 'lb', reason: 'kept in the exercise prefs');
      // a finished workout at 100 lb: the next target is a whole 10 lb machine step, not a kg one
      await s.startWorkout();
      final it = s.session!.day.items.first;
      for (var i = 0; i < it.sets; i++) {
        await s.repo.logSet(s.session!.id, 'leg_press', lbToKg(100), 8, slot: liftKey(it));
      }
      await s.finishWorkout();
      final t = await s.targetFor(s.plan!.days.first.items.first);
      final lb = toUnit(t.kg!, Unit.lb);
      expect((lb / 10 - (lb / 10).round()).abs(), lessThan(1e-6), reason: 'got $lb lb');
      await s.setExUnit('leg_press', null);
      expect(s.unitFor('leg_press'), Unit.kg);
      expect(exerciseUnits.containsKey('leg_press'), isFalse);
    });

    test('a 4.5 kg stack: the target stays on the stack', () async {
      final s = await make(Unit.kg);
      await s.setExStep('leg_press', 4.5);
      await s.startWorkout();
      final it = s.session!.day.items.first;
      for (var i = 0; i < it.sets; i++) {
        await s.repo.logSet(s.session!.id, 'leg_press', 45, 8, slot: liftKey(it));
      }
      await s.finishWorkout();
      final t = await s.targetFor(s.plan!.days.first.items.first);
      expect((t.kg! / 4.5 - (t.kg! / 4.5).round()).abs(), lessThan(1e-6), reason: 'got ${t.kg} kg');
    });

    test('own bar, gym trap bar and counted plates reach the plate maths', () async {
      final g = Gym(id: 'g', name: 'Garage', items: {'barbell', 'trap_bar', 'plates_loose'}, plates: [20, 10, 5], platesUnit: 'kg', pairs: {20.0: 1, 10.0: 1, 5.0: 1}, trapKg: 25);
      final s = await make(Unit.kg, gym: g);
      final trap = ex('trap_bar_deadlift');
      expect(s.barOf(trap), 25);
      final (pl, made) = s.platesOn(trap, 100)!;
      expect(pl, [20.0, 10.0, 5.0], reason: 'one pair of each');
      expect(made, 95);
      await s.setExBar('trap_bar_deadlift', 30);
      expect(s.barOf(trap), 30);
      expect(s.gymBarOf(trap), 25);
      await s.rebuildLib();
      expect(s.exBar['trap_bar_deadlift'], 30);
      await s.setExBar('trap_bar_deadlift', null);
      expect(s.barOf(trap), 25);
      // a dumbbell lift given a bar of its own gets plate maths (a loadable handle)
      await s.setExBar('db_curl', 2);
      expect(s.platesOn(ex('db_curl'), 12)!.$1, [5.0]);
    });
  });

  testWidgets('Plan sheet rows: own unit, a typed 4.5 step, own bar', (t) async {
    late AppState s;
    await t.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('w2gw');
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      await s.saveProfile(Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg));
    });
    final kit = LiftKit.of(s, 'leg_press');
    t.view.physicalSize = const Size(1080, 3400);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: SingleChildScrollView(child: LiftKitRows(s: s, e: ex('leg_press'), kit: kit)))));
    expect(find.text('Same as the app (kg)'), findsOneWidget);
    expect(find.text('4.5 kg'), findsOneWidget, reason: 'a stack step offered');
    await t.tap(find.text('Other'));
    await t.pump();
    await t.enterText(find.byKey(const Key('exStepField')), '7,5');
    await t.pump();
    expect(kit.stepKg, 7.5);
    await t.tap(find.text('lb'));
    await t.pump();
    expect(kit.unit, Unit.lb);
    expect(find.text('16.53'), findsOneWidget, reason: 'the typed step shown again in lb');
    await t.tap(find.text('My own bar weight'));
    await t.pump();
    await t.enterText(find.byKey(const Key('exBarField')), '0');
    await t.pump();
    expect(kit.barKg, 0);
    await t.runAsync(() => kit.save(s, 'leg_press'));
    expect(s.exUnit['leg_press'], 'lb');
    expect(s.exStep['leg_press'], 7.5);
    expect(s.exBar['leg_press'], 0);
    expect(exerciseSteps['leg_press'], 7.5);
  });

  testWidgets('Gym screen: count your plates, trap bar and EZ bar weights', (t) async {
    late AppState s;
    final g = Gym(id: 'g', name: 'Garage', items: {'barbell', 'trap_bar', 'ez_bar'}, plates: [20, 10, 5], platesUnit: 'kg');
    await t.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('w2gg');
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      await s.saveProfile(Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg));
      await s.saveGym(g, use: true);
    });
    t.view.physicalSize = const Size(1080, 3400);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Navigator(onGenerateRoute: (_) => MaterialPageRoute(builder: (_) => GymEditScreen(s: s, gym: g)))));
    final list = find.byType(Scrollable).first;
    await t.scrollUntilVisible(find.byKey(const Key('trapPills')), 200, scrollable: list);
    await t.ensureVisible(find.byKey(const Key('trapPills')));
    await t.pumpAndSettle();
    await t.tap(find.descendant(of: find.byKey(const Key('trapPills')), matching: find.text('25 kg')));
    await t.pump();
    await t.ensureVisible(find.byKey(const Key('ezPills')));
    await t.pumpAndSettle();
    await t.tap(find.descendant(of: find.byKey(const Key('ezPills')), matching: find.text('10 kg')));
    await t.pump();
    await t.scrollUntilVisible(find.byKey(const Key('pairsOpen')), 200, scrollable: list);
    await t.ensureVisible(find.byKey(const Key('pairsOpen')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('pairsOpen')));
    await t.pump();
    await t.scrollUntilVisible(find.byKey(const Key('pairs_20.0')), 200, scrollable: list);
    await t.ensureVisible(find.byKey(const Key('pairs_20.0')));
    await t.pumpAndSettle();
    await t.tap(find.descendant(of: find.byKey(const Key('pairs_20.0')), matching: find.byIcon(Icons.add)));
    await t.pump();
    expect(find.text('1 pair'), findsOneWidget);
    await t.tap(find.text('Save'));
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await t.pump();
    final saved = s.activeGym!;
    expect(saved.pairs, {20.0: 1});
    expect(saved.trapKg, 25);
    expect(saved.ezKg, 10);
    expect(s.barOf(ex('ez_bar_curl')), 10);
  });
}
