import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/methods.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/plan_share.dart';
import 'package:workout/domain/program.dart';
import 'package:workout/domain/progression.dart';
import 'package:workout/domain/training_logic.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/log_screen.dart';
import 'package:workout/ui/theme.dart';

/// Wave 2, group H (training logic, 2026-12-03): B7 effort targets in plan sets and blocks that
/// get harder week by week, B8 the next set moves up as well as down, B9 a top set at RPE 8 with
/// back-offs from today's max, B11 a lighter week for one lift when its estimated max falls.
/// Everything is off (or a new way nobody has picked) until chosen: old plans and data behave
/// exactly as before, which the "as before" tests check.
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  final bench = lib.byId('bench_press')!;
  const benchId = 'bench_press';
  const benchItem = PlanItem(exerciseId: benchId, sets: 3, repLow: 8, repHigh: 10, restSec: 90);

  setUp(() => restDimAfter = const Duration(hours: 1));
  tearDown(() {
    restDimAfter = const Duration(seconds: 8);
    progressRules = const ProgressRules();
    e1rmFormula = 'epley';
  });

  // ---------- B7 ----------

  group('B7: effort targets in plan sets', () {
    test('parseSets reads @rpe and @rir, and setsText writes them back as typed', () {
      final a = parseSets('3x8@rpe8');
      expect(a.length, 3);
      expect(a.every((x) => x.rpe == 8 && x.rir == null && x.leftTarget == 2), isTrue);
      final b = parseSets('3x8-12@rir2 1x5@85@rpe7.5');
      expect(b[0].rir, 2);
      expect(b[0].hi, 12);
      expect(b[3].pct, 0.85);
      expect(b[3].rpe, 7.5);
      expect(b[3].leftTarget, 2.5);
      expect(setsText(b), '3x8-12@rir2 1x5@85@rpe7.5');
      expect(setsText(parseSets('2x5@rpe8 1x5+@rpe8')), '3x5+@rpe8');
      expect(setsPlain(parseSets('3x8@rir2')), '3 × 8, 2 left in the tank');
      expect(setsPlain(parseSets('1x5@85@rpe8')), '1 × 5 at 85% at RPE 8');
      expect(() => parseSets('3x8@rpe12'), throwsFormatException);
      expect(() => parseSets('3x8@rir9'), throwsFormatException);
    });

    test('as before: sets with no target read, write and compare exactly as before', () {
      final old = {'r': 5, 'h': 8, 'p': 0.75, 'a': 1};
      final x = SetSpec.fromJson(old);
      expect(x.rpe, isNull);
      expect(x.rir, isNull);
      expect(x.leftTarget, isNull);
      expect(jsonEncode(x.toJson()), jsonEncode(old), reason: 'no new keys in saved plans');
      expect(setsText(parseSets('1x5@65 1x5@75 1x5+@85')), '1x5@65 1x5@75 1x5+@85');
      // a plain plan stays plain (no per-set list), one with an effort target keeps it
      expect(PlanItem.of(benchId, parseSets('3x8-12')).perSet, isNull);
      final it = PlanItem.of(benchId, parseSets('3x8-12@rir2'));
      expect(it.perSet, isNotNull);
      expect(it.repLow, 8);
      expect(it.repHigh, 12);
      expect(PlanItem.fromJson(jsonDecode(jsonEncode(it.toJson())) as Map<String, dynamic>).perSet, it.perSet);
    });

    test('a shared plan carries the effort target; a silly one is dropped, not refused', () {
      final pl = Plan(name: 'RIR', source: 'mine', days: [
        PlanDay(name: 'A', items: [PlanItem.of(benchId, parseSets('3x8@rir2'))])
      ]);
      final j = sharePlanJson(pl);
      final got = readSharedPlan(j, lib);
      expect(got.plan, isNotNull, reason: got.problems.join('; '));
      expect(got.plan!.days.first.items.first.perSet!.first.rir, 2);
      final bad = j.replaceAll(RegExp(r'"i":\s*2'), '"i": 40');
      expect(bad, isNot(j));
      final got2 = readSharedPlan(bad, lib);
      expect(got2.plan!.days.first.items.first.perSet!.first.rir, isNull);
    });

    test('blocks get harder: about 3 left in week 1 down to 0-1, then the deload', () {
      // deload every 4 weeks: 3 hard weeks then the deload
      expect([for (var w = 1; w <= 8; w++) blockLeftFor(w, 4)], [3, 2, 0.5, null, 3, 2, 0.5, null]);
      // every 5 weeks: 3, 2, 1, 0-1, deload
      expect([for (var w = 1; w <= 5; w++) blockLeftFor(w, 5)], [3, 2, 1, 0.5, null]);
      // deloads off: 5 hard weeks and round again
      expect([for (var w = 1; w <= 6; w++) blockLeftFor(w, 0)], [3, 2, 2, 1, 0.5, 3]);
      expect(leftWords(0.5), '0-1 reps left in the tank');
      expect(leftWords(1), '1 rep left in the tank');
      expect(leftWords(3), '3 reps left in the tank');
    });
  });

  // ---------- B8 ----------

  test('B8: the next set nudge, up and down', () {
    // no target: past the range or Easy goes up; nothing known stays
    expect(nextSetNudge(reps: 11, lo: 8, hi: 10), 1);
    expect(nextSetNudge(reps: 9, lo: 8, hi: 10), 0);
    expect(nextSetNudge(reps: 9, lo: 8, hi: 10, left: leftOfEffort(1)), 1);
    expect(nextSetNudge(reps: 7, lo: 8, hi: 10, left: leftOfEffort(1)), 0, reason: 'short of the range is not easy');
    expect(nextSetNudge(reps: 9, lo: 8, hi: 10, left: leftOfEffort(3)), 0, reason: 'Hard with no target: the old rules decide');
    // with a target of 2 left
    expect(nextSetNudge(reps: 9, lo: 8, hi: 10, left: 4, target: 2), 1);
    expect(nextSetNudge(reps: 9, lo: 8, hi: 10, left: 3, target: 2), 0);
    expect(nextSetNudge(reps: 9, lo: 8, hi: 10, left: 0, target: 2), -1);
    expect(nextSetNudge(reps: 11, lo: 8, hi: 10, left: 1, target: 2), 0, reason: 'past the range but harder than asked');
    // week 1 of a block (3 left): an Easy set is about on target, no jump
    expect(nextSetNudge(reps: 9, lo: 8, hi: 10, left: leftOfEffort(1), target: 3), 0);
    expect(leftOf(const SetLog(exerciseId: 'x', kg: 50, reps: 5, rpe: 8)), 2);
    expect(leftOf(const SetLog(exerciseId: 'x', kg: 50, reps: 5, effort: 4)), 0);
    expect(leftOf(const SetLog(exerciseId: 'x', kg: 50, reps: 5)), isNull);
  });

  // ---------- B9 ----------

  group('B9: top set at RPE 8 + back-offs', () {
    test('a new way: today\'s weights come from the max, the back-offs from the top set', () {
      expect(methodById['top_rpe'], isNotNull);
      expect(methodReadsBest('top_rpe'), isTrue);
      expect(methodChoices(simple: true), isNot(contains('top_rpe')), reason: 'Simple mode keeps its three ways');
      progressRules = const ProgressRules(method: 'top_rpe');
      // max 100 kg: 5 reps at RPE 8 is 100 / (1 + 7/30) = 81.1 -> 80 kg; back-offs 90% -> 72.5
      final t = methodTarget('top_rpe', LiftState(exerciseId: benchId, workKg: 70, tm: 100), bench, 3, 5, 8, 0, 1, Unit.kg)!;
      expect(t.kg, 80);
      expect(t.reps, 5);
      expect(t.perSet, [80, 72.5, 72.5]);
      expect(t.tm, 100);
      // no max of its own: the history's best
      expect(methodTarget('top_rpe', null, bench, 3, 5, 8, 100, 1, Unit.kg)!.kg, 80);
      // nothing at all: pick a weight
      expect(methodTarget('top_rpe', null, bench, 3, 5, 8, 0, 1, Unit.kg)!.kg, isNull);
    });

    test('after the workout the max is today\'s top set, read with its reps left', () {
      progressRules = const ProgressRules(method: 'top_rpe');
      final s0 = LiftState(exerciseId: benchId, workKg: 80, tm: 100);
      // 80 x 5 at the planned RPE 8 (no tap): max = 80 x (1 + 7/30) = 98.7
      final a = nextLiftBy(s0, bench, const [SetLog(exerciseId: benchId, kg: 80, reps: 5), SetLog(exerciseId: benchId, kg: 72.5, reps: 5)], Unit.kg, repLow: 5, repHigh: 8);
      expect(a.tm, closeTo(80 * (1 + 7 / 30), 1e-9));
      expect(a.workKg, 80);
      // 80 x 5 tapped Easy (4 left): max = 80 x (1 + 9/30) = 104 -> next top set 82.5
      final b = nextLiftBy(s0, bench, const [SetLog(exerciseId: benchId, kg: 80, reps: 5, effort: 1)], Unit.kg, repLow: 5, repHigh: 8);
      expect(b.tm, closeTo(104, 1e-9));
      expect(b.workKg, 85, reason: '104 / (1 + 7/30) = 84.3 -> 85 on 2.5 kg steps');
      expect(b.why, contains('Top set'));
      // the back-off weight from a top set
      expect(backoffKg(const SetLog(exerciseId: benchId, kg: 80, reps: 5), 5), closeTo(80 * 0.9, 1e-9));
    });
  });

  // ---------- B11 ----------

  test('B11: the max falls two workouts in a row, by 3% in all', () {
    expect(maxFalling([116.7, 113.75, 110.8]), isTrue);
    expect(maxFalling([116.7, 116, 115.5]), isFalse, reason: 'under 3%');
    expect(maxFalling([110, 113, 109]), isFalse, reason: 'one drop only');
    expect(maxFalling([116.7, 113.75]), isFalse);
    final sets = [
      const SetLog(exerciseId: 'b', sessionId: 'w1', kg: 100, reps: 5),
      const SetLog(exerciseId: 'b', sessionId: 'w1', kg: 40, reps: 10, type: SetType.warmup),
      const SetLog(exerciseId: 'b', sessionId: 'w2', kg: 97.5, reps: 5),
      const SetLog(exerciseId: 'b', sessionId: 'w2', kg: 90, reps: 5),
    ];
    expect(sessionBests(sets), [closeTo(100 * (1 + 5 / 30), 1e-9), closeTo(97.5 * (1 + 5 / 30), 1e-9)]);
  });

  // ---------- with the app ----------

  Future<(AppState, Directory)> make(WidgetTester t, {List<PlanItem> items = const [benchItem], List<(double, int)> past = const [(60, 8)]}) async {
    final dir = Directory.systemTemp.createTempSync('w2h');
    late AppState s;
    await t.runAsync(() async {
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg));
      await s.usePlan(Plan(name: 'Test', source: 'mine', days: [PlanDay(name: 'A', items: items)]));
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
    return (s, dir);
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
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: LogScreen(s: s)));
    await settle(t);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  String doneLine(WidgetTester t) => t.widget<Text>(find.byKey(const Key('doneSetLine'))).data!;

  test('the three switches are off by default, and old saved settings read them as off', () {
    const d = Settings();
    expect(d.effortRamp, isFalse);
    expect(d.setNudge, isFalse);
    expect(d.maxDeload, isFalse);
    final old = Map<String, dynamic>.from(d.toJson())..removeWhere((k, _) => k == 'effortRamp' || k == 'setNudge' || k == 'maxDeload');
    final back = Settings.fromJson(jsonDecode(jsonEncode(old)) as Map<String, dynamic>);
    expect([back.effortRamp, back.setNudge, back.maxDeload], [false, false, false]);
  });

  testWidgets('B8: past the top of the range the next set is one step heavier; off it stays as before', (t) async {
    for (final on in [false, true]) {
      final (s, _) = await make(t);
      await t.runAsync(() async {
        await s.saveSettings(s.settings.copyWith(setNudge: on));
        await s.startWorkout();
      });
      s.setFills(liftKey(s.session!.day.items.first), {0: (60, 11)}); // 60 x 11 on an 8-10 range
      await open(t, s);
      expect(doneLine(t), 'Set 1/3 · 60×11');
      await t.tap(find.text('Done set'));
      await settle(t, 12);
      expect(doneLine(t), on ? 'Set 2/3 · 62.5×11' : 'Set 2/3 · 60×11', reason: on ? 'the switch moves it' : 'as before');
      if (on) {
        expect(find.textContaining('Next set one step heavier'), findsOneWidget);
        // Undo takes the nudge back too
        await t.tap(find.byTooltip('Undo last set'));
        await settle(t, 12);
        expect(doneLine(t), 'Set 1/3 · 60×11');
        expect(s.fillsFor(liftKey(s.session!.day.items.first)).containsKey(1), isFalse);
      }
      await close(t);
    }
  });

  testWidgets('B8: an Easy tap moves the next set up; changing it to Hard takes it back', (t) async {
    final (s, _) = await make(t);
    await t.runAsync(() async {
      await s.saveSettings(s.settings.copyWith(setNudge: true, effortChips: true));
      await s.startWorkout();
    });
    await open(t, s);
    expect(doneLine(t), 'Set 1/3 · 60×8');
    await t.tap(find.text('Done set'));
    await settle(t, 12);
    expect(doneLine(t), 'Set 2/3 · 60×8', reason: 'in range: nothing yet');
    expect(s.restLeft, isNotNull, reason: 'the chips show while resting');
    await t.scrollUntilVisible(find.text('Easy'), 150, scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first);
    await t.tap(find.text('Easy'));
    await settle(t, 6);
    expect(doneLine(t), 'Set 2/3 · 62.5×8');
    await t.tap(find.text('Hard'));
    await settle(t, 6);
    expect(doneLine(t), 'Set 2/3 · 60×8');
    await close(t);
  });

  testWidgets('B7: the workout says the effort target: from the plan set, or from the week of the block', (t) async {
    // a plan set with its own target
    final (s, _) = await make(t, items: [PlanItem.of(benchId, parseSets('3x8@rir2'), rest: 90)]);
    await t.runAsync(() => s.startWorkout());
    await open(t, s);
    final aim = find.byKey(const Key('effortAim'));
    expect(t.widget<Text>(aim).data, 'Aim: stop with 2 reps left in the tank');
    await close(t);

    // as before: a plain plan with the switch off shows nothing
    final (s2, _) = await make(t);
    await t.runAsync(() => s2.startWorkout());
    await open(t, s2);
    expect(aim, findsNothing);
    await close(t);

    // the block ramp: deload every 4 weeks, so week 1 of the block asks for about 3 left
    final (s3, _) = await make(t, past: const []);
    await t.runAsync(() async {
      await s3.saveSettings(s3.settings.copyWith(effortRamp: true, deloadEvery: 4));
      await s3.startWorkout();
    });
    expect(s3.week, 1);
    expect(s3.blockLeft, 3);
    await open(t, s3);
    expect(t.widget<Text>(aim).data, 'Aim: stop with 3 reps left in the tank');
    await close(t);
  });

  testWidgets('B9: after the top set the back-offs come from how it went', (t) async {
    final (s, _) = await make(t);
    await t.runAsync(() async {
      await s.setScheme(benchId, 'top_rpe');
      await s.saveSettings(s.settings.copyWith(repsLeftRow: false)); // wave 3 C: the old chips (the row is in w3_c_test)
      await s.startWorkout();
    });
    // history 60 x 8: max 76; top set 8 reps at RPE 8 = 76 / (1 + 10/30) = 57 -> 57.5
    s.setFills(liftKey(s.session!.day.items.first), {0: (57.5, 10)}); // the top set went better: 10 reps
    await open(t, s);
    await t.tap(find.text('Done set'));
    await settle(t, 12);
    // today's max 57.5 x (1 + 12/30) = 80.5; 8 reps at RPE 8 = 60.4; 90% = 54.3 -> 55
    expect(doneLine(t), 'Set 2/3 · 55×8');
    expect(find.textContaining('Back-off sets: 55 kg'), findsOneWidget);
    // the chips show after the top set (the chips switch is off): Hard = 1 left, so the max is
    // 57.5 x (1 + 11/30) = 78.6, and 90% of its 8 reps at RPE 8 is 53.0 -> 52.5
    expect(s.settings.effortChips, isFalse);
    ScaffoldMessenger.of(t.element(find.byType(LogScreen))).removeCurrentSnackBar(); // it sits over the chips
    await settle(t, 2);
    await t.scrollUntilVisible(find.text('Hard'), 150, scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first);
    await t.runAsync(() => Scrollable.ensureVisible(t.element(find.text('Hard')), alignment: 0.3)); // clear of the bottom bar
    await settle(t, 2);
    await t.tap(find.text('Hard'));
    await settle(t, 6);
    expect(doneLine(t), 'Set 2/3 · 52.5×8');
    await close(t);
  });

  testWidgets('B11: a lift whose max fell twice gets a lighter week; with the switch off nothing changes', (t) async {
    for (final on in [false, true]) {
      final (s, _) = await make(t, past: const [(100, 5), (97.5, 5)]);
      await t.runAsync(() async {
        await s.saveSettings(s.settings.copyWith(maxDeload: on));
        await s.startWorkout();
        for (var i = 0; i < 3; i++) {
          await s.repo.logSet(s.session!.id, benchId, 95, 5, slot: benchId);
        }
        await s.finishWorkout();
      });
      expect(s.light.containsKey(benchId), on);
      expect(s.programNotes.any((n) => n.contains('estimated max fell')), on);
    }
  });
}
