import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/ai/meal_tools.dart' show slotAt;
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/meals/entry.dart';
import 'package:workout/meals/nutrition.dart';
import 'package:workout/meals/ui/meal_gauge.dart';
import 'package:workout/meals/ui/meal_protein_fill.dart';
import 'package:workout/meals/ui/meal_ui.dart' show slotNow;
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';

/// Meal Plan M5, agent m5-targets (work/PLAN-MEALS-M5-2026-12-07.md): the age leftovers are gone;
/// training-day / rest-day targets; lean-mass protein, the fast-loss line and the carb floor;
/// "lose" with no room for a gap; saved item limits; one meal-slot rule; protein per meal.
void main() {
  NutritionInputs man({double kg = 80, double cm = 180, int age = 30, String? sex = 'm', LifeActivity activity = LifeActivity.moderate, double training = 200, double? fat, double? logged, double? protein, String? pregnancy}) =>
      NutritionInputs(kg: kg, heightCm: cm, age: age, sex: sex, activity: activity, trainingKcalPerDay: training, fatPct: fat, loggedFatPct: logged, proteinPerKg: protein, pregnancy: pregnancy);

  /// The next day key (from today) that falls on [weekday] (1 = Monday).
  String next(int weekday) {
    var d = DateTime.now();
    while (d.weekday != weekday) {
      d = DateTime(d.year, d.month, d.day + 1);
    }
    return dayKey(d);
  }

  group('1. no age leftovers', () {
    test('the age statuses and the hidden reason are gone', () {
      expect(TargetStatus.values.map((v) => v.name), ['ok', 'needMore']);
      expect(TargetHidden.values.map((v) => v.name), ['loseRefused']);
    });
    test('the disclaimer says people, not an age group', () {
      expect(mealDisclaimer, contains('for healthy people'));
      for (final w in ['adult', 'under 18', 'under 13', 'young', 'teen', 'child']) {
        expect(mealDisclaimer.toLowerCase(), isNot(contains(w)));
      }
    });
    test('every age gets targets and no line mentions age', () {
      for (final age in [1, 10, 15, 17, 18, 40, 90]) {
        for (final g in MealGoal.values) {
          for (final rate in [null, 0.5, 1.0]) {
            final t = targetsFor(man(age: age), g, ratePct: rate);
            expect(t.status, TargetStatus.ok);
            for (final n in t.notes) {
              for (final w in ['age', 'adult', 'young', 'teen', '18s']) {
                expect(n.toLowerCase(), isNot(contains(w)), reason: n);
              }
            }
            expect(goalChange(man(age: age), g, 0).words().toLowerCase(), isNot(contains('no calorie targets')));
          }
        }
      }
    });
  });

  group('2. training-day / rest-day targets', () {
    test('the week stays the same, training days get more, all of it carbs', () {
      final t = targetsFor(man(), MealGoal.keep); // 2960
      for (var n = 1; n <= 6; n++) {
        final sp = daySplitFor(t, n)!;
        expect(sp.trainKcal, greaterThan(t.kcal!), reason: '$n days');
        expect(sp.restKcal, lessThan(t.kcal!), reason: '$n days');
        expect((n * sp.trainKcal + (7 - n) * sp.restKcal - 7 * t.kcal!).abs(), lessThanOrEqualTo(5 * n), reason: 'week total, $n days');
        expect(sp.restKcal, greaterThanOrEqualTo(t.floorKcal!));
        expect(sp.restCarbs, greaterThanOrEqualTo(t.carbFloor!));
        // the kcal moved are carbs (within the 5 g rounding)
        expect(((sp.trainCarbs - t.carbsG!) * 4 - (sp.trainKcal - t.kcal!)).abs(), lessThanOrEqualTo(10));
        expect(((t.carbsG! - sp.restCarbs) * 4 - (t.kcal! - sp.restKcal)).abs(), lessThanOrEqualTo(10));
        expect(sp.trainKcal % 10 + sp.restKcal % 10, 0);
      }
    });
    test('no split without plan days, with every day one, in careful mode or at the floor', () {
      final t = targetsFor(man(), MealGoal.keep);
      expect(daySplitFor(t, 0), isNull);
      expect(daySplitFor(t, 7), isNull);
      expect(daySplitFor(targetsFor(man(sex: 'f', pregnancy: 'pregnant'), MealGoal.keep), 3), isNull);
      final floor = targetsFor(man(activity: LifeActivity.sedentary, training: 0), MealGoal.lose);
      expect(floor.limit, TargetLimit.floor);
      expect(daySplitFor(floor, 3), isNull, reason: 'a rest day may not go under the floor');
      expect(daySplitFor(targetsFor(const NutritionInputs(kg: 80), MealGoal.keep), 3), isNull);
    });
    test('a stored split gives each day its own numbers; damaged ones are ignored', () {
      final t = targetsFor(man(), MealGoal.keep);
      final row = targetRow(t, addDays(dayKey(DateTime.now()), -30), splitOn: true, splitDays: const [1, 3, 5]);
      final sp = daySplitFor(t, 3)!;
      expect(row.extra['split_on'], [1, 3, 5]);
      final book = TargetBook([row]);
      final mon = book.on(next(DateTime.monday))!, tue = book.on(next(DateTime.tuesday))!;
      expect(mon.kcal, sp.trainKcal);
      expect(mon.carbs, sp.trainCarbs);
      expect(tue.kcal, sp.restKcal);
      expect(tue.carbs, sp.restCarbs);
      expect(mon.protein, row.protein);
      expect(tue.fat, row.fat);
      expect(mon.dayKind(next(DateTime.monday)), 'train');
      expect(tue.dayKind(next(DateTime.tuesday)), 'rest');
      expect(mon.baseKcal, t.kcal);
      expect(tue.baseKcal, t.kcal);
      // a split switched off, or none: the plain target
      final off = targetRow(t, row.fromDay);
      expect(TargetBook([off]).on(next(DateTime.monday))!.kcal, t.kcal);
      expect(off.dayKind(next(DateTime.monday)), isNull);
      expect(off.extra.containsKey('split_on'), isFalse);
      // damaged JSON (e.g. a hand-edited backup): the plain target
      for (final bad in <Object>[
        'x',
        {'days': 'mon', 'train': {'kcal': 3000}, 'rest': {'kcal': 2500}},
        {'days': [1], 'train': {'kcal': 99999}, 'rest': {'kcal': 2500}},
        {'days': [1, 2, 3, 4, 5, 6, 7], 'train': {'kcal': 3000}, 'rest': {'kcal': 2500}},
        {'days': [1], 'train': {'kcal': 3000}},
      ]) {
        final r = MealTarget(fromDay: row.fromDay, kcal: 2960, carbs: 300, extra: {'split': bad});
        expect(r.forDay(next(DateTime.monday)).kcal, 2960, reason: '$bad');
        expect(r.baseKcal, 2960);
      }
    });
    test('the split is carried to the next target and worked out again', () {
      final keep = targetsFor(man(), MealGoal.keep);
      final row = targetRow(keep, addDays(dayKey(DateTime.now()), -30), splitOn: true, splitDays: const [1, 3, 5]);
      expect(splitOnOf(row), isTrue);
      final lose = targetsFor(man(), MealGoal.lose);
      final again = targetRow(lose, dayKey(DateTime.now()), more: carriedOf(row));
      expect(splitOnOf(again), isTrue);
      final sp = daySplitFor(lose, 3)!;
      expect((again.extra['split'] as Map)['train'], {'kcal': sp.trainKcal, 'carbs': sp.trainCarbs});
      expect((again.extra['split'] as Map)['base'], lose.kcal);
      // new plan weekdays given: they win
      final moved = targetRow(lose, dayKey(DateTime.now()), more: carriedOf(row), splitDays: const [2, 4]);
      expect(moved.extra['split_on'], [2, 4]);
      expect(moved.forDay(next(DateTime.tuesday)).kcal, daySplitFor(lose, 2)!.trainKcal);
      // on with the plan as a loop: kept on, no numbers yet
      final loop = targetRow(lose, dayKey(DateTime.now()), splitOn: true, splitDays: const []);
      expect(splitOnOf(loop), isTrue);
      expect(loop.split, isNull);
      expect(loop.forDay(next(DateTime.monday)).kcal, lose.kcal);
    });
    test('the gauge header names the day', () {
      final t = targetsFor(man(), MealGoal.keep);
      final row = targetRow(t, addDays(dayKey(DateTime.now()), -30), splitOn: true, splitDays: const [1, 3, 5]);
      final mon = next(DateTime.monday);
      final st = MealPlanState(inputs: man(), goal: MealGoal.keep, ratePct: null, targets: t, track: const OnTrack(OnTrackState.notEnoughData, ''), current: TargetBook([row]).on(mon), bodyUnit: BodyUnit.kg);
      final at = DateTime.parse(mon);
      expect(st.goalWords(now: at), 'Keep my weight · today is a training day, ${fmtKcal(daySplitFor(t, 3)!.trainKcal)} kcal');
      expect(st.goalWords(hide: true, now: at), 'Keep my weight · today is a training day');
      final plain = MealPlanState(inputs: man(), goal: MealGoal.keep, ratePct: null, targets: t, track: const OnTrack(OnTrackState.notEnoughData, ''), current: targetRow(t, row.fromDay), bodyUnit: BodyUnit.kg);
      expect(plain.goalWords(now: at), 'Keep my weight');
    });
  });

  group('3. evidence tweaks', () {
    test('losing with a body fat %: 2.6 g per kg of lean mass, within the goal rule and 2.4 g/kg', () {
      // 80 kg at 10 %: 72 kg lean x 2.6 = 187 -> 185
      expect(targetsFor(man(fat: 10), MealGoal.lose).proteinG, 185);
      // at 30 %: 56 x 2.6 = 146, under the 2.0 g/kg rule: 160
      expect(targetsFor(man(fat: 30), MealGoal.lose).proteinG, 160);
      // at 3 %: 77.6 x 2.6 = 202, held at 2.4 g/kg = 192 -> 190
      expect(targetsFor(man(fat: 3), MealGoal.lose).proteinG, 190);
      // the logged body fat counts for protein only: the resting estimate stays Mifflin
      final logged = targetsFor(man(logged: 10), MealGoal.lose);
      expect(logged.proteinG, 185);
      expect(logged.restingKcal, 1780);
      // not when keeping, not over an own pick, not in careful mode
      expect(targetsFor(man(fat: 10), MealGoal.keep).proteinG, 145);
      expect(targetsFor(man(fat: 10, protein: 2.0), MealGoal.lose).proteinG, 160);
      expect(targetsFor(man(fat: 10, sex: 'f', pregnancy: 'pregnant'), MealGoal.lose).proteinG! <= 2.0 * 80 + 5, isTrue);
    });
    test('a loss rate above 0.7 % a week adds the plain line, nothing else does', () {
      expect(targetsFor(man(), MealGoal.lose, ratePct: 0.75).notes, contains(fastLossWords));
      expect(targetsFor(man(), MealGoal.lose, ratePct: 0.7).notes, isNot(contains(fastLossWords)));
      expect(targetsFor(man(), MealGoal.lose).notes, isNot(contains(fastLossWords)));
      expect(targetsFor(man(), MealGoal.gain, ratePct: 1).notes, isNot(contains(fastLossWords)));
      for (final w in ['!', 'must', 'danger', 'warning', 'too ', 'age', 'healthy']) {
        expect(fastLossWords.toLowerCase(), isNot(contains(w)));
      }
    });
    test('carb floor: 2 g/kg when the kcal allow, less when they don\'t, never under 50 g', () {
      expect(carbFloorG(3000, 80, 160, 48), 160);
      expect(carbFloorG(1500, 80, 160, 48), closeTo(107, 1e-9)); // (1500 - 640 - 432) / 4
      expect(carbFloorG(1000, 80, 160, 48), 50);
      final r = Random(5);
      for (var i = 0; i < 2000; i++) {
        final kg = 45 + r.nextDouble() * 120, cm = 150 + r.nextDouble() * 50;
        final kcal = roundKcal(1200 + r.nextDouble() * 3500);
        final m = macrosFor(kcal, kg: kg, heightCm: cm, proteinPerKg: 1.6 + r.nextDouble() * 0.6);
        final ref = proteinKg(kg, cm);
        final fMin = max(0.6 * kg, 0.2 * kcal / 9);
        final want = carbFloorG(kcal, ref, m.proteinG.toDouble(), fMin);
        // with room for more than 50 g the carbs keep the floor (within the 5 g rounding of all three)
        if (want > minCarbsG) expect(m.carbsG >= want - 20, isTrue, reason: 'kg $kg cm $cm kcal $kcal -> $m');
        expect(m.fatG >= fMin - 1e-6, isTrue);
      }
    });
  });

  group('4. bugs', () {
    test('"lose" with the floor at or above maintenance: the target is maintenance', () {
      // a small woman: resting 926.5, maintenance 1112, floor 1200
      final w = man(kg: 45, cm: 150, age: 60, sex: 'f', activity: LifeActivity.sedentary, training: 0);
      final t = targetsFor(w, MealGoal.lose);
      expect(t.limit, TargetLimit.noDeficit);
      expect(t.kcal, 1110);
      expect(t.kcal! <= t.maintenanceKcal!, isTrue, reason: 'never above maintenance');
      expect(t.plannedPctPerWeek.abs(), lessThan(0.05));
      expect(t.notes.first, contains('No calorie gap is possible'));
      expect(t.notes.first, isNot(contains(RegExp(r'\d'))), reason: 'shown with hidden numbers too');
      expect(goalChange(w, MealGoal.lose, 0).words(hide: true), contains('No calorie gap is possible'));
      // an estimate from the logs under the resting estimate: never under resting
      final low = targetsFor(man(activity: LifeActivity.sedentary, training: 0).copyAdaptive(1500), MealGoal.lose);
      expect(low.limit, TargetLimit.noDeficit);
      expect(low.kcal, 1780);
      // with room for a gap nothing changes
      expect(targetsFor(man(), MealGoal.lose).limit, TargetLimit.none);
    });
    test('a saved item takes the same limits as an entry', () {
      Map<String, dynamic> it(String k, num v) => {'name': 'x', 'kcal': 100, k: v};
      expect(SavedItem.fromJson(it('protein', mealMaxGrams)).p, mealMaxGrams);
      expect(() => SavedItem.fromJson(it('protein', mealMaxGrams + 1)), throwsFormatException);
      expect(() => SavedItem.fromJson(it('carbs', 5000)), throwsFormatException);
      expect(() => SavedItem.fromJson(it('fat', 2500)), throwsFormatException);
      expect(SavedItem.fromJson(it('kcal', mealMaxKcal)).kcal, mealMaxKcal);
      expect(() => SavedItem.fromJson(it('kcal', mealMaxKcal + 1)), throwsFormatException);
    });
    test('Ask AI and the screens put the same hour in the same meal', () {
      for (var h = 0; h < 24; h++) {
        final at = DateTime(2026, 12, 7, h, 30);
        expect(slotAt(at), slotNow(at), reason: 'hour $h');
      }
      expect(slotAt(DateTime(2026, 12, 7, 15, 30)), 'lunch');
    });
  });

  group('5. protein per meal', () {
    test('0.4 g/kg of the protein weight, rounded to 5', () {
      expect(mealProteinFor(80), 30); // 32
      expect(mealProteinFor(100), 40);
      expect(mealProteinFor(10), 10); // at least 10 g
      expect(targetsFor(man(), MealGoal.keep).mealProteinG, 30);
      expect(targetsFor(man(kg: 130, cm: 180), MealGoal.keep).mealProteinG, 30, reason: 'BMI over 30: the weight at BMI 25 (81 kg)');
      expect(targetsFor(const NutritionInputs(kg: 80), MealGoal.keep).mealProteinG, isNull);
    });
    test('kept with the target; older targets use about a fifth of the day', () {
      final row = targetRow(targetsFor(man(), MealGoal.keep), dayKey(DateTime.now()));
      expect(row.extra['meal_p'], 30);
      expect(row.mealProtein, 30);
      expect(MealTarget(fromDay: row.fromDay, kcal: 2500, protein: 160).mealProtein, 30); // 32 -> 30
      expect(MealTarget(fromDay: row.fromDay, kcal: 2500).mealProtein, isNull);
    });
    test('the fill only fills: full is full, never past it', () {
      expect(MealProteinFill.part(15, 30), 0.5);
      expect(MealProteinFill.part(60, 30), 1.0);
      expect(MealProteinFill.part(5, 0), 0.0);
      expect(MealProteinFill.part(double.nan, 30), 0.0);
    });
  });

  group('the app: settings and the AI keep the split', () {
    sqfliteFfiInit();
    TestWidgetsFlutterBinding.ensureInitialized();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (c) async => null);
    final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());

    Future<AppState> app(List<int> weekdays) async {
      final dir = Directory.systemTemp.createTempSync('m5t');
      final s = await AppState.forTest(await Repo.open('${dir.path}/t.db', factory: databaseFactoryFfi), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(Profile(goal: Goal.both, days: weekdays.isEmpty ? 3 : weekdays.length, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg, age: 35, sex: 'm', heightCm: 180, bodyKg: 80, weekdays: weekdays));
      await s.makeBuiltInPlan();
      await s.saveSettings(s.settings.copyWith(mealsOn: true, mealsOffered: true, mealGoal: 'keep', bodyUnit: 'kg', lenUnit: 'cm'));
      return s;
    }

    test('a goal change from Settings carries the split with fresh numbers and today\'s weekdays', () async {
      final s = await app(const [1, 3, 5]);
      expect(planWeekdays(s), [1, 3, 5]);
      final (i, _) = await inputsNow(s);
      final keep = targetsFor(i, MealGoal.keep);
      await s.repo.meals.setTarget(targetRow(keep, addDays(dayKey(DateTime.now()), -30), splitOn: true, splitDays: planWeekdays(s)));
      expect((await s.repo.meals.targetOn(next(DateTime.monday)))!.kcal, daySplitFor(keep, 3)!.trainKcal);
      expect((await s.repo.meals.targetOn(next(DateTime.tuesday)))!.kcal, daySplitFor(keep, 3)!.restKcal);
      final ch = await saveMealGoal(s, goal: MealGoal.gain);
      final sp = daySplitFor(ch.targets, 3)!;
      final tue = (await s.repo.meals.targetOn(next(DateTime.tuesday)))!;
      expect(splitOnOf(tue), isTrue);
      // today's row is the new one; a later Tuesday is a rest day of the gain target
      expect(tue.kcal, sp.restKcal);
      expect(tue.baseKcal, ch.targets.kcal);
      // the plan moves to Tue/Thu: the next change uses them
      await s.saveProfile(s.profile!.copyWith(weekdays: const [2, 4], days: 2));
      await saveMealGoal(s, goal: MealGoal.keep);
      final tue2 = (await s.repo.meals.targetOn(next(DateTime.tuesday)))!;
      expect(tue2.dayKind(next(DateTime.tuesday)), 'train');
      await s.repo.close();
    });
    test('off by default: a new target has no split', () async {
      final s = await app(const [1, 3, 5]);
      await saveMealGoal(s, goal: MealGoal.lose);
      final t = (await s.repo.meals.targetOn(dayKey(DateTime.now())))!;
      expect(splitOnOf(t), isFalse);
      expect(t.dayKind(next(DateTime.monday)), isNull);
      expect(t.extra['meal_p'], isNotNull);
      await s.repo.close();
    });
  });
}

extension on NutritionInputs {
  NutritionInputs copyAdaptive(double a) => NutritionInputs(kg: kg, heightCm: heightCm, age: age, sex: sex, fatPct: fatPct, activity: activity, trainingAge: trainingAge, trainingKcalPerDay: trainingKcalPerDay, adaptiveKcal: a, pregnancy: pregnancy, loggedFatPct: loggedFatPct);
}
