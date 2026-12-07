import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/meals/nutrition.dart';

final day0 = DateTime(2026, 3, 1);
DateTime dayN(int n) => DateTime(2026, 3, 1 + n);

/// A plain example: 80 kg, 180 cm, 30, man; resting 1780.
NutritionInputs man({double kg = 80, double cm = 180, int age = 30, String? sex = 'm', LifeActivity activity = LifeActivity.moderate, double training = 200, double? adaptive, TrainingAge ta = TrainingAge.intermediate, String? pregnancy, int? trimester, bool breastfeeding = false, int? months, double? fat, double? protein}) =>
    NutritionInputs(kg: kg, heightCm: cm, age: age, sex: sex, activity: activity, trainingKcalPerDay: training, adaptiveKcal: adaptive, trainingAge: ta, pregnancy: pregnancy, trimester: trimester, breastfeeding: breastfeeding, monthsSinceBirth: months, fatPct: fat, proteinPerKg: protein);

/// Noise-free logs: [kcal] every day, weight moving [kgPerDay], for [days] days from day0.
(List<DayIntake>, List<WeighIn>) steady(int days, double kcal, double kgPerDay, {double startKg = 80}) => (
      [for (var d = 0; d < days; d++) DayIntake(dayN(d), kcal)],
      [for (var d = 0; d < days; d++) WeighIn(dayN(d).add(const Duration(hours: 7)), startKg + kgPerDay * d)],
    );

class Sim {
  final List<DayIntake> intake = [];
  final List<WeighIn> weighIns = [];
}

/// Synthetic logs with a known true maintenance: intake [meanIntake] +-300 a day, true weight
/// moving (intake - maintenance) / 7700 a day, the scale off by +-0.8 kg water and now and then a
/// 1.5 kg spike; 20 % of food days and 40 % of weigh-ins are missing. [logged] scales what is
/// written down (0.85 = always 15 % under). [typoDay] adds 5 kg to a weigh-in.
Sim simulate(int seed, {int days = 60, double maintenance = 2500, double meanIntake = 2000, double startKg = 85, double logged = 1.0, int? typoDay}) {
  final r = Random(seed);
  final s = Sim();
  var kg = startKg;
  for (var d = 0; d < days; d++) {
    // draw every random number each day, so a typo run and its twin share the same noise
    final water = (r.nextDouble() * 2 - 1) * 0.8, spike = r.nextDouble() < 0.05 ? 1.5 : 0.0;
    final weighed = r.nextDouble() >= 0.4, wrote = r.nextDouble() >= 0.2;
    final eaten = meanIntake + (r.nextDouble() * 2 - 1) * 300;
    if (weighed) {
      // the typo lands on the first weigh-in on or after its day
      final typo = typoDay != null && d >= typoDay;
      if (typo) typoDay = null;
      s.weighIns.add(WeighIn(dayN(d).add(const Duration(hours: 7)), kg + water + spike + (typo ? 5 : 0)));
    }
    if (wrote) s.intake.add(DayIntake(dayN(d), eaten * logged));
    kg += (eaten - maintenance) / kcalPerKg;
  }
  return s;
}

/// Runs the estimate day by day the way the app would; returns the figure at each day (null = none).
List<MaintenanceEstimate?> run(Sim s, {int days = 60, double formula = 2800, double resting = 1800}) {
  MaintenanceEstimate? est;
  final out = <MaintenanceEstimate?>[];
  for (var d = 0; d <= days; d++) {
    est = adaptiveMaintenance(s.intake, s.weighIns, today: dayN(d), formulaKcal: formula, restingKcal: resting, previous: est);
    out.add(est);
  }
  return out;
}

