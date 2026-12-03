import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/domain/programs.dart';
import 'package:workout/domain/program.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/log_screen.dart';
import 'package:workout/ui/pickers.dart';
import 'package:workout/ui/settings_screen.dart';
import 'package:workout/ui/theme.dart';

/// 0.9.9 bug batch (MCP for the user 12-02): each bug gets a test that failed before its fix.
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());

  /// A one-day plan of [items], one finished workout (every set at 50 kg × 8) so weights are filled,
  /// then today's workout started. The weight card is off: Done set logs straight away.
  Future<AppState> make(WidgetTester t, List<PlanItem> items) async {
    final dir = Directory.systemTemp.createTempSync('bugs099');
    late AppState s;
    await t.runAsync(() async {
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg));
      await s.saveSettings(s.settings.copyWith(askWeight: false));
      await s.usePlan(Plan(name: 'Test', source: 'mine', days: [PlanDay(name: 'A', items: items)]));
      await s.startWorkout();
      for (final it in s.session!.day.items) {
        for (var i = 0; i < it.sets; i++) {
          await s.repo.logSet(s.session!.id, it.exerciseId, 50, 8, slot: liftKey(it));
        }
      }
      await s.finishWorkout();
      await s.startWorkout();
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
  }

  Future<void> close(WidgetTester t, AppState s) async {
    s.stopRest();
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  Future<void> tapText(WidgetTester t, String text) async {
    final f = find.text(text);
    if (f.evaluate().isEmpty) {
      final down = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
      await t.scrollUntilVisible(f, 150, scrollable: down);
    }
    // to the middle of the screen, clear of the bottom bar (a button in the bar stays where it is)
    await t.runAsync(() => Scrollable.ensureVisible(t.element(f.first), alignment: 0.5));
    await settle(t, 3);
    await t.tap(f.first);
    await settle(t);
  }

  testWidgets('bug 1: moving on past an offered drop set keeps the rest timer for the next lift', (t) async {
    final s = await make(t, [
      PlanItem(exerciseId: 'bench_press', sets: 1, repLow: 8, repHigh: 10, restSec: 90, style: 'drop'),
      PlanItem(exerciseId: 'lat_pulldown', sets: 2, repLow: 8, repHigh: 10, restSec: 90),
    ]);
    await open(t, s);
    await tapText(t, 'Done set'); // bench's only set: a drop set is offered
    expect(find.text('Done: drop set'), findsOneWidget);
    await t.tap(find.widgetWithText(ChoiceChip, '2')); // skip the drop set: on to the pulldown by its chip
    await settle(t);
    s.stopRest();
    await tapText(t, 'Done set');
    expect(s.restLeft, isNotNull, reason: 'no rest after a normal set: the skipped drop offer was still on');
    expect(s.restLeft!.inSeconds, greaterThan(20));
    await close(t, s);
  });

  testWidgets('bug 2: the rest-end alert also sounds on another tab, once, and never twice with the workout screen', (t) async {
    final s = await make(t, [PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90)]);
    // on another tab (no workout screen open), app in front: the rest runs out
    s.startRest(const Duration(seconds: 30));
    s.restAlertTick();
    expect(s.restAlertsElsewhere, 0, reason: 'not over yet');
    s.restEnd = DateTime.now().subtract(const Duration(seconds: 1));
    s.restAlertTick();
    expect(s.restAlertsElsewhere, 1, reason: 'the end of a rest made no sound outside the workout screen');
    s.restAlertTick();
    expect(s.restAlertsElsewhere, 1, reason: 'one alert per rest');
    // with the workout screen open it beeps itself: nothing from here
    s.startRest(const Duration(seconds: 30));
    s.restScreens++;
    s.restEnd = DateTime.now().subtract(const Duration(seconds: 1));
    s.restAlertTick();
    s.restScreens--;
    s.restAlertTick(); // leaving the screen after it beeped: no second alert
    expect(s.restAlertsElsewhere, 1);
    s.stopRest();
  });

  testWidgets('bug 2: the workout screen counts itself open while it is up', (t) async {
    final s = await make(t, [PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90)]);
    expect(s.restScreens, 0);
    await open(t, s);
    expect(s.restScreens, 1);
    await close(t, s);
    expect(s.restScreens, 0);
  });

  testWidgets('bug 3: when every set is done, the spot where Finish was never logs a set', (t) async {
    final s = await make(t, [PlanItem(exerciseId: 'bench_press', sets: 1, repLow: 8, repHigh: 10, restSec: 90)]);
    await open(t, s);
    final bar = find.byKey(const Key('bottomBar'));
    final finishAt = t.getCenter(find.descendant(of: bar, matching: find.text('Finish')));
    await tapText(t, 'Done set'); // the only set: all done
    expect(find.descendant(of: bar, matching: find.text('+ Set')), findsNothing);
    final n = (await t.runAsync(() => s.repo.setsFor(s.session!.id)))!.length;
    await t.tapAt(finishAt); // muscle memory: where Finish was
    await settle(t);
    expect((await t.runAsync(() => s.repo.setsFor(s.session!.id)))!.length, n, reason: 'a phantom set was logged');
    expect(find.text('Finish workout?').evaluate().isNotEmpty || find.text('Workout done').evaluate().isNotEmpty, isTrue, reason: 'it should open Finish');
    await close(t, s);
  });

  testWidgets('bug 11: a rest you set on the exercise wins over Smart rest and a fixed rest', (t) async {
    for (final fixed in [null, 60]) {
      final s = await make(t, [
        PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 240, ownRest: true),
        PlanItem(exerciseId: 'lat_pulldown', sets: 3, repLow: 8, repHigh: 10, restSec: 240), // the plan maker's: Smart decides
      ]);
      await t.runAsync(() => s.saveSettings(fixed == null ? s.settings.copyWith(smartRest: true, planRest: true) : s.settings.copyWith(rest: fixed)));
      await open(t, s);
      await tapText(t, 'Done set');
      expect(s.restLeft!.inSeconds, inInclusiveRange(235, 240), reason: 'own rest 240 s, fixed=$fixed');
      s.stopRest();
      await t.tap(find.widgetWithText(ChoiceChip, '2'));
      await settle(t);
      await tapText(t, 'Done set');
      expect(s.restLeft!.inSeconds, lessThan(235), reason: "the plan maker's rest is not your own, fixed=$fixed");
      await close(t, s);
    }
  });

  test('bug 11: own rest survives saving the plan, and plans without it read as before', () {
    const a = PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 240, ownRest: true);
    expect(PlanItem.fromJson(a.toJson()).ownRest, isTrue);
    expect(PlanItem.fromJson({'exercise': 'bench_press', 'sets': 3, 'repLow': 8, 'repHigh': 10, 'rest': 90}).ownRest, isFalse);
    expect(a.copyWith(sets: 4).ownRest, isTrue);
    expect(const PlanItem(exerciseId: 'x', sets: 3, repLow: 8, repHigh: 10, restSec: 90).toJson().containsKey('ownRest'), isFalse);
  });

  testWidgets('bug 12: a swap made on the Plan screen does not offer "Just today" (it always changes the plan)', (t) async {
    final s = await make(t, [PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90)]);
    (Exercise, bool)? got;
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
        theme: buildTheme(),
        home: Builder(builder: (c) => Scaffold(body: Center(child: TextButton(onPressed: () async => got = await swapSheet(c, s, lib.byId('bench_press')!, askWhen: false), child: const Text('go')))))));
    await t.tap(find.text('go'));
    await settle(t);
    await t.tap(find.byType(ListTile).first);
    await settle(t);
    expect(find.text('Just today'), findsNothing);
    expect(got, isNotNull);
    expect(got!.$2, isTrue);
    // the Plan screen asks this way; today's workout (the log screen) still asks
    expect(File('lib/ui/plan_screen.dart').readAsStringSync(), contains('askWhen: false'));
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('bug 13: a lift that goes up "By feel" shows the effort taps it needs, with the chips switch off', (t) async {
    for (final m in ['by_feel', 'double']) {
      final s = await make(t, [PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90)]);
      await t.runAsync(() => s.saveSettings(s.settings.copyWith(method: m, effortChips: false, rest: 120)));
      expect(s.settings.effortChips, isFalse);
      await open(t, s);
      await tapText(t, 'Done set');
      final down = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
      await t.scrollUntilVisible(find.text('Next'), 150, scrollable: down); // the chips sit just above Back and Next
      expect(find.text('How was that set?').evaluate().isNotEmpty, m == 'by_feel',
          reason: m == 'by_feel' ? 'By feel needs the taps: without them it quietly runs Steady' : 'other ways keep the chips switch');
      await close(t, s);
    }
  });

  test('bug 15: every "Settings → …" path the app or the README shows names a real section', () {
    final sections = RegExp(r"_Section\(Icons\.\w+, '([^']+)'").allMatches(File('lib/ui/settings_screen.dart').readAsStringSync()).map((m) => m.group(1)!).toSet();
    expect(sections, containsAll(['Workout', 'Progression', 'Display', 'Gyms & equipment', 'Data & privacy', 'Backup']));
    final bad = <String>[];
    final files = [File('../README.md'), for (final f in Directory('lib').listSync(recursive: true)) if (f is File && f.path.endsWith('.dart')) f];
    for (final f in files) {
      for (final line in f.readAsLinesSync()) {
        if (line.trimLeft().startsWith('//')) continue; // comments are not shown
        for (final m in RegExp(r'(?<!Android )Settings → ').allMatches(line)) { // the phone's own Settings app is not ours
          final rest = line.substring(m.end);
          final ok = sections.any((x) => rest.startsWith(x) && (rest.length == x.length || !RegExp(r'[A-Za-z&]').hasMatch(rest[x.length])));
          if (!ok) bad.add('${f.path}: Settings → ${rest.length > 30 ? rest.substring(0, 30) : rest}');
        }
      }
    }
    expect(bad, isEmpty);
  });

  testWidgets('bug 16: Settings search finds the Simple switch and the rows it used to miss', (t) async {
    final s = await make(t, [PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90)]);
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: SettingsScreen(s: s))));
    await settle(t);
    Future<void> search(String q) async {
      await t.enterText(find.byType(TextField).first, q);
      await settle(t, 3);
    }

    await search('simple');
    expect(find.text('Simple mode (beginner)'), findsOneWidget);
    for (final (q, section) in [('left-handed', 'Workout'), ('dark screen', 'Workout'), ('badges', 'Display'), ('climb', 'Progression'), ('tips', 'Display')]) {
      await search(q);
      expect(find.text(section), findsOneWidget, reason: '"$q" should find $section');
    }
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('bug 17: the every-N-weeks deload leaves a program with its own weeks alone', (t) async {
    final s = await make(t, [PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90)]);
    await t.runAsync(() async {
      await s.finishWorkout();
      await s.saveSettings(s.settings.copyWith(deloadEvery: 1)); // every week: on for a plain plan
      expect(s.inDeload, isTrue);
      await s.startProgram(buildProgram(templateById('531_bbb')!, s.profile!, lib), {'overhead_press': 50, 'deadlift': 140, 'bench_press': 90, 'back_squat': 120});
      expect(s.plan!.weeksPerCycle, greaterThan(1));
      expect(s.inDeload, isFalse, reason: '5/3/1 has its own deload week');
      await s.setDeload(true); // asked for: still works
      expect(s.inDeload, isTrue);
    });
  });

  testWidgets('bug 7: the rest timer and "Same as last time" survive Android closing the app', (t) async {
    final dir = Directory.systemTemp.createTempSync('bugs099kill');
    await t.runAsync(() async {
      final repo = await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate);
      final s = await AppState.forTest(repo, PackStore(dir.path), lib);
      await s.saveProfile(Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg));
      await s.usePlan(Plan(name: 'Test', source: 'mine', days: [
        PlanDay(name: 'A', items: [PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90)]),
      ]));
      await s.startWorkout();
      s.restNext = 'Bench press';
      s.startRest(const Duration(seconds: 120));
      await s.restSaving;
      final slot = liftKey(s.session!.day.items.first);
      s.setFills(slot, {0: (60, 8), 1: (62.5, 6)});
      await Future<void>.delayed(const Duration(milliseconds: 100));
      // the app is closed: a new AppState on the same data
      final s2 = await AppState.forTest(repo, PackStore(dir.path), lib);
      expect(s2.session?.id, s.session!.id);
      expect(s2.restLeft, isNotNull, reason: 'the running rest was lost');
      expect(s2.restLeft!.inSeconds, inInclusiveRange(100, 120));
      expect(s2.restNext, 'Bench press');
      expect(s2.fillsFor(slot), {0: (60.0, 8), 1: (62.5, 6)});
      // a stopped rest stays stopped
      s2.stopRest();
      await s2.restSaving;
      final s3 = await AppState.forTest(repo, PackStore(dir.path), lib);
      expect(s3.restLeft, isNull);
      // after the workout is finished nothing comes back
      await s3.finishWorkout();
      final s4 = await AppState.forTest(repo, PackStore(dir.path), lib);
      expect(s4.restLeft, isNull);
    });
  });

  testWidgets('bug 8: the 10-second buzz comes once per rest, even when a tick skips the old half-second window', (t) async {
    final s = await make(t, [PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90)]);
    await open(t, s);
    s.startRest(const Duration(seconds: 60));
    s.restEnd = DateTime.now().add(const Duration(milliseconds: 10100));
    s.buzzLog.clear();
    for (var i = 0; i < 4; i++) { // ticks about 0.7 s apart: 10.1, 9.4, 8.7, 8.0 s left
      await t.pump(const Duration(milliseconds: 500));
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 700)));
    }
    await t.pump(const Duration(milliseconds: 500));
    expect(s.buzzLog.where((x) => x == 120).length, 1); // two pulses since 12-03 (was one 25 ms tap)
    await close(t, s);
  });

  testWidgets('bug 5: deleting the last logged set another way takes it off Undo', (t) async {
    final s = await make(t, [PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90)]);
    await open(t, s);
    await tapText(t, 'Done set');
    expect(find.byTooltip('Undo last set'), findsOneWidget);
    final down = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
    await t.scrollUntilVisible(find.text('Next'), 150, scrollable: down); // the set rows sit above Back and Next
    final row = find.byWidgetPredicate((w) => w is Dismissible);
    expect(row, findsOneWidget);
    await t.runAsync(() => Scrollable.ensureVisible(t.element(row), alignment: 0.4));
    await settle(t, 3);
    await t.drag(row, const Offset(-900, 0));
    await settle(t);
    expect((await t.runAsync(() => s.repo.setsFor(s.session!.id)))!.length, 0);
    expect(find.byTooltip('Undo last set'), findsNothing, reason: 'Undo pointed at a set already deleted');
    await close(t, s);
  });

  testWidgets('bug 6: a quick double tap on a warm-up row logs one warm-up', (t) async {
    final s = await make(t, [PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90)]);
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(warmups: true)));
    await open(t, s);
    final row = find.ancestor(of: find.text('Warm-up 1'), matching: find.byType(InkWell)).first;
    await t.scrollUntilVisible(find.text('Warm-up 1'), 150, scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first);
    await t.tap(row);
    await t.tap(row, warnIfMissed: false);
    await settle(t);
    final warm = (await t.runAsync(() => s.repo.setsFor(s.session!.id)))!.where((x) => x.type == SetType.warmup).length;
    expect(warm, 1);
    await close(t, s);
  });
}
