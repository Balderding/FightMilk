import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/log_screen.dart';
import 'package:workout/ui/theme.dart';
import 'package:workout/ui/widgets.dart';

/// The ways for the weight to go up (2026-11-30), on the workout screen: the "Today's weight"
/// card, Russian 80%'s 6 sets and a pyramid's set-by-set weights.
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  final profile = Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg);
  const bench = 'bench_press';

  /// An app with a one-day plan: bench press 3 × 8-10; [past] = one finished workout at 60 kg × 8.
  Future<AppState> make(WidgetTester t, {String? method, bool past = true}) async {
    final dir = Directory.systemTemp.createTempSync('wmeth');
    late AppState s;
    await t.runAsync(() async {
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(profile);
      await s.usePlan(Plan(name: 'Test', source: 'mine', days: const [
        PlanDay(name: 'A', items: [PlanItem(exerciseId: bench, sets: 3, repLow: 8, repHigh: 10, restSec: 90)]),
      ]));
      if (method != null) await s.setScheme(bench, method);
      if (past) {
        await s.startWorkout();
        final it = s.session!.day.items.first;
        for (var i = 0; i < it.sets; i++) {
          await s.repo.logSet(s.session!.id, bench, 60, 8, slot: liftKey(it));
        }
        await s.finishWorkout();
      }
      await s.startWorkout();
      await s.saveSettings(s.settings.copyWith(weightLow: false)); // the card above the steppers, with Use (batch B #4 has its own test)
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
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: LogScreen(s: s)));
    await settle(t);
  }

  Finder downList() => find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
  Future<String> weightShown(WidgetTester t) async {
    final f = find.byWidgetPredicate((w) => w is BigStepper && w.unit == 'kg');
    // above the screen after a card went away, or not built yet further down
    if (f.evaluate().isEmpty) await t.drag(downList(), const Offset(0, 600));
    await t.pump();
    if (f.evaluate().isEmpty) await t.scrollUntilVisible(f, 150, scrollable: downList());
    return t.widget<BigStepper>(f).value;
  }

  testWidgets('the card shows last workout\'s weight; Use fills it; it is gone after the first set', (t) async {
    phone(t);
    final s = await make(t);
    await open(t, s);
    await t.scrollUntilVisible(find.byKey(const Key('weightCard')), 150, scrollable: downList());
    expect(find.byKey(const Key('weightCard')), findsOneWidget);
    expect(find.text('Use 60 kg'), findsOneWidget, reason: '3 × 8 at 60 (range 8-10): the same weight again');
    expect(find.textContaining('at 60 kg'), findsWidgets, reason: 'the Target line names the weight');

    // the stepper moved away, then Use puts the worked-out weight back
    await weightShown(t);
    await t.tap(find.descendant(of: find.byWidgetPredicate((w) => w is BigStepper && w.unit == 'kg'), matching: find.byIcon(Icons.remove)));
    await settle(t, 2);
    expect(await weightShown(t), '57.5');
    await t.scrollUntilVisible(find.byKey(const Key('useWeight')), -150, scrollable: downList());
    await t.ensureVisible(find.byKey(const Key('useWeight')));
    await t.pump();
    await t.tap(find.byKey(const Key('useWeight')));
    await settle(t, 2);
    expect(await weightShown(t), '60');
    expect(find.byKey(const Key('weightCard')), findsNothing, reason: 'answered: the card goes');

    // a set logged: the card does not come back, even on a fresh screen
    await t.tap(find.text('Done set')); // the bottom bar
    await settle(t, 12);
    final it = s.session!.day.items.first;
    expect((await t.runAsync(() => s.repo.setsFor(s.session!.id)))!.where((x) => x.key == liftKey(it) && x.counts).length, 1);
    await weightShown(t);
    expect(find.byKey(const Key('weightCard')), findsNothing);
    await open(t, s);
    await weightShown(t);
    expect(find.byKey(const Key('weightCard')), findsNothing, reason: 'after the first set, never');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('Change answers the card too', (t) async {
    phone(t);
    final s = await make(t);
    await open(t, s);
    await t.scrollUntilVisible(find.byKey(const Key('changeWeight')), 150, scrollable: downList()); // below the fold with the Swap/Skip/Note row up
    await t.ensureVisible(find.byKey(const Key('changeWeight')));
    await t.pump();
    await t.tap(find.byKey(const Key('changeWeight')));
    await settle(t, 4);
    await t.tap(find.descendant(of: find.byType(GridView), matching: find.text('55'))); // pick 55 kg
    await settle(t, 4);
    expect(await weightShown(t), '55');
    expect(find.byKey(const Key('weightCard')), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('Settings: the card switched off is not shown', (t) async {
    phone(t);
    final s = await make(t);
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(askWeight: false)));
    await open(t, s);
    expect(await weightShown(t), '60', reason: 'the weight is still filled in');
    expect(find.byKey(const Key('weightCard')), findsNothing);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('Russian 80%: the started workout has 6 sets of 2 at 80% of the max', (t) async {
    phone(t);
    final s = await make(t, method: 'russian80');
    final it = s.session!.day.items.first;
    expect(it.sets, 6);
    expect(it.repLow, 2);
    expect(it.repHigh, 2);
    final tg = (await t.runAsync(() => s.targetFor(it)))!;
    expect(tg.tm, isNotNull);
    expect(tg.kg, isNotNull);
    expect(tg.kg!, lessThan(tg.tm!));
    await open(t, s);
    await t.scrollUntilVisible(find.byKey(const Key('weightCard')), 150, scrollable: downList());
    expect(find.byKey(const Key('weightCard')), findsOneWidget);
    expect(find.textContaining('6 × 2'), findsWidgets);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('a program-free plan keeps 3 sets when the method does not lay out the day', (t) async {
    final s = await make(t, method: 'pyramid');
    expect(s.session!.day.items.first.sets, 3);
  });

  testWidgets('pyramid: each set heavier, the second set\'s weight differs from the first', (t) async {
    phone(t);
    final s = await make(t, method: 'pyramid');
    final it = s.session!.day.items.first;
    final tg = (await t.runAsync(() => s.targetFor(it)))!;
    expect(tg.perSet, isNotNull);
    expect(tg.perSet!.length, 3);
    expect(tg.perSet!.last, 60.0, reason: 'the last set is the work weight');
    expect(tg.perSet![0]!, lessThan(tg.perSet![1]!));
    await open(t, s);
    await t.scrollUntilVisible(find.byKey(const Key('weightCard')), 150, scrollable: downList());
    expect(find.byKey(const Key('weightCard')), findsOneWidget);
    final first = await weightShown(t);
    expect(double.parse(first), tg.perSet![0]);
    await t.scrollUntilVisible(find.byKey(const Key('useWeight')), -150, scrollable: downList());
    await t.ensureVisible(find.byKey(const Key('useWeight')));
    await t.pump();
    await t.tap(find.byKey(const Key('useWeight')));
    await settle(t, 2);
    await t.tap(find.text('Done set')); // the bottom bar
    await settle(t, 12);
    final second = await weightShown(t);
    expect(second, isNot(first));
    expect(double.parse(second), tg.perSet![1]);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('the plan sheet\'s "default" removes the exercise\'s own method', (t) async {
    final s = await make(t, method: 'waves', past: false);
    expect(s.exScheme[bench], 'waves');
    await t.runAsync(() => s.setScheme(bench, 'default'));
    expect(s.exScheme.containsKey(bench), isFalse);
  });

  test('old settings load: slow/fast speed becomes the method, the rest Steady', () {
    expect(Settings.fromJson(const {}).method, 'double');
    expect(Settings.fromJson(const {}).askWeight, isTrue);
    expect(Settings.fromJson(const {'progSpeed': 'fast'}).method, 'fast');
    expect(Settings.fromJson(const {'progSpeed': 'steady'}).method, 'double');
    final back = Settings.fromJson(const Settings().copyWith(method: 'pyramid', methodPct: 80, askWeight: false).toJson());
    expect((back.method, back.methodPct, back.askWeight), ('pyramid', 80, false));
  });
}
