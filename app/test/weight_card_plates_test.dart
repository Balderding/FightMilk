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

/// #10 (MCP 12-02): the "Today's weight" card says the plates per side, with the plate maths
/// the workout screen already uses; only for plate-loaded lifts.
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());

  /// One-day plan with [ex] 3 × 8-10, and one finished workout at [pastKg] × 8.
  Future<AppState> make(WidgetTester t, String ex, Unit unit, double pastKg) async {
    final dir = Directory.systemTemp.createTempSync('wcplates');
    late AppState s;
    await t.runAsync(() async {
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: unit));
      await s.usePlan(Plan(name: 'Test', source: 'mine', days: [
        PlanDay(name: 'A', items: [PlanItem(exerciseId: ex, sets: 3, repLow: 8, repHigh: 10, restSec: 90)]),
      ]));
      await s.startWorkout();
      final it = s.session!.day.items.first;
      for (var i = 0; i < it.sets; i++) {
        await s.repo.logSet(s.session!.id, ex, pastKg, 8, slot: liftKey(it));
      }
      await s.finishWorkout();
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

  Future<void> open(WidgetTester t, AppState s) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: LogScreen(s: s)));
    await settle(t);
    final down = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
    await t.scrollUntilVisible(find.byKey(const Key('weightCard')), 150, scrollable: down);
    expect(find.byKey(const Key('weightCard')), findsOneWidget);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  String platesLine(WidgetTester t) =>
      t.widget<Text>(find.descendant(of: find.byKey(const Key('weightCardPlates')), matching: find.byType(Text))).data!;

  testWidgets('barbell in kg: 60 kg on a 20 kg bar is 20 a side', (t) async {
    final s = await make(t, 'bench_press', Unit.kg, 60);
    await open(t, s);
    expect(find.text('Use 60 kg'), findsOneWidget);
    expect(platesLine(t), 'Per side: 20');
    await close(t);
  });

  testWidgets('barbell in lb: 135 lb on a 45 lb bar is 45 a side', (t) async {
    final s = await make(t, 'bench_press', Unit.lb, fromUnit(135, Unit.lb));
    await open(t, s);
    expect(find.text('Use 135 lb'), findsOneWidget);
    expect(platesLine(t), 'Per side: 45');
    await close(t);
  });

  testWidgets('several plates a side are listed heaviest first', (t) async {
    final s = await make(t, 'bench_press', Unit.kg, 87.5); // 33.75 a side
    await open(t, s);
    expect(find.text('Use 87.5 kg'), findsOneWidget);
    expect(platesLine(t), 'Per side: 25 + 5 + 2.5 + 1.25');
    await close(t);
  });

  testWidgets('dumbbells have no plates line', (t) async {
    final s = await make(t, 'db_bench_press', Unit.kg, 24);
    await open(t, s);
    expect(find.byKey(const Key('weightCardPlates')), findsNothing);
    await close(t);
  });
}