void main() {
  test('the file is pure Dart: no Flutter import', () {
    final src = File('lib/meals/nutrition.dart').readAsStringSync();
    final imports = [for (final l in const LineSplitter().convert(src)) if (l.startsWith('import ')) l];
    expect(imports, ["import 'dart:math' as math;", "import '../domain/units.dart';"]);
    expect(File('lib/domain/units.dart').readAsStringSync().contains('package:flutter'), false);
    expect(File('lib/domain/exercise.dart').readAsStringSync().contains('package:flutter'), false);
  });

  group('resting energy', () {
    test('Mifflin-St Jeor', () {
      expect(bmrMifflin(80, 180, 30, SexEq.male), 1780);
      expect(bmrMifflin(80, 180, 30, SexEq.female), 1614);
      expect(bmrMifflin(80, 180, 30, SexEq.average), 1697); // the midpoint
      expect(bmrMifflin(60, 165, 45, SexEq.female), 600 + 1031.25 - 225 - 161);
      expect(sexEqOf('m'), SexEq.male);
      expect(sexEqOf('f'), SexEq.female);
      expect(sexEqOf(null), SexEq.average);
    });
    test('Katch-McArdle when body fat is known', () {
      expect(bmrKatch(80, 20), closeTo(370 + 21.6 * 64, 1e-9));
      expect(man(fat: 20).restingKcal, closeTo(1752.4, 1e-9));
      expect(man().restingKcal, 1780);
      expect(man(fat: 80).restingKcal, 1780); // not a body fat: Mifflin
    });
  });

  group('activity and training', () {
    test('life outside the gym: 1.2 to 1.55', () {
      expect([for (final a in LifeActivity.values) activityFactor(a)], [1.2, 1.375, 1.55]);
      expect(lifeActivityOf('light'), LifeActivity.light);
      expect(lifeActivityOf('moderate'), LifeActivity.moderate);
      expect(lifeActivityOf(null), LifeActivity.sedentary);
      expect(lifeActivityOf('very'), LifeActivity.sedentary);
      for (final a in LifeActivity.values) {
        expect(lifeActivityLabel[a], isNotNull);
        expect(lifeActivityHelp[a], isNotNull);
      }
      expect(man(activity: LifeActivity.sedentary, training: 0).formulaKcal, closeTo(1780 * 1.2, 1e-9));
      expect(man().formulaKcal, closeTo(1780 * 1.55 + 200, 1e-9));
    });
    test('a session is net kcal: (MET - 1) x kg x hours', () {
      expect(sessionKcal(3.5, 80, 1), 200);
      expect(sessionKcal(5.0, 100, 1.5), 600);
      expect(sessionKcal(0.5, 80, 1), 0);
      expect([for (final k in SessionKind.values) metOf(k)], [3.5, 5.0, 5.8, 6.0, 3.0]);
    });
    test('training is averaged over 7 days', () {
      final now = dayN(20);
      final s = [
        TrainedSession(dayN(20), 60),
        TrainedSession(dayN(18), 60, kind: SessionKind.heavy), // 320
        TrainedSession(dayN(14), 90, kind: SessionKind.circuit), // 4.8 x 80 x 1.5 = 576
        TrainedSession(dayN(13), 60), // 8 days back: out
        TrainedSession(dayN(21), 60), // tomorrow: out
      ];
      expect(trainingKcal(s, 80, now), closeTo((200 + 320 + 576) / 7, 1e-9));
      expect(trainingKcal(const [], 80, now), 0);
      // the same on a rest day and a gym day of that week
      expect(trainingKcal([TrainedSession(dayN(18), 60)], 80, dayN(18)), trainingKcal([TrainedSession(dayN(18), 60)], 80, dayN(19)));
      // an own MET, and a session left open overnight counts 4 hours at most
      expect(trainingKcal([TrainedSession(dayN(20), 60, met: 7)], 80, now), closeTo(480 / 7, 1e-9));
      expect(trainingKcal([TrainedSession(dayN(20), 900)], 80, now), closeTo(800 / 7, 1e-9));
    });
  });

  group('units', () {
    test('pounds, stone and inches come in through the app helpers', () {
      final lb = NutritionInputs.inUnits(weight: 176.37, bodyUnit: BodyUnit.lb, height: 70.866, lenUnit: Unit.lb, age: 30, sex: 'm');
      expect(lb.kg, closeTo(80, 0.01));
      expect(lb.heightCm, closeTo(180, 0.01));
      expect(lb.restingKcal, closeTo(1780, 0.2));
      final st = NutritionInputs.inUnits(weight: 12.5, bodyUnit: BodyUnit.st, height: 180, age: 30, sex: 'f');
      expect(st.kg, closeTo(lbToKg(175), 1e-9));
      expect(NutritionInputs.inUnits(weight: parseBody('12 st 8', BodyUnit.st), height: 180).kg, closeTo(lbToKg(176), 1e-9));
      expect(NutritionInputs.inUnits(weight: 80, height: 180, age: 30).kg, 80);
    });
    test('a rate in the person\'s unit', () {
      expect(rateWords(0.5, 80, BodyUnit.kg), '0.4 kg a week');
      expect(rateWords(0.5, 80, BodyUnit.lb), '0.9 lb a week');
      expect(rateWords(0.5, 80, BodyUnit.st), '0.9 lb a week');
      expect(rateKcal(0.5, 80), closeTo(440, 1e-9));
      expect(rateKcal(0.25, 80), closeTo(220, 1e-9));
    });
    test('days', () {
      expect(ymd(DateTime(2026, 3, 9, 23, 59)), '2026-03-09');
      expect(dayNo(DateTime(2026, 3, 9, 23, 59)), dayNo(DateTime(2026, 3, 9)));
      expect(dayNo(DateTime(2026, 3, 10)) - dayNo(DateTime(2026, 3, 9, 23)), 1);
      // across a daylight-saving change the day count still steps by one
      expect(dayNo(DateTime(2026, 11, 2)) - dayNo(DateTime(2026, 10, 25)), 8);
      expect(dayOfNo(dayNo(DateTime(2026, 3, 29, 12))), DateTime(2026, 3, 29));
      expect(DayIntake.ymd('2026-03-09', 2000).day, DateTime(2026, 3, 9));
      expect(fmtKcal(2350), '2,350');
      expect(fmtKcal(950), '950');
      expect(fmtKcal(12000), '12,000');
    });
  });

  group('goal rates', () {
    test('ranges by training age', () {
      expect(rateRange(MealGoal.lose, TrainingAge.beginner), (min: 0.25, max: 1.0, normal: 0.5));
      expect(rateRange(MealGoal.gain, TrainingAge.beginner), (min: 0.25, max: 0.5, normal: 0.35));
      expect(rateRange(MealGoal.gain, TrainingAge.intermediate), (min: 0.15, max: 0.35, normal: 0.25));
      expect(rateRange(MealGoal.gain, TrainingAge.advanced), (min: 0.1, max: 0.2, normal: 0.15));
      expect(rateRange(MealGoal.keep, TrainingAge.advanced).max, 0);
      expect(trainingAgeOf('new'), TrainingAge.beginner);
      expect(trainingAgeOf('some'), TrainingAge.intermediate);
      expect(trainingAgeOf('years'), TrainingAge.advanced);
    });
    test('a rate is held inside its range', () {
      expect(clampRate(MealGoal.lose, TrainingAge.advanced, 3), 1.0);
      expect(clampRate(MealGoal.lose, TrainingAge.advanced, 0.1), 0.25);
      expect(clampRate(MealGoal.lose, TrainingAge.advanced, -0.75), 0.75);
      expect(clampRate(MealGoal.lose, TrainingAge.advanced, null), 0.5);
      expect(clampRate(MealGoal.lose, TrainingAge.advanced, double.nan), 0.5);
      expect(clampRate(MealGoal.gain, TrainingAge.advanced, 0.5), 0.2);
      expect(clampRate(MealGoal.gain, TrainingAge.beginner, 0.5), 0.5);
      expect(clampRate(MealGoal.keep, TrainingAge.beginner, 0.5), 0);
    });
  });

  group('targets', () {
    test('lose, keep and gain from the formula', () {
      // maintenance 1780 x 1.55 + 200 = 2959
      final keep = targetsFor(man(), MealGoal.keep);
      expect(keep.status, TargetStatus.ok);
      expect(keep.kcal, 2960);
      expect(keep.maintenanceKcal, 2960);
      expect(keep.restingKcal, 1780);
      expect(keep.adaptive, false);
      expect(keep.plannedPctPerWeek, 0);
      final lose = targetsFor(man(), MealGoal.lose);
      expect(lose.ratePct, 0.5);
      expect(lose.kcal, 2520); // 2959 - 440
      expect(lose.limit, TargetLimit.none);
      expect(lose.plannedPctPerWeek, closeTo(-0.5, 0.01));
      expect(lose.notes, isEmpty);
      final gain = targetsFor(man(), MealGoal.gain);
      expect(gain.ratePct, 0.25);
      expect(gain.kcal, 3180); // 2959 + 220
      expect(gain.plannedPctPerWeek, closeTo(0.25, 0.01));
    });
    test('the estimate from the logs replaces the formula', () {
      final t = targetsFor(man(adaptive: 2600), MealGoal.lose);
      expect(t.adaptive, true);
      expect(t.maintenanceKcal, 2600);
      expect(t.kcal, 2160);
    });
    test('deficit at most 25 %, surplus at most 20 %', () {
      final lose = targetsFor(man(), MealGoal.lose, ratePct: 1.0); // -880 asked, 25 % = 739.75
      expect(lose.limit, TargetLimit.deficitCap);
      expect(lose.kcal, 2220);
      expect(lose.plannedPctPerWeek, closeTo(-0.84, 0.01));
      expect(lose.notes.first, contains('2,220'));
      expect(lose.notes, contains(fastLossWords), reason: 'M5: 1 % a week is above 0.7 %');
      // 150 kg beginner at 0.5 %: +825 asked; maintenance 2805 x 1.2 = 3366, 20 % = 673
      final big = man(kg: 150, cm: 190, activity: LifeActivity.sedentary, training: 0, ta: TrainingAge.beginner);
      final gain = targetsFor(big, MealGoal.gain, ratePct: 0.5);
      expect(gain.limit, TargetLimit.surplusCap);
      expect(gain.kcal, roundKcal(big.formulaKcal! * 1.2));
      expect(gain.notes.single, contains('Your rate will be slower.'));
    });
    test('never under the resting estimate nor 1200 / 1500', () {
      // sedentary: 1780 x 1.2 = 2136, - 440 = 1696 < resting 1780
      final t = targetsFor(man(activity: LifeActivity.sedentary, training: 0), MealGoal.lose);
      expect(t.limit, TargetLimit.floor);
      expect(t.kcal, 1780);
      expect(t.notes.single, 'We set your target to 1,780 because going lower isn\'t something this app supports. Your rate will be slower.');
      expect(t.plannedPctPerWeek, closeTo(-(2136 - 1780) * 7 / 7700 / 80 * 100, 1e-6));
      // a small woman: resting 10x45 + 6.25x150 - 5x60 - 161 = 926.5: the 1200 floor holds
      final w = man(kg: 45, cm: 150, age: 60, sex: 'f', activity: LifeActivity.sedentary, training: 0);
      // M5: lose with the floor at or above maintenance (1112): no gap possible, maintenance
      expect(targetsFor(w, MealGoal.lose).kcal, 1110);
      expect(targetsFor(w, MealGoal.lose).limit, TargetLimit.noDeficit);
      expect(targetsFor(w, MealGoal.keep).kcal, 1200); // 1112 maintenance: still the floor
      // a small man: 1500; no sex set: 1350
      final m = man(kg: 50, cm: 155, age: 70, activity: LifeActivity.sedentary, training: 0);
      expect(m.restingKcal, 500 + 968.75 - 350 + 5);
      expect(targetsFor(m, MealGoal.lose).kcal, 1350); // M5: maintenance 1348.5, under the 1500 floor
      expect(targetsFor(m, MealGoal.keep).kcal, 1500);
      final n = man(kg: 50, cm: 155, age: 70, sex: null, activity: LifeActivity.sedentary, training: 0);
      expect(targetsFor(n, MealGoal.lose).kcal, 1250); // M5: maintenance 1248.9, under the 1350 floor
      expect(targetsFor(n, MealGoal.keep).kcal, 1350);
      expect(kcalFloor(1780, SexEq.male), 1780);
      expect(kcalFloor(1100, SexEq.female), 1200);
      // a floor that is no multiple of 10 is rounded up, never down
      final odd = man(kg: 80.4, activity: LifeActivity.sedentary, training: 0); // resting 1784
      expect(targetsFor(odd, MealGoal.lose).kcal, 1790);
    });
    test('no sex set uses the middle equation and says so', () {
      final t = targetsFor(man(sex: null), MealGoal.keep);
      expect(t.restingKcal, 1700);
      expect(t.notes.single, contains('middle of the two equations'));
    });
    test('missing answers are asked for, not guessed', () {
      final t = targetsFor(const NutritionInputs(kg: 80), MealGoal.lose);
      expect(t.status, TargetStatus.needMore);
      expect(t.missing, ['height', 'age']);
      expect(t.kcal, isNull);
      expect(targetsFor(const NutritionInputs(), MealGoal.keep).missing, ['weight', 'height', 'age']);
      expect(targetsFor(man(kg: 900), MealGoal.keep).missing, ['weight']);
      expect(targetsFor(man(kg: double.nan), MealGoal.keep).missing, ['weight']);
    });
  });

  group('macros', () {
    test('protein by goal', () {
      expect(proteinPerKgFor(MealGoal.keep, 0), 1.8);
      expect(proteinPerKgFor(MealGoal.gain, 0.25), 1.8);
      expect(proteinPerKgFor(MealGoal.lose, 0.5), 2.0);
      expect(proteinPerKgFor(MealGoal.lose, 0.75), 2.2);
      expect(proteinPerKgFor(MealGoal.keep, 0, own: 1.0), 1.6);
      expect(proteinPerKgFor(MealGoal.keep, 0, own: 3.0), 2.2);
      expect(proteinPerKgFor(MealGoal.lose, 0.5, own: 1.6), 2.0);
      expect(proteinPerKgFor(MealGoal.keep, 0, careful: true, own: 2.2), 2.0);
      expect(proteinPerKgFor(MealGoal.lose, 1, careful: true), 1.8);
    });
    test('worked example: 2520 kcal at 80 kg, losing', () {
      final t = targetsFor(man(), MealGoal.lose);
      expect(t.proteinG, 160); // 2.0 g/kg
      expect(t.fatG, 70); // 25 % of 2520
      expect(t.carbsG, 315); // the rest: 1250 / 4 = 312.5
      expect((4 * t.proteinG! + 4 * t.carbsG! + 9 * t.fatG! - t.kcal!).abs(), lessThanOrEqualTo(10));
      final keep = targetsFor(man(), MealGoal.keep);
      expect(keep.proteinG, 145); // 1.8 x 80 = 144
    });
    test('fat never under 0.6 g/kg nor 20 %; it gives way before protein', () {
      // 100 kg at 1800 kcal: protein 220 g (880), 25 % fat = 50 g < 0.6 g/kg = 60 g
      final m = macrosFor(1800, kg: 100, heightCm: 185, proteinPerKg: 2.2);
      expect(m.proteinG, 220);
      expect(m.fatG, 60);
      expect(m.carbsG, 95);
      // 110 kg at 1500 kcal: carbs would be under 50 g, fat is already at its minimum
      final tight = macrosFor(1500, kg: 110, heightCm: 195, proteinPerKg: 2.2);
      // and protein gives way next: (1500 - 66 x 9) / 4 = 226
      expect(tight.fatG, 70); // 0.6 x 110 = 66, rounded up
      expect(tight.proteinG, 225);
      expect(tight.carbsG, 0);
      // 1200 kcal at 110 kg: protein comes down, but not under 1.6 g/kg
      final low = macrosFor(1200, kg: 110, heightCm: 195, proteinPerKg: 2.2);
      expect(low.proteinG, 180); // 1.6 x 110 = 176, rounded up
      expect(low.fatG, 70);
      expect(low.carbsG, 0);
    });
    test('BMI over 30: protein on the weight at BMI 25', () {
      expect(proteinKg(80, 180), 80);
      expect(proteinKg(130, 180), closeTo(81, 1e-9));
      final m = macrosFor(2500, kg: 130, heightCm: 180, proteinPerKg: 2.0);
      expect(m.proteinG, 160);
      expect(m.fatG, 80); // max(25 % = 69, 0.6 x 130 = 78)
    });
    test('rules hold for anyone (sweep)', () {
      final r = Random(7);
      for (var n = 0; n < 4000; n++) {
        final kg = 40 + r.nextDouble() * 160, cm = 145 + r.nextDouble() * 60;
        final i = NutritionInputs(
          kg: kg,
          heightCm: cm,
          age: 18 + r.nextInt(70),
          sex: const ['m', 'f', null][r.nextInt(3)],
          fatPct: r.nextBool() ? null : 8 + r.nextDouble() * 35,
          activity: LifeActivity.values[r.nextInt(3)],
          trainingAge: TrainingAge.values[r.nextInt(3)],
          trainingKcalPerDay: r.nextDouble() * 400,
          adaptiveKcal: r.nextBool() ? null : 1300 + r.nextDouble() * 3000,
          proteinPerKg: r.nextBool() ? null : 1 + r.nextDouble() * 2,
        );
        final goal = MealGoal.values[r.nextInt(3)];
        final t = targetsFor(i, goal, ratePct: r.nextBool() ? null : r.nextDouble() * 2);
        final why = 'kg $kg cm $cm age ${i.age} sex ${i.sex} goal $goal -> ${t.kcal} P${t.proteinG} C${t.carbsG} F${t.fatG}';
        expect(t.status, TargetStatus.ok, reason: why);
        final kcal = t.kcal!, tdee = i.adaptiveKcal ?? i.formulaKcal!;
        final floor = kcalFloor(i.restingKcal!, sexEqOf(i.sex));
        expect(kcal % 10, 0, reason: why);
        expect(t.proteinG! % 5 + t.carbsG! % 5 + t.fatG! % 5, 0, reason: why);
        if (t.limit == TargetLimit.noDeficit) {
          // M5: lose with the floor at or above maintenance: maintenance, never under resting
          expect(t.goal, MealGoal.lose, reason: why);
          expect(floor >= tdee, true, reason: why);
          expect(kcal >= i.restingKcal! - 1e-9, true, reason: 'resting: $why');
          expect(kcal <= max(tdee, i.restingKcal!) + 10, true, reason: 'no gap: $why');
        } else {
          expect(kcal >= floor - 1e-9, true, reason: 'floor: $why');
        }
        // a floor may lift the target above these, a cap never lets it past them
        if (t.limit != TargetLimit.floor && t.limit != TargetLimit.noDeficit) {
          expect(kcal >= tdee * 0.75 - 5, true, reason: 'deficit: $why');
          expect(kcal <= tdee * 1.2 + 5, true, reason: 'surplus: $why');
          if (t.goal == MealGoal.lose) expect(kcal <= tdee + 5, true, reason: why);
          if (t.goal == MealGoal.gain) expect(kcal >= tdee - 5, true, reason: why);
          expect(t.plannedPctPerWeek.abs() <= t.ratePct + 0.02, true, reason: 'rate: $why');
        }
        if (bmiOf(kg, cm) < 18.5) expect(t.goal == MealGoal.lose, false, reason: why);
        final ref = proteinKg(kg, cm);
        expect(t.proteinG! >= 1.6 * ref - 1e-6, true, reason: 'protein low: $why');
        // M5: losing with a body fat % known, up to 2.4 g/kg (2.6 g per kg of lean mass)
        final lean = t.goal == MealGoal.lose && i.proteinPerKg == null && i.fatPct != null;
        expect(t.proteinG! <= (lean ? 2.4 : 2.2) * ref + 5, true, reason: 'protein high: $why');
        expect(t.fatG! >= 0.6 * kg - 1e-6, true, reason: 'fat g/kg: $why');
        expect(t.fatG! * 9 >= 0.2 * kcal - 1e-6, true, reason: 'fat 20 %: $why');
        if (t.carbsG! > 0) expect((4 * t.proteinG! + 4 * t.carbsG! + 9 * t.fatG! - kcal).abs() <= 10, true, reason: 'sum: $why');
      }
    });
  });

  group('safety', () {
    test('pregnancy: keep only, no deficit, kcal by trimester', () {
      NutritionInputs p(int? tri, {double? adaptive}) => man(kg: 65, cm: 168, sex: 'f', pregnancy: 'pregnant', trimester: tri, adaptive: adaptive);
      final base = roundKcal(p(1).formulaKcal!);
      for (final g in MealGoal.values) {
        expect(targetsFor(p(1), g).kcal, base, reason: '$g');
        expect(targetsFor(p(2), g).kcal, roundKcal(p(2).formulaKcal! + 340), reason: '$g');
        expect(targetsFor(p(3), g).kcal, roundKcal(p(3).formulaKcal! + 452), reason: '$g');
        expect(targetsFor(p(null), g).kcal, base, reason: '$g');
        expect(targetsFor(p(2), g).goal, MealGoal.keep);
        expect(targetsFor(p(2), g, ratePct: 1).plannedPctPerWeek, 0);
      }
      final lose = targetsFor(p(2), MealGoal.lose, ratePct: 1.0);
      expect(lose.loseRefused, true);
      expect(lose.careful, true);
      expect(lose.extraKcal, 340);
      expect(lose.notes, contains('General guide; your midwife or doctor may advise differently.'));
      expect(lose.proteinG, 115); // 1.8 x 65 = 117: no "cutting" protein
      // weight is meant to rise: a low figure from the logs is not used
      final low = targetsFor(p(3, adaptive: 1500), MealGoal.keep);
      expect(low.adaptive, false);
      expect(low.kcal, roundKcal(p(3).formulaKcal! + 452));
    });
    test('after a birth: keep only; breastfeeding adds 330 then 400', () {
      NutritionInputs p({bool bf = false, int? months}) => man(kg: 70, cm: 168, sex: 'f', pregnancy: 'postpartum', breastfeeding: bf, months: months);
      final base = p().formulaKcal!;
      expect(targetsFor(p(), MealGoal.lose).kcal, roundKcal(base));
      expect(targetsFor(p(bf: true, months: 2), MealGoal.lose).kcal, roundKcal(base + 330));
      expect(targetsFor(p(bf: true, months: 6), MealGoal.keep).kcal, roundKcal(base + 330));
      expect(targetsFor(p(bf: true, months: 7), MealGoal.keep).kcal, roundKcal(base + 400));
      expect(targetsFor(p(bf: true, months: 12), MealGoal.keep).kcal, roundKcal(base + 400));
      expect(targetsFor(p(bf: true, months: 13), MealGoal.keep).kcal, roundKcal(base));
      expect(targetsFor(p(bf: true), MealGoal.keep).kcal, roundKcal(base + 330));
      final lose = targetsFor(p(bf: true, months: 2), MealGoal.lose);
      expect(lose.loseRefused, true);
      expect(lose.goal, MealGoal.keep);
      expect(lose.notes.first, contains('ask your health visitor or doctor before aiming to lose'));
    });
    test('careful mode never gives a deficit (sweep)', () {
      final r = Random(11);
      for (var n = 0; n < 2000; n++) {
        final i = NutritionInputs(
          kg: 45 + r.nextDouble() * 80,
          heightCm: 150 + r.nextDouble() * 40,
          age: 18 + r.nextInt(30),
          sex: 'f',
          activity: LifeActivity.values[r.nextInt(3)],
          trainingKcalPerDay: r.nextDouble() * 300,
          adaptiveKcal: r.nextBool() ? null : 1200 + r.nextDouble() * 2500,
          pregnancy: r.nextBool() ? 'pregnant' : 'postpartum',
          trimester: r.nextBool() ? null : 1 + r.nextInt(3),
          breastfeeding: r.nextBool(),
          monthsSinceBirth: r.nextBool() ? null : r.nextInt(20),
        );
        final t = targetsFor(i, MealGoal.values[r.nextInt(3)], ratePct: r.nextDouble() * 2);
        expect(t.goal, MealGoal.keep);
        expect(t.kcal! >= i.formulaKcal! - 5, true, reason: '${t.kcal} under ${i.formulaKcal}');
        expect(t.kcal! >= roundKcal(i.formulaKcal!) + t.extraKcal - 10, true);
        expect(t.proteinG! <= 2.0 * i.kg! + 5, true);
      }
    });
    test('lose is refused under BMI 18.5', () {
      final thin = man(kg: 55, cm: 180); // BMI 17
      final t = targetsFor(thin, MealGoal.lose);
      expect(t.loseRefused, true);
      expect(t.goal, MealGoal.keep);
      expect(t.kcal, roundKcal(thin.formulaKcal!));
      expect(t.notes.single, contains('doesn\'t set goals in that range'));
      expect(targetsFor(thin, MealGoal.gain).goal, MealGoal.gain);
      // just above the line it is allowed
      final ok = man(kg: 60.5, cm: 180); // BMI 18.7
      expect(targetsFor(ok, MealGoal.lose).goal, MealGoal.lose);
      expect(man(kg: 59.9, cm: 180).bmi! < 18.5, true);
      expect(targetsFor(man(kg: 59.9, cm: 180), MealGoal.lose).loseRefused, true);
    });
    test('every age gets targets, with no age note', () {
      for (final age in [1, 5, 12, 13, 15, 17, 18, 40]) {
        for (final g in MealGoal.values) {
          final t = targetsFor(man(age: age, adaptive: 2500), g);
          expect(t.status, TargetStatus.ok, reason: 'age $age $g');
          expect(t.kcal, isNotNull);
          expect(t.notes.join(), isNot(contains('18s')));
        }
      }
      // a missing value is just missing, whatever the age
      expect(targetsFor(const NutritionInputs(age: 16), MealGoal.lose).status, TargetStatus.needMore);
    });
  });

  group('estimate from the logs', () {
    test('steady weight: maintenance is what was eaten', () {
      final (i, w) = steady(30, 2400, 0);
      final win = energyWindow(i, w, today: dayN(30))!;
      expect(win.loggedDays, 21);
      expect(win.weighDays, 21);
      expect(win.meanIntake, closeTo(2400, 1e-9));
      expect(win.slopeKgPerDay, closeTo(0, 1e-12));
      expect(win.observedKcal, closeTo(2400, 1e-6));
      expect(win.midKg, closeTo(80, 1e-9));
    });
    test('a falling weight adds 7700 kcal per kg', () {
      final (i, w) = steady(30, 2000, -0.05);
      final win = energyWindow(i, w, today: dayN(30))!;
      expect(win.slopeKgPerDay, closeTo(-0.05, 1e-9));
      expect(win.observedKcal, closeTo(2385, 1e-4));
      expect(win.pctPerWeek, closeTo(-0.35 / win.midKg * 100, 1e-6));
      final (i2, w2) = steady(30, 3000, 0.02);
      expect(energyWindow(i2, w2, today: dayN(30))!.observedKcal, closeTo(2846, 1e-4));
    });
    test('needs 10 logged days and 4 weigh-ins over 10 days', () {
      List<DayIntake> food(int n) => [for (var d = 0; d < n; d++) DayIntake(dayN(d), 2400)];
      List<WeighIn> scale(List<int> days) => [for (final d in days) WeighIn(dayN(d), 80)];
      final today = dayN(15);
      expect(energyWindow(food(15), scale([0, 4, 8, 12]), today: today), isNotNull);
      expect(energyWindow(food(9), scale([0, 4, 8, 12]), today: today), isNull); // 9 logged days
      expect(energyWindow(food(10), scale([0, 4, 8, 12]), today: today), isNotNull);
      expect(energyWindow(food(15), scale([0, 5, 12]), today: today), isNull); // 3 weigh-ins
      expect(energyWindow(food(15), scale([3, 6, 9, 12]), today: today), isNull); // 9 days apart
      expect(energyWindow(food(15), scale([2, 6, 9, 12]), today: today), isNotNull); // 10 days apart
      expect(energyWindow(food(15), scale([5, 5, 5, 5, 15]), today: today), isNull); // 2 days, not 5
      expect(energyWindow(const [], const [], today: today), isNull);
      // no estimate, so no step either
      expect(adaptiveMaintenance(food(9), scale([0, 4, 8, 12]), today: today, formulaKcal: 2600, restingKcal: 1800), isNull);
    });
    test('missed days are left out, never counted as zero', () {
      final (all, w) = steady(30, 2400, 0);
      const gaps = [10, 12, 13, 16, 19, 22, 25, 28]; // days with nothing written down
      final some = [for (var d = 0; d < 30; d++) if (!gaps.contains(d)) all[d]];
      expect(energyWindow(some, w, today: dayN(30))!.meanIntake, closeTo(2400, 1e-9));
      expect(energyWindow(some, w, today: dayN(30))!.loggedDays, 13);
      // a day marked incomplete, a stub of a day and a zero are all left out
      final mixed = [...some, DayIntake(dayN(10), 900, complete: false), DayIntake(dayN(13), 250), DayIntake(dayN(16), 0), DayIntake(dayN(19), double.nan)];
      final win = energyWindow(mixed, w, today: dayN(30))!;
      expect(win.meanIntake, closeTo(2400, 1e-9));
      expect(win.loggedDays, energyWindow(some, w, today: dayN(30))!.loggedDays);
    });
    test('today is not over: its food is not counted, its weigh-in is', () {
      final (i, w) = steady(30, 2400, 0);
      final withToday = [...i, DayIntake(dayN(30), 700)];
      expect(energyWindow(withToday, w, today: dayN(30))!.meanIntake, closeTo(2400, 1e-9));
      final w2 = [for (final x in w) if (dayNo(x.at) < dayNo(dayN(20))) x, WeighIn(dayN(30), 80)];
      expect(energyWindow(i, w2, today: dayN(30))!.weighSpanDays, 21);
    });
    test('several weigh-ins on a day count as one; a day given twice: the later', () {
      final (i, w) = steady(30, 2400, 0);
      final twice = [...w, for (final x in w) WeighIn(x.at.add(const Duration(hours: 12)), x.kg + 1)];
      final win2 = energyWindow(i, twice, today: dayN(30))!;
      expect(win2.weighDays, 21);
      expect(win2.midKg, closeTo(80.5, 1e-9));
      expect(energyWindow([...i, DayIntake(dayN(20), 3450)], w, today: dayN(30))!.meanIntake, closeTo(2450, 1e-9));
    });
    test('one mistyped weigh-in is clipped and barely moves the figure', () {
      final (i, w) = steady(30, 2400, -0.03);
      final base = energyWindow(i, w, today: dayN(30))!.observedKcal;
      for (final at in [9, 15, 22, 29]) {
        final typo = [for (final x in w) dayNo(x.at) == dayNo(dayN(at)) ? WeighIn(x.at, x.kg + 5) : x];
        final win = energyWindow(i, typo, today: dayN(30))!;
        expect(win.observedKcal, closeTo(base, 1e-6), reason: 'typo on day $at');
        expect(win.weighDays, 20, reason: 'left out of the 21');
        final kilos = [for (final x in w) dayNo(x.at) == dayNo(dayN(at)) ? WeighIn(x.at, 8.0) : x]; // "8" for "80"
        expect(energyWindow(i, kilos, today: dayN(30))!.observedKcal, closeTo(base, 1e-6), reason: '8 kg on day $at');
      }
      // too few weigh-ins to leave one out: it is clipped to 2.4 kg (3 % of 80) instead
      final few = [WeighIn(dayN(10), 80), WeighIn(dayN(16), 80), WeighIn(dayN(22), 80), WeighIn(dayN(28), 85)];
      final win = energyWindow(i, few, today: dayN(30))!;
      expect(win.weighDays, 4);
      expect(win.slopeKgPerDay.abs(), lessThan(2.4 / 12 + 1e-9));
    });
    test('the trend line for charts clips a spike and carries over gaps', () {
      final t = trendWeights([WeighIn(dayN(0), 80), WeighIn(dayN(1), 80), WeighIn(dayN(2), 90), WeighIn(dayN(3), 80), WeighIn(dayN(10), 81)]);
      expect(t.map((x) => x.at), [dayN(0), dayN(1), dayN(2), dayN(3), dayN(10)]);
      expect(t[1].kg, 80);
      expect(t[2].kg, closeTo(80.24, 1e-9)); // 0.1 x the 2.4 kg clip (3 % of 80), not 0.1 x 10
      expect(t[3].kg, closeTo(80.216, 1e-9));
      expect(t[4].kg, closeTo(80.216 + (1 - pow(0.9, 7)) * (81 - 80.216), 1e-9));
      expect(trendWeights(const []), isEmpty);
      // the order given does not matter
      expect(trendWeights([WeighIn(dayN(2), 82), WeighIn(dayN(0), 80)]).first.kg, 80);
    });
    test('one step a week, a quarter of the way, at most 150 kcal', () {
      final (i, w) = steady(80, 2400, 0);
      // 200 off: a quarter = 50
      final a = adaptiveMaintenance(i, w, today: dayN(30), formulaKcal: 2600, restingKcal: 1800)!;
      expect(a.kcal, closeTo(2550, 1e-6));
      expect(a.updates, 1);
      expect(a.updated, dayN(30));
      expect(a.observedKcal, closeTo(2400, 1e-6));
      expect(a.logsDisagree, false);
      // the same week: nothing changes
      for (var d = 31; d < 37; d++) {
        expect(identical(adaptiveMaintenance(i, w, today: dayN(d), formulaKcal: 2600, restingKcal: 1800, previous: a), a), true);
      }
      final b = adaptiveMaintenance(i, w, today: dayN(37), formulaKcal: 9999, restingKcal: 1800, previous: a)!;
      expect(b.kcal, closeTo(2512.5, 1e-6)); // from the last figure, not from the formula
      expect(b.updates, 2);
      // 1000 off: a quarter is 250, the cap makes it 150
      final far = adaptiveMaintenance(i, w, today: dayN(30), formulaKcal: 3400, restingKcal: 1800)!;
      expect(far.kcal, closeTo(3250, 1e-6));
      final farUp = adaptiveMaintenance(i, w, today: dayN(30), formulaKcal: 1400, restingKcal: 1800)!;
      expect(farUp.kcal, closeTo(1550, 1e-6));
      // after 4 updates the step is 0.15
      var e = a;
      for (var n = 1; n < 4; n++) {
        e = adaptiveMaintenance(i, w, today: dayN(30 + 7 * n), formulaKcal: 2600, restingKcal: 1800, previous: e)!;
      }
      expect(e.updates, 4);
      final f = adaptiveMaintenance(i, w, today: dayN(58), formulaKcal: 2600, restingKcal: 1800, previous: e)!;
      expect(f.kcal - e.kcal, closeTo(0.15 * (2400 - e.kcal), 1e-6));
      // a clock set back, or a window without data: the old figure stays
      expect(identical(adaptiveMaintenance(i, w, today: dayN(10), formulaKcal: 2600, restingKcal: 1800, previous: a), a), true);
      expect(identical(adaptiveMaintenance(i, w, today: dayN(200), formulaKcal: 2600, restingKcal: 1800, previous: a), a), true);
    });
    test('logs and weight that cannot both be right are held at the edge and flagged', () {
      final (i, w) = steady(30, 900, 0.05); // eating 900 and gaining: 515 kcal "maintenance"
      final e = adaptiveMaintenance(i, w, today: dayN(30), formulaKcal: 2400, restingKcal: 1800)!;
      expect(e.logsDisagree, true);
      expect(e.observedKcal, closeTo(515, 1e-4));
      expect(e.kcal, closeTo(2400 - 105, 1e-6)); // a quarter of the way to 1.1 x resting = 1980
      expect(e.words, contains('don\'t line up'));
      final (i2, w2) = steady(30, 6000, -0.1);
      final hi = adaptiveMaintenance(i2, w2, today: dayN(30), formulaKcal: 4400, restingKcal: 1800)!;
      expect(hi.logsDisagree, true);
      expect(hi.kcal, closeTo(4425, 1e-6)); // toward 2.5 x resting = 4500
    });
    test('the figure is kept as JSON and comes back the same', () {
      final (i, w) = steady(30, 2400, 0);
      final a = adaptiveMaintenance(i, w, today: dayN(30), formulaKcal: 2600, restingKcal: 1800)!;
      final b = MaintenanceEstimate.fromJson(jsonDecode(jsonEncode(a.toJson())))!;
      expect([b.kcal, b.day, b.updates, b.observedKcal, b.noiseKcal, b.logsDisagree], [a.kcal, a.day, a.updates, a.observedKcal, a.noiseKcal, a.logsDisagree]);
      expect(MaintenanceEstimate.fromJson(null), isNull);
      expect(MaintenanceEstimate.fromJson({'kcal': 'x'}), isNull);
      expect(MaintenanceEstimate.fromJson({'kcal': -5, 'day': 3}), isNull);
      expect(a.words, 'about 2,550 kcal (likely 2,450-2,650)');
      expect(a.range, (2450, 2650));
    });
    test('replaying the whole log gives the day-by-day figure', () {
      for (final seed in [1, 2, 3, 4, 5]) {
        final s = simulate(seed);
        final byDay = run(s);
        for (final d in [5, 14, 21, 33, 47, 60]) {
          final r = replayMaintenance(s.intake, s.weighIns, today: dayN(d), formulaKcal: 2800, restingKcal: 1800);
          expect(r?.kcal, byDay[d]?.kcal, reason: 'seed $seed day $d');
          expect(r?.day, byDay[d]?.day, reason: 'seed $seed day $d');
        }
      }
      expect(replayMaintenance(const [], const [], today: dayN(30), formulaKcal: 2800, restingKcal: 1800), isNull);
    });
  });

  group('simulator: 60 days with a known true maintenance of 2500', () {
    const seeds = 40;
    test('no figure before the minimum data; never more than 150 kcal a week', () {
      for (var seed = 1; seed <= seeds; seed++) {
        for (final formula in [2200.0, 2800.0, 3300.0]) {
          final est = run(simulate(seed), formula: formula);
          for (var d = 0; d < 10; d++) {
            expect(est[d], isNull, reason: 'seed $seed day $d');
          }
          expect(est[60], isNotNull, reason: 'seed $seed');
          var last = formula;
          int? lastDay;
          for (var d = 0; d <= 60; d++) {
            final e = est[d];
            if (e == null) continue;
            if (e.kcal != last) {
              expect((e.kcal - last).abs() <= maxWeeklyMoveKcal + 1e-9, true, reason: 'seed $seed day $d: $last -> ${e.kcal}');
              if (lastDay != null) expect(d - lastDay >= 7, true, reason: 'seed $seed day $d after $lastDay');
              lastDay = d;
              last = e.kcal;
            }
          }
          // any 7 days apart: still at most one step
          for (var d = 7; d <= 60; d++) {
            final a = est[d - 7]?.kcal ?? formula, b = est[d]?.kcal ?? formula;
            expect((b - a).abs() <= maxWeeklyMoveKcal + 1e-9, true, reason: 'seed $seed days ${d - 7}-$d');
          }
        }
      }
    });
    test('the figure closes in on the truth from a formula 300 off, either side', () {
      for (final formula in [2200.0, 2800.0]) {
        final errs = <double>[];
        for (var seed = 1; seed <= seeds; seed++) {
          final est = run(simulate(seed), formula: formula);
          final err = (est[60]!.kcal - 2500).abs();
          errs.add(err);
          expect(err, lessThan(simTolerance), reason: 'seed $seed formula $formula: ${est[60]!.kcal}');
        }
        final mean = errs.reduce((a, b) => a + b) / errs.length;
        // ignore: avoid_print
        print('formula $formula: mean error ${mean.round()}, worst ${errs.reduce(max).round()}');
        expect(mean, lessThan(simMeanTolerance));
        expect(mean, lessThan(300 * 0.6), reason: 'closer than where it started');
      }
    });
    test('gaining works the same way', () {
      final errs = <double>[];
      for (var seed = 1; seed <= seeds; seed++) {
        final est = run(simulate(seed + 100, meanIntake: 2900, startKg: 70), formula: 2300);
        errs.add((est[60]!.kcal - 2500).abs());
        expect(errs.last, lessThan(simTolerance), reason: 'seed $seed: ${est[60]!.kcal}');
      }
      expect(errs.reduce((a, b) => a + b) / errs.length, lessThan(simMeanTolerance));
    });
    test('one 5 kg typo: the figure moves under 50 kcal in 9 runs of 10, never a full step', () {
      final moves = <double>[];
      for (var seed = 1; seed <= seeds; seed++) {
        for (final typo in [20, 30, 44]) {
          final a = run(simulate(seed)), b = run(simulate(seed, typoDay: typo));
          var worst = 0.0;
          for (var d = 0; d <= 60; d++) {
            if (a[d] == null || b[d] == null) continue;
            worst = max(worst, (a[d]!.kcal - b[d]!.kcal).abs());
          }
          moves.add(worst);
          expect(worst, lessThan(maxWeeklyMoveKcal), reason: 'seed $seed typo day $typo');
        }
      }
      moves.sort();
      // ignore: avoid_print
      print('typo: median move ${moves[moves.length ~/ 2].round()}, 9 in 10 under ${moves[moves.length * 9 ~/ 10].round()}, worst ${moves.last.round()} kcal');
      expect(moves[moves.length * 9 ~/ 10], lessThan(50));
    });
    test('always logging 15 % under gives a steady figure 15 % low', () {
      final errs = <double>[];
      for (var seed = 1; seed <= seeds; seed++) {
        // eating at maintenance, writing down 85 %: "logged calories" maintenance is 2125
        final est = run(simulate(seed, days: 90, meanIntake: 2500, logged: 0.85), days: 90, formula: 2300);
        errs.add((est[90]!.kcal - 2125).abs());
        expect(errs.last, lessThan(simTolerance), reason: 'seed $seed: ${est[90]!.kcal}');
      }
      expect(errs.reduce((a, b) => a + b) / errs.length, lessThan(simMeanTolerance));
    });
  });

  group('on track', () {
    final lose = targetsFor(man(), MealGoal.lose); // 2520, plan -0.5 %/week
    EnergyWindow win(double pctPerWeek, {double intake = 2520, double kg = 80}) => EnergyWindow(loggedDays: 18, weighDays: 12, weighSpanDays: 20, meanIntake: intake, slopeKgPerDay: pctPerWeek / 100 * kg / 7, midKg: kg, observedKcal: intake - pctPerWeek / 100 * kg / 7 * 7700, noiseKcal: 120);
    OnTrack at(NutritionTargets t, double pct, {double? intake, int? current, TrainingAge ta = TrainingAge.intermediate, bool hide = false}) =>
        onTrack(targets: t, trainingAge: ta, window: win(pct, intake: intake ?? t.kcal!.toDouble()), currentKcal: current, hideNumbers: hide);

    test('not enough data', () {
      final o = onTrack(targets: lose, trainingAge: TrainingAge.intermediate);
      expect(o.state, OnTrackState.notEnoughData);
      expect(o.words, 'Keep logging. We\'ll show how you\'re doing after about two weeks of entries and a few weigh-ins.');
      expect(o.plannedPctPerWeek, closeTo(-0.5, 0.01));
      expect(o.actualPctPerWeek, isNull);
    });
    test('losing: on track inside +-0.15, slower and faster outside', () {
      expect(at(lose, -0.5).state, OnTrackState.onTrack);
      expect(at(lose, -0.5).words, 'Right where you planned. Nothing to change.');
      expect(at(lose, -0.38).state, OnTrackState.onTrack);
      expect(at(lose, -0.62).state, OnTrackState.onTrack);
      expect(at(lose, -0.3).state, OnTrackState.slower);
      expect(at(lose, -0.3).words, startsWith('Your weight is changing more slowly than planned.'));
      expect(at(lose, -0.7).state, OnTrackState.faster);
      expect(at(lose, -0.7).words, contains('A bit more food'));
      expect(at(lose, 0.3).state, OnTrackState.slower);
      expect(at(lose, 0.3).words, startsWith('Your weight is moving up while the plan is to lose slowly.'));
      expect(at(lose, -0.3).actualPctPerWeek, closeTo(-0.3, 1e-9));
    });
    test('a new target is offered with one tap when it differs', () {
      final o = at(lose, -0.2, current: 2620);
      expect(o.suggestedKcal, 2520);
      expect(o.words, 'Your weight is changing more slowly than planned. Your new suggested target is 2,520 (was 2,620).');
      expect(at(lose, -0.2, current: 2540).suggestedKcal, isNull); // 20 apart: not worth a change
      expect(at(lose, -0.2, current: 2540).words, 'Your weight is changing more slowly than planned. The estimate keeps adjusting as you log.');
      final hidden = at(lose, -0.2, current: 2620, hide: true);
      expect(hidden.suggestedKcal, 2520);
      expect(RegExp(r'\d').hasMatch(hidden.words), false);
      expect(at(lose, -0.5, current: 2620).suggestedKcal, isNull); // on plan: nothing to change
    });
    test('gaining and keeping', () {
      final gain = targetsFor(man(), MealGoal.gain); // +0.25
      expect(at(gain, 0.25).state, OnTrackState.onTrack);
      expect(at(gain, 0.05).state, OnTrackState.slower);
      expect(at(gain, -0.3).words, startsWith('Your weight is moving down while the plan is to gain slowly.'));
      expect(at(gain, 0.5).state, OnTrackState.faster);
      expect(at(gain, 0.5).words, contains('A bit less food'));
      // an advanced gain has the narrower band
      final adv = targetsFor(man(ta: TrainingAge.advanced), MealGoal.gain); // +0.15
      expect(at(adv, 0.27, ta: TrainingAge.advanced).state, OnTrackState.faster);
      expect(at(gain, 0.37).state, OnTrackState.onTrack);
      expect(onTrackBand(MealGoal.lose, TrainingAge.advanced), 0.15);
      final keep = targetsFor(man(), MealGoal.keep);
      expect(at(keep, 0.05).state, OnTrackState.onTrack);
      expect(at(keep, 0.2).state, OnTrackState.edgingUp);
      expect(at(keep, -0.2).state, OnTrackState.edgingDown);
    });
    test('a target held by the floor is judged against its own slower rate', () {
      final t = targetsFor(man(activity: LifeActivity.sedentary, training: 0), MealGoal.lose); // plan about -0.4
      expect(t.limit, TargetLimit.floor);
      expect(at(t, t.plannedPctPerWeek).state, OnTrackState.onTrack);
      expect(at(t, -0.6).state, OnTrackState.faster);
    });
    test('logs and weight disagree', () {
      final under = at(lose, -0.5, intake: 1900);
      expect(under.state, OnTrackState.logsDisagree);
      expect(under.words, 'Your weight is on plan even though logged food is below target. Some foods may not be logged; that\'s fine, the estimate adjusts.');
      final over = at(lose, -0.5, intake: 3100);
      expect(over.state, OnTrackState.logsDisagree);
      expect(over.words, contains('above target'));
      expect(at(lose, -0.5, intake: 2300).state, OnTrackState.onTrack); // under 15 % off
    });
    test('careful mode: nothing is judged', () {
      final t = targetsFor(man(sex: 'f', pregnancy: 'pregnant', trimester: 2), MealGoal.keep);
      final o = onTrack(targets: t, trainingAge: TrainingAge.intermediate, window: win(0.6));
      expect(o.state, OnTrackState.notShown);
      expect(o.words, '');
      expect(onTrack(targets: targetsFor(const NutritionInputs(), MealGoal.keep), trainingAge: TrainingAge.intermediate).state, OnTrackState.notShown);
    });
    test('the words never judge, alarm or make a health claim', () {
      final texts = <String>[estimateFooter, adaptiveHelp, lifeActivityNote, ...lifeActivityLabel.values, ...lifeActivityHelp.values, ...mealGoalLabel.values];
      final people = [man(), man(sex: null), man(activity: LifeActivity.sedentary, training: 0), man(kg: 55), man(kg: 150, cm: 190, ta: TrainingAge.beginner), man(sex: 'f', pregnancy: 'pregnant', trimester: 3), man(sex: 'f', pregnancy: 'postpartum', breastfeeding: true), man(age: 16), man(age: 10)];
      for (final i in people) {
        for (final g in MealGoal.values) {
          for (final rate in [null, 0.1, 1.0]) {
            final t = targetsFor(i, g, ratePct: rate);
            texts.addAll(t.notes);
            for (final pct in [-1.2, -0.5, -0.3, 0.0, 0.2, 0.6]) {
              for (final intake in [1500.0, 2500.0, 3600.0]) {
                for (final hide in [false, true]) {
                  texts.add(onTrack(targets: t, trainingAge: i.trainingAge, window: win(pct, intake: intake), currentKcal: 2000, hideNumbers: hide).words);
                }
              }
            }
            texts.add(onTrack(targets: t, trainingAge: i.trainingAge).words);
          }
        }
      }
      final (fi, fw) = steady(30, 900, 0.05);
      texts.add(adaptiveMaintenance(fi, fw, today: dayN(30), formulaKcal: 2400, restingKcal: 1800)!.words);
      const banned = ['!', 'bad', 'cheat', 'fail', 'over budget', 'warning', 'danger', 'healthy', 'unhealthy', 'overweight', 'underweight', 'obese', 'too much', 'too little', 'too fat', 'too thin', 'must', 'guilt', 'blew', 'will lose', 'will weigh', 'by the', 'weeks to'];
      final seen = texts.toSet()..remove('');
      expect(seen.length, greaterThan(20));
      for (final s in seen) {
        final low = s.toLowerCase();
        for (final b in banned) {
          expect(RegExp(b == '!' ? '!' : '\\b${RegExp.escape(b)}').hasMatch(low), false, reason: '"$b" in: $s');
        }
      }
      // the one-time disclaimer names conditions, and says what the numbers are not for
      expect(mealDisclaimer, contains('not for dosing'));
      expect(mealDisclaimer, contains('isn\'t medical advice'));
    });
  });
}

/// Simulator tolerances (kcal), set from 40 seeds: the worst single run, and the mean over the runs.
const simTolerance = 250.0;
const simMeanTolerance = 100.0;
