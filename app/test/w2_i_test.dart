import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/muscle_review.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/plan_share.dart';
import 'package:workout/domain/program.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/log_screen.dart';
import 'package:workout/ui/muscle_review_screen.dart';
import 'package:workout/ui/settings_screen.dart';
import 'package:workout/ui/theme.dart';

/// Wave 2 group I (work/BRIEF-WAVE2-2026-12-03.md): A6 a note on one plan slot, B10 per-muscle
/// feedback after a session, B12 the end-of-block review.
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  const bench = PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90);
  const fly = PlanItem(exerciseId: 'db_fly', sets: 3, repLow: 10, repHigh: 15, restSec: 60);
  const row = PlanItem(exerciseId: 'barbell_row', sets: 3, repLow: 8, repHigh: 10, restSec: 90);
  final profile = Profile(goal: Goal.both, days: 3, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg);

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

  Future<AppState> app({List<PlanItem> items = const [bench, fly, row], Settings? settings}) async {
    final dir = Directory.systemTemp.createTempSync('w2i');
    final s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
    s.sounds.muted = true;
    await s.saveProfile(profile);
    if (settings != null) await s.saveSettings(settings);
    await s.usePlan(Plan(name: 'Test', source: 'mine', days: [PlanDay(name: 'Day 1', items: items)]));
    return s;
  }

  Future<AppState> appT(WidgetTester t, {List<PlanItem> items = const [bench, fly, row], Settings? settings}) async {
    late AppState s;
    await t.runAsync(() async => s = await app(items: items, settings: settings));
    return s;
  }

  /// One finished workout: 3 sets of every exercise in today's day.
  Future<void> workout(AppState s, {double kg = 50, int reps = 8, bool excuse = false}) async {
    final ses = await s.startWorkout();
    for (final it in ses.day.items) {
      for (var i = 0; i < 3; i++) {
        await s.repo.logSet(ses.id, it.exerciseId, kg, reps, slot: liftKey(it));
      }
    }
    await s.finishWorkout(excuse: excuse);
  }

  int setsOf(AppState s, String id) => s.today!.items.firstWhere((x) => x.exerciseId == id).sets;

  // ---------- A6: a note on one plan slot ----------
  group('A6 slot note', () {
    test('kept through JSON, copyWith, PlanItem.of, and cleaned to one short line', () {
      final it = bench.copyWith(note: 'pause 2 s');
      expect(PlanItem.fromJson(it.toJson()).note, 'pause 2 s');
      expect(it.copyWith(sets: 4).note, 'pause 2 s');
      expect(bench.toJson().containsKey('note'), isFalse, reason: 'no empty key in saved plans');
      expect(PlanItem.of('bench_press', const [SetSpec(5), SetSpec(5)], note: 'tempo 3-1-1').note, 'tempo 3-1-1');
      expect(cleanSlotNote('  pause\n 2   s  '), 'pause 2 s');
      expect(cleanSlotNote('x' * 200).length, slotNoteMax);
      expect(PlanItem.fromJson({...bench.toJson(), 'note': 42}).note, '', reason: 'a bad value is dropped');
    });

    test('a shared plan carries the note and the receiver cleans it', () {
      final p = Plan(name: 'N', source: 'mine', days: [PlanDay(name: 'A', items: [bench.copyWith(note: 'pause 2 s on the chest')])]);
      final got = readSharedPlan(sharePlanJson(p), lib);
      expect(got.plan!.days.single.items.single.note, 'pause 2 s on the chest');
      final j = sharePlanMap(p);
      ((j['days'] as List).single['items'] as List).single['note'] = 'a\u0007b ${'y' * 300}';
      final bad = readSharedPlan(jsonEncode(j), lib).plan!.days.single.items.single.note;
      expect(bad.length, lessThanOrEqualTo(slotNoteMax));
      expect(bad.contains('\u0007'), isFalse);
    });

    testWidgets('the note shows in the workout under the exercise name', (t) async {
      final s = await appT(t, items: [bench.copyWith(note: 'pause 2 s on the chest')]);
      await t.runAsync(() async => s.startWorkout());
      expect(s.session!.day.items.single.note, 'pause 2 s on the chest', reason: 'the session keeps the slot note');
      phone(t);
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: LogScreen(s: s)));
      await settle(t);
      expect(find.byKey(const Key('slotNoteLine')), findsOneWidget);
      expect(find.text('pause 2 s on the chest'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  });

  // ---------- B10: per-muscle feedback ----------
  group('B10 muscle feedback', () {
    test('one answer: still sore or achy joints = fewer, healed early with a so-so pump = more, untouched = same', () {
      expect(feedbackDelta(const MuscleAnswer()), 0);
      expect(feedbackDelta(const MuscleAnswer(sore: 2)), -1);
      expect(feedbackDelta(const MuscleAnswer(sore: 0, joints: true)), -1);
      expect(feedbackDelta(const MuscleAnswer(sore: 0, pump: 0)), 1);
      expect(feedbackDelta(const MuscleAnswer(sore: 0, pump: 2)), 0, reason: 'a great pump: it works as it is');
    });

    test('weekly cap: one set a week per muscle, a second answer in the week replaces the first, at most 2 away', () {
      const up = MuscleAnswer(sore: 0, pump: 0);
      var a = applyFeedback({}, {'chest': up}, 1);
      expect(a['chest']!.at(1), 0, reason: 'from next week');
      expect(a['chest']!.at(2), 1);
      a = applyFeedback(a, {'chest': up}, 1); // trained chest twice in week 1
      expect(a['chest']!.at(2), 1, reason: 'still one set, not two');
      a = applyFeedback(a, {'chest': up}, 2);
      a = applyFeedback(a, {'chest': up}, 3);
      expect(a['chest']!.at(4), feedbackMax);
      a = applyFeedback(a, {'chest': const MuscleAnswer(sore: 2)}, 4);
      expect(a['chest']!.at(5), feedbackMax - 1);
      expect(applyFeedback({}, {'back': const MuscleAnswer()}, 1), isEmpty, reason: 'nothing to keep');
      final j = jsonDecode(jsonEncode(a['chest']!.toJson()));
      expect(MuscleAdj.fromJson(j)!.at(5), feedbackMax - 1);
      expect(MuscleAdj.fromJson({'off': 'x'}), isNull);
    });

    test('the last plain exercise of the muscle in a day takes the change; per-set programs are left alone', () {
      final d = PlanDay(name: 'D', items: [bench, fly, row, PlanItem.of('incline_db_press', const [SetSpec(5), SetSpec(3), SetSpec(1, amrap: true)])]);
      final n = withMuscleSets(d, {'chest': 1, 'back': -1}, lib);
      expect(n.items.map((x) => x.sets).toList(), [3, 4, 2, 3]);
      expect(trainedMuscles([const SetLog(exerciseId: 'barbell_row', kg: 1, reps: 1), const SetLog(exerciseId: 'bench_press', kg: 1, reps: 1), const SetLog(exerciseId: 'db_fly', kg: 1, reps: 1, type: SetType.warmup)], lib), ['chest', 'back']);
    });

    testWidgets('off by default: no screen asked for and the plan sets stay', (t) async {
      final s = await appT(t);
      expect(s.settings.muscleFeedback, isFalse);
      await t.runAsync(() async => workout(s));
      expect(s.feedbackDue, isEmpty);
      expect(setsOf(s, 'db_fly'), 3);
    });

    testWidgets('on: feedback after the workout sets next week, the switch off puts it back, a deload week keeps its own sets', (t) async {
      final s = await appT(t, settings: const Settings(muscleFeedback: true));
      await t.runAsync(() async => workout(s));
      expect(s.feedbackDue, ['chest', 'back']);
      await t.runAsync(() async {
        await s.saveMuscleFeedback({'chest': const MuscleAnswer(sore: 0, pump: 0), 'back': const MuscleAnswer(joints: true)});
      });
      expect(s.feedbackDue, isEmpty);
      // a one-day plan: every workout is a new week
      expect(s.week, 2);
      expect(setsOf(s, 'db_fly'), 4, reason: 'the last chest exercise gets the set');
      expect(setsOf(s, 'bench_press'), 3);
      expect(setsOf(s, 'barbell_row'), 2);
      await t.runAsync(() => s.reload());
      expect(setsOf(s, 'db_fly'), 4, reason: 'saved');
      await t.runAsync(() => s.setDeload(true));
      expect(setsOf(s, 'db_fly'), 2, reason: 'deload: 60% of the plan\'s 3, not of 4');
      await t.runAsync(() => s.setDeload(false));
      await t.runAsync(() => s.saveSettings(s.settings.copyWith(muscleFeedback: false)));
      expect(setsOf(s, 'db_fly'), 3);
      expect(setsOf(s, 'barbell_row'), 3);
    });

    testWidgets('not asked after a bad day', (t) async {
      final s = await appT(t, settings: const Settings(muscleFeedback: true));
      await t.runAsync(() async => workout(s, excuse: true));
      expect(s.feedbackDue, isEmpty);
    });

    testWidgets('the screen: one card per muscle; Skip changes nothing, Save stores the answers', (t) async {
      final s = await appT(t, settings: const Settings(muscleFeedback: true));
      await t.runAsync(() async => workout(s));
      phone(t);
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Builder(builder: (c) => TextButton(onPressed: () => Navigator.push(c, MaterialPageRoute(builder: (_) => MuscleFeedbackScreen(s: s))), child: const Text('open')))));
      await t.tap(find.text('open'));
      await settle(t);
      expect(find.byKey(const ValueKey('fb_chest')), findsOneWidget);
      expect(find.byKey(const ValueKey('fb_back')), findsOneWidget);
      await t.tap(find.descendant(of: find.byKey(const ValueKey('fb_chest')), matching: find.text('Not sore')));
      await t.tap(find.descendant(of: find.byKey(const ValueKey('fb_chest')), matching: find.text('Low')));
      await settle(t, 2);
      expect(find.text('Next week: one set more'), findsOneWidget);
      await t.dragUntilVisible(find.byKey(const Key('fbSave')), find.byType(Scrollable).first, const Offset(0, -200));
      await t.tap(find.byKey(const Key('fbSave')));
      await settle(t);
      expect(find.text('open'), findsOneWidget);
      expect(s.muscleAdj['chest']!.off, 1);
      expect(s.muscleAdj.containsKey('back'), isFalse);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('Settings → Progression has the switch, found by searching "pump"', (t) async {
      final s = await appT(t);
      phone(t);
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: SettingsScreen(s: s))));
      await settle(t);
      await t.enterText(find.byType(TextField).first, 'pump');
      await settle(t, 2);
      await t.tap(find.text('Progression'));
      await settle(t);
      await t.dragUntilVisible(find.byKey(const Key('muscleFeedbackSwitch')), find.byType(Scrollable).last, const Offset(0, -200));
      await t.ensureVisible(find.byKey(const Key('muscleFeedbackSwitch')));
      await settle(t);
      await t.tap(find.byKey(const Key('muscleFeedbackSwitch')));
      await settle(t);
      expect(s.settings.muscleFeedback, isTrue);
      expect(find.byKey(const Key('blockReviewSwitch')), findsOneWidget);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  });

  // ---------- B12: end-of-block review ----------
  group('B12 block review', () {
    test('block length and its end', () {
      final p = Plan(name: 'P', days: const [PlanDay(name: 'A', items: [])]);
      expect(blockWeeks(p, 0), 5);
      expect(blockWeeks(p, 4), 4);
      expect(blockWeeks(p.copyWith(weeksPerCycle: 3), 4), 3, reason: 'a program has its own weeks');
      expect(blockJustEnded(4, 5, 4), isTrue);
      expect(blockJustEnded(5, 5, 4), isFalse, reason: 'the week did not change');
      expect(blockJustEnded(3, 4, 4), isFalse);
      expect(blockJustEnded(0, 1, 4), isFalse);
    });

    test('lifts: first half against second half; a lift that stopped moving is marked', () {
      final p = Plan(name: 'P', days: const [PlanDay(name: 'A', items: [bench, row])]);
      final from = DateTime(2026, 1, 1), to = DateTime(2026, 2, 5);
      final log = [
        SetLog(exerciseId: 'bench_press', kg: 80, reps: 5, at: DateTime(2026, 1, 3)),
        SetLog(exerciseId: 'bench_press', kg: 85, reps: 5, at: DateTime(2026, 2, 1)),
        SetLog(exerciseId: 'barbell_row', kg: 70, reps: 8, at: DateTime(2026, 1, 3)),
        SetLog(exerciseId: 'barbell_row', kg: 70, reps: 8, at: DateTime(2026, 2, 1)),
        SetLog(exerciseId: 'barbell_row', kg: 200, reps: 8, at: DateTime(2025, 12, 1)), // before the block
      ];
      final r = reviewLifts(p, log, lib, from, to);
      expect(r.map((x) => x.id).toList(), ['bench_press', 'barbell_row']);
      expect(r[0].stalled, isFalse);
      expect(r[0].gainPct, closeTo(6.25, 0.01));
      expect(r[1].stalled, isTrue);
      expect(reviewLifts(p, const [], lib, from, to).first.gainPct, isNull);
    });

    test('the reviewed plan: sets baked in, a rotated lift swapped with its slot kept', () {
      final p = Plan(name: 'P', source: 'built-in', days: [PlanDay(name: 'A', items: [bench.copyWith(note: 'pause 2 s'), fly, row])]);
      final n = reviewedPlan(p, {'chest': 1}, {'bench_press': 'incline_db_press'}, lib);
      final items = n.days.single.items;
      expect(items[0].exerciseId, 'incline_db_press');
      expect(items[0].note, 'pause 2 s');
      expect(items[1].sets, 4);
      expect(n.source, 'mine');
      expect(n.id, p.id);
    });

    testWidgets('a block ending leaves a note and marks the review due; Apply bakes what feedback learned and starts it again', (t) async {
      final s = await appT(t, settings: const Settings(muscleFeedback: true, deloadEvery: 4));
      await t.runAsync(() async {
        for (var w = 0; w < 4; w++) {
          await workout(s, kg: 50.0 + w * 2.5);
          if (w == 0) await s.saveMuscleFeedback({'chest': const MuscleAnswer(sore: 0, pump: 0)});
          if (w > 0) s.skipMuscleFeedback();
        }
      });
      expect(s.week, 5);
      expect(s.blockReviewDue, isTrue);
      expect(s.programNotes.any((n) => n.contains('Plan → Block review')), isTrue);
      expect(learnedSets(s.muscleAdj, s.week), {'chest': 1});
      await t.runAsync(() async {
        final lifts = await s.blockLifts();
        expect(lifts.map((x) => x.id), containsAll(['bench_press', 'db_fly', 'barbell_row']));
        await s.applyBlockReview(learnedSets(s.muscleAdj, s.week), const {});
      });
      expect(s.plan!.days.single.items[1].sets, 4, reason: 'in the plan now');
      expect(s.muscleAdj, isEmpty);
      expect(s.blockReviewDue, isFalse);
      expect(setsOf(s, 'db_fly'), 4, reason: 'the same sets, now from the plan');
      await t.runAsync(() => s.reload());
      expect(s.blockReviewDue, isFalse);
    });

    testWidgets('the switch off: no note at the end of a block', (t) async {
      final s = await appT(t, settings: const Settings(blockReview: false, deloadEvery: 4));
      await t.runAsync(() async {
        for (var w = 0; w < 4; w++) {
          await workout(s);
        }
      });
      expect(s.blockReviewDue, isFalse);
      expect(s.programNotes.any((n) => n.contains('Block review')), isFalse);
    });

    testWidgets('the screen: rotate a lift, set a muscle, Apply', (t) async {
      final s = await appT(t);
      await t.runAsync(() async => workout(s));
      phone(t);
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Builder(builder: (c) => TextButton(onPressed: () => Navigator.push(c, MaterialPageRoute(builder: (_) => BlockReviewScreen(s: s))), child: const Text('open')))));
      await t.tap(find.text('open'));
      await settle(t);
      expect(find.byKey(const ValueKey('br_bench_press')), findsOneWidget);
      final rot = find.descendant(of: find.byKey(const ValueKey('br_bench_press')), matching: find.textContaining('Rotate to'));
      expect(rot, findsOneWidget);
      await t.tap(rot);
      await settle(t, 2);
      final chest = find.byKey(const ValueKey('bm_chest'));
      await t.dragUntilVisible(chest, find.byType(Scrollable).first, const Offset(0, -200));
      await t.tap(find.descendant(of: chest, matching: find.text('+1')));
      await settle(t, 2);
      await t.dragUntilVisible(find.byKey(const Key('brApply')), find.byType(Scrollable).first, const Offset(0, -200));
      await t.tap(find.byKey(const Key('brApply')));
      await settle(t);
      final items = s.plan!.days.single.items;
      expect(items[0].exerciseId, isNot('bench_press'));
      expect(items[1].sets, 4);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  });
}
