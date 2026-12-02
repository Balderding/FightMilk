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

/// #9 (MCP 12-02): small goldens of the parts used mid-workout (the bottom bar, the weight
/// card, a logged set row) at 100 % and 200 % text, and the bar left-handed. Not a screen
/// suite: each golden is one part. Font: the test font flutter_test loads by default (every
/// glyph a box), so the pictures are the same on every PC; they prove layout, size and
/// colour, not the letters. Each case also fails on an overflow or any other error.
/// Remake after an intended change: flutter test --update-goldens test/goldens_test.dart
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  const bench = 'bench_press';

  /// Bench press 3 × 8-10 with one past workout at 60 kg; [logged] sets already done today.
  Future<AppState> make(WidgetTester t, {int logged = 0}) async {
    final dir = Directory.systemTemp.createTempSync('golden');
    late AppState s;
    await t.runAsync(() async {
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg));
      await s.usePlan(Plan(name: 'Test', source: 'mine', days: const [
        PlanDay(name: 'A', items: [PlanItem(exerciseId: bench, sets: 3, repLow: 8, repHigh: 10, restSec: 90)]),
      ]));
      await s.startWorkout();
      final it = s.session!.day.items.first;
      for (var i = 0; i < it.sets; i++) {
        await s.repo.logSet(s.session!.id, bench, 60, 8, slot: liftKey(it));
      }
      await s.finishWorkout();
      await s.startWorkout();
      for (var i = 0; i < logged; i++) {
        await s.repo.logSet(s.session!.id, bench, 60, 9, slot: liftKey(s.session!.day.items.first));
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

  Future<void> open(WidgetTester t, AppState s, double scale) async {
    t.view.physicalSize = const Size(1080, 2340); // 393 × 851 dp
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: Builder(builder: (c) => MediaQuery(data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)), child: LogScreen(s: s))),
    ));
    await settle(t);
    expect(t.takeException(), isNull);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
    leftHandedLayout = false;
  }

  Finder down() => find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;

  for (final scale in [1.0, 2.0]) {
    final pc = '${(scale * 100).round()}';

    testWidgets('bottom bar at $pc %', (t) async {
      final s = await make(t);
      await open(t, s, scale);
      await expectLater(find.byKey(const Key('bottomBar')), matchesGoldenFile('goldens/bottom_bar_$pc.png'));
      expect(t.takeException(), isNull);
      await close(t);
    });

    testWidgets('bottom bar left-handed at $pc %', (t) async {
      final s = await make(t);
      await t.runAsync(() => s.saveSettings(s.settings.copyWith(leftHanded: true)));
      expect(leftHandedLayout, isTrue);
      await open(t, s, scale);
      await expectLater(find.byKey(const Key('bottomBar')), matchesGoldenFile('goldens/bottom_bar_left_$pc.png'));
      expect(t.takeException(), isNull);
      await close(t);
    });

    testWidgets('weight card at $pc %', (t) async {
      final s = await make(t);
      await open(t, s, scale);
      await t.scrollUntilVisible(find.byKey(const Key('weightCard')), 150, scrollable: down());
      await t.pump();
      await expectLater(find.byKey(const Key('weightCard')), matchesGoldenFile('goldens/weight_card_$pc.png'));
      expect(t.takeException(), isNull);
      await close(t);
    });

    testWidgets('a logged set row at $pc %', (t) async {
      final s = await make(t, logged: 1);
      await open(t, s, scale);
      final row = find.byWidgetPredicate((w) => w is Dismissible && '${w.key}'.contains('set-'));
      await t.scrollUntilVisible(row, 150, scrollable: down());
      await t.pump();
      await expectLater(row.first, matchesGoldenFile('goldens/set_row_$pc.png'));
      expect(t.takeException(), isNull);
      await close(t);
    });
  }
}
