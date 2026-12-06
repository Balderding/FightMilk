import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/ai/meal_tools.dart';
import 'package:workout/ai/tools.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/meals/entry.dart';
import 'package:workout/meals/food.dart';
import 'package:workout/meals/nutrition.dart';
import 'package:workout/meals/ui/food_today_card.dart';
import 'package:workout/meals/ui/meal_day_screen.dart';
import 'package:workout/meals/ui/meal_gauge.dart';
import 'package:workout/meals/ui/meal_setup_screen.dart';
import 'package:workout/meals/ui/meal_ui.dart' show bindMealApp, entryOf, loadFoodList;
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/settings_screen.dart';
import 'package:workout/ui/theme.dart';

/// Meal Plan M3 fixes (fix-targets): one target computation for Settings, the AI and the Meal
/// Plan screen (careful answers kept); stored targets through today's safety rules; under 13 not
/// offered; Settings opens the setup; rate pills from the allowed range; the setup with no profile
/// and with hidden numbers; one own-food helper.
void main() {
  sqfliteFfiInit();
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (c) async => null);
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  final foods = FoodList.of([
    Food(id: '1', name: 'Chicken breast, roasted', alt: const ['chicken'], kcal100: 165, p100: 31, c100: 0, f100: 3.6, portions: const [Portion('typical portion', 120)], source: 'fndds', rank: 50),
    Food(id: '2', name: 'Rice, white, cooked', alt: const ['rice'], kcal100: 130, p100: 2.7, c100: 28, f100: 0.3, portions: const [Portion('1 cup', 158)], source: 'fndds', rank: 60),
  ]);
  loadFoodList = () async => foods;
  Profile prof({int? age = 35, double? kg = 80, double? cm = 180, String? sex = 'm', String? pregnancy, String experience = 'some'}) =>
      Profile(goal: Goal.both, days: 3, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg, age: age, sex: sex, heightCm: cm, bodyKg: kg, pregnancy: pregnancy, experience: experience);
  final today = dayKey(DateTime.now());

  /// An app with [p] (null = no profile yet) and the Meal Plan on; [target] stored a month ago.
  Future<AppState> app({Profile? p, bool noProfile = false, bool meals = true, bool hide = false, bool offered = true, MealTarget? target, String goal = 'keep', int rate = 0, DatabaseFactory? factory}) async {
    final dir = Directory.systemTemp.createTempSync('m3ft');
    final s = await AppState.forTest(await Repo.open('${dir.path}/t.db', factory: factory ?? databaseFactoryFfi), PackStore(dir.path), lib);
    s.sounds.muted = true;
    if (!noProfile) {
      await s.saveProfile(p ?? prof());
      await s.makeBuiltInPlan();
    }
    await s.saveSettings(s.settings.copyWith(mealsOn: meals, mealHide: hide, mealsOffered: offered, mealGoal: goal, mealRate: rate, bodyUnit: 'kg', lenUnit: 'cm'));
    if (target != null) await s.repo.meals.setTarget(target);
    await warmMealTools(s, foods: foods);
    return s;
  }

  MealTarget old({String goal = 'keep', Map<String, dynamic> extra = const {}}) => MealTarget(fromDay: addDays(today, -30), kcal: 2500, protein: 160, carbs: 280, fat: 80, goal: goal, extra: extra);

  group('1. one target computation', () {
    test('Settings and the AI keep the careful-mode answers of the newest target', () async {
      final s = await app(p: prof(sex: 'f', pregnancy: 'postpartum'), target: old(extra: {'breastfeeding': true, 'months': 3}));
      final ch = await saveMealGoal(s, activity: 'light');
      expect(ch.targets.extraKcal, 330, reason: 'breastfeeding 0-6 months adds its extra in Settings too');
      var t = await s.repo.meals.targetOn(today);
      expect(t!.fromDay, today);
      expect(t!.extra['breastfeeding'], isTrue);
      expect(t!.extra['months'], 3);
      // the AI's goal change reads the same inputs and keeps them as well
      await warmMealTools(s, foods: foods);
      final r = parseToolReply('DO: food goal keep', s);
      expect(r.errors, isEmpty);
      await s.runActions('keep', r.actions);
      t = await s.repo.meals.targetOn(today);
      expect(t!.extra['by'], 'ai');
      expect(t!.extra['breastfeeding'], isTrue);
      expect(t!.extra['months'], 3);
      expect(t!.kcal, ch.targets.kcal!.toDouble(), reason: 'the same numbers from Settings and the AI');
      await s.repo.close();
    });

    test('a refused lose: Settings and the AI both save keep and say so, in the same words', () async {
      final s = await app(p: prof(sex: 'f', kg: 52, cm: 175)); // BMI 17
      final ai = parseToolReply('DO: food goal lose', s).actions.single.says;
      final ch = await saveMealGoal(s, goal: MealGoal.lose);
      expect(ch.saved, MealGoal.keep);
      expect(ch.tellPerson, isTrue);
      expect(s.settings.mealGoal, 'keep');
      expect(s.settings.mealRate, 0);
      expect(ch.words(), contains("doesn't set goals in that range"));
      expect(ai, 'Meal Plan goal ${ch.words()}');
      expect((await s.repo.meals.targetOn(today))!.goal, 'keep');
      await s.repo.close();
    });

    test('targets not worked out: "target unchanged", no new row, from Settings and the AI', () async {
      final s = await app(p: prof(cm: null), target: old());
      final before = (await s.repo.meals.targets()).length;
      final ai = parseToolReply('DO: food goal gain', s).actions.single;
      expect(ai.says, contains('target unchanged until your height is in the Meal Plan setup'));
      expect(ai.mealTarget, isNull);
      final ch = await saveMealGoal(s, goal: MealGoal.gain);
      expect(ch.writesTarget, isFalse);
      expect(ch.words(), contains('target unchanged'));
      expect((await s.repo.meals.targets()).length, before);
      await s.repo.close();

      final none = await app(p: prof(cm: null));
      expect(parseToolReply('DO: food goal gain', none).actions.single.says, contains('no target until your height'));
      await none.repo.close();
    });

    test('the Meal Plan screen state uses the same inputs (careful answers included)', () async {
      final s = await app(p: prof(sex: 'f', pregnancy: 'postpartum'), target: old(extra: {'breastfeeding': true, 'months': 8}));
      final st = await loadPlanState(s);
      final (i, _) = await inputsNow(s);
      expect(i.breastfeeding, isTrue);
      expect(i.monthsSinceBirth, 8);
      expect(st.targets.kcal, targetsFor(i, MealGoal.keep).kcal);
      expect(st.targets.extraKcal, 400);
      await s.repo.close();
    });
  });

  group('2. stored targets through today\'s safety rules', () {
    test('under 18 now: no target anywhere; a lose target refused now is hidden; others stay', () async {
      final young = await app(p: prof(age: 16, kg: 70, cm: 175), target: old());
      final stored = await young.repo.meals.targetOn(today);
      expect(stored, isNotNull);
      expect(targetHiddenWhy(young, stored), TargetHidden.young);
      expect(effectiveTarget(young, stored), isNull);
      final book = effectiveBook(young, await young.repo.meals.targetBook());
      expect(book.on(today), isNull);
      expect(book.isEmpty, isTrue);
      final a = await foodLookUp(young, FoodQuery(FoodLook.target, today));
      expect(a.text, contains('No calorie targets'));
      expect(a.text, isNot(contains('2,500')));
      await young.repo.close();

      final thin = await app(p: prof(sex: 'f', kg: 52, cm: 175), target: old(goal: 'lose'));
      final t = await thin.repo.meals.targetOn(today);
      expect(targetHiddenWhy(thin, t), TargetHidden.loseRefused);
      expect(effectiveBook(thin, await thin.repo.meals.targetBook()).on(today), isNull);
      expect((await foodLookUp(thin, FoodQuery(FoodLook.target, today))).text, contains('Update your goal'));
      await thin.repo.close();

      final careful = await app(p: prof(sex: 'f', pregnancy: 'pregnant'), target: old(goal: 'lose'));
      expect(targetHiddenWhy(careful, await careful.repo.meals.targetOn(today)), TargetHidden.loseRefused);
      await careful.repo.close();

      final fine = await app(target: old(goal: 'lose'));
      final f = await fine.repo.meals.targetOn(today);
      expect(effectiveTarget(fine, f), same(f));
      expect(effectiveBook(fine, await fine.repo.meals.targetBook()).on(today)!.kcal, 2500);
      await fine.repo.close();

      final keep = await app(p: prof(sex: 'f', kg: 52, cm: 175), target: old());
      expect(effectiveTarget(keep, await keep.repo.meals.targetOn(today)), isNotNull, reason: 'a keep target stays at a low BMI');
      await keep.repo.close();
    });
  });

  group('screens', () {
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

    Future<AppState> appT(WidgetTester t, {Profile? p, bool noProfile = false, bool meals = true, bool hide = false, bool offered = true, MealTarget? target, String goal = 'keep', int rate = 0, bool workout = false}) async {
      late AppState s;
      await t.runAsync(() async {
        s = await app(p: p, noProfile: noProfile, meals: meals, hide: hide, offered: offered, target: target, goal: goal, rate: rate, factory: databaseFactoryFfiNoIsolate);
        if (workout) {
          await s.startWorkout();
          final it = s.session!.day.items.first;
          await s.repo.logSet(s.session!.id, it.exerciseId, 60, 8, slot: liftKey(it));
          await s.finishWorkout();
        }
      });
      bindMealApp(s);
      return s;
    }

    Widget host(Widget child, {bool list = false}) => MaterialApp(theme: buildTheme(), home: list ? Scaffold(body: ListView(children: [child])) : child);

    Widget settings(AppState s) => MaterialApp(theme: buildTheme(), home: Scaffold(body: ListenableBuilder(listenable: s, builder: (c, _) => ListView(children: [MealsCard(s: s)]))));

    Future<void> close(WidgetTester t, AppState s) async {
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
      await t.runAsync(() => s.repo.close());
    }

    Finder down() => find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;

    testWidgets('1. Settings "Daily target" is the Meal Plan screen\'s (careful answers included)', (t) async {
      phone(t);
      final s = await appT(t, p: prof(sex: 'f', pregnancy: 'postpartum'), target: old(extra: {'breastfeeding': true, 'months': 3}));
      late MealPlanState st;
      await t.runAsync(() async => st = await loadPlanState(s));
      await t.pumpWidget(settings(s));
      await settle(t);
      expect(find.textContaining('Daily target: ${fmtKcal(st.targets.kcal!)} kcal'), findsOneWidget);
      await close(t, s);
    });

    testWidgets('1. a refused lose tapped in Settings saves keep and says so', (t) async {
      phone(t);
      final s = await appT(t, p: prof(sex: 'f', kg: 52, cm: 175));
      await t.pumpWidget(settings(s));
      await settle(t);
      await t.tap(find.text('Lose weight'));
      await settle(t);
      expect(s.settings.mealGoal, 'keep');
      expect(find.textContaining("doesn't set goals in that range"), findsWidgets);
      await close(t, s);
    });

    testWidgets('2. Today card and day screen: a refused lose target is not shown, with the update note', (t) async {
      phone(t);
      final s = await appT(t, p: prof(sex: 'f', kg: 52, cm: 175), target: old(goal: 'lose'));
      await t.pumpWidget(host(FoodTodayCard(s: s), list: true));
      await settle(t);
      expect(find.byKey(const Key('updateGoalNote')), findsOneWidget);
      expect(find.textContaining('2,500'), findsNothing);
      await t.pumpWidget(host(MealDayScreen(s: s, day: today)));
      await settle(t);
      expect(find.byKey(const Key('updateGoalNote')), findsOneWidget);
      expect(find.textContaining('2,500'), findsNothing);
      await close(t, s);
    });

    testWidgets('2. under 18 now: the Today card shows no target', (t) async {
      phone(t);
      final s = await appT(t, p: prof(age: 16, kg: 70, cm: 175), target: old());
      await t.pumpWidget(host(FoodTodayCard(s: s), list: true));
      await settle(t);
      expect(find.text('Food today'), findsOneWidget);
      expect(find.textContaining('2,500'), findsNothing);
      expect(find.byKey(const Key('updateGoalNote')), findsNothing);
      await close(t, s);
    });

    testWidgets('3. under 13: no offer card, and the Settings switch is off with the reason', (t) async {
      phone(t);
      final s = await appT(t, p: prof(age: 12, kg: 40, cm: 150), meals: false, offered: false, workout: true);
      await t.pumpWidget(host(FoodTodayCard(s: s), list: true));
      await settle(t);
      expect(find.byKey(const Key('mealOfferCard')), findsNothing);
      await t.pumpWidget(settings(s));
      await settle(t);
      expect(t.widget<SwitchListTile>(find.byKey(const Key('mealsOnSwitch'))).onChanged, isNull);
      expect(find.text(mealTooYoungWords), findsOneWidget);
      await close(t, s);

      // 13 and up with workouts: the card still comes
      final teen = await appT(t, p: prof(age: 15, kg: 55, cm: 165), meals: false, offered: false, workout: true);
      await t.pumpWidget(host(FoodTodayCard(s: teen), list: true));
      await settle(t);
      expect(find.byKey(const Key('mealOfferCard')), findsOneWidget);
      await close(t, teen);
    });

    testWidgets('4. Settings: "Goal and targets" opens the setup; the switch opens it the first time only', (t) async {
      phone(t);
      final s = await appT(t, target: old());
      await t.pumpWidget(settings(s));
      await settle(t);
      await t.tap(find.byKey(const Key('mealSetupRow')));
      await settle(t);
      expect(find.byType(MealSetupScreen), findsOneWidget);
      await close(t, s);

      final fresh = await appT(t, meals: false);
      await t.pumpWidget(settings(fresh));
      await settle(t);
      await t.tap(find.byKey(const Key('mealsOnSwitch')));
      await settle(t);
      expect(fresh.settings.mealsOn, isTrue);
      expect(find.byType(MealSetupScreen), findsOneWidget, reason: 'no target yet: the setup opens');
      await close(t, fresh);

      final again = await appT(t, meals: false, target: old());
      await t.pumpWidget(settings(again));
      await settle(t);
      await t.tap(find.byKey(const Key('mealsOnSwitch')));
      await settle(t);
      expect(again.settings.mealsOn, isTrue);
      expect(find.byType(MealSetupScreen), findsNothing, reason: 'a target is there: no setup');
      await close(t, again);
    });

    testWidgets('5. rate pills come from the allowed range and always hold the saved rate', (t) async {
      phone(t);
      // intermediate gain: 0.15-0.35 %, saved 0.3 % (not one of min / usual / max)
      final s = await appT(t, goal: 'gain', rate: 30);
      await t.pumpWidget(settings(s));
      await settle(t);
      final pills = find.byKey(const Key('mealRatePills'));
      expect(find.descendant(of: pills, matching: find.byType(ListTile)), findsNWidgets(4));
      final picked = t.widgetList<ListTile>(find.descendant(of: pills, matching: find.byType(ListTile))).where((l) => l.selected).toList();
      expect(picked, hasLength(1));
      expect((picked.single.title as Text).data, startsWith('0.3 %'));
      for (final l in t.widgetList<ListTile>(find.descendant(of: pills, matching: find.byType(ListTile)))) {
        final pct = double.parse((l.title as Text).data!.split(' ').first);
        expect(pct >= 0.15 && pct <= 0.35, isTrue, reason: 'inside the allowed range: $pct');
      }
      await close(t, s);

      // lose: 0.25, 0.5, 0.75, 1 % (Settings writes 1 % as "1.0 %")
      final lose = await appT(t, goal: 'lose', rate: 75);
      await t.pumpWidget(settings(lose));
      await settle(t);
      final lp = find.descendant(of: find.byKey(const Key('mealRatePills')), matching: find.byType(ListTile));
      expect([for (final l in t.widgetList<ListTile>(lp)) (l.title as Text).data!.split(' ').first], ['0.25', '0.5', '0.75', '1.0']);
      await close(t, lose);
    });

    testWidgets('6. setup with no profile yet: the typed body data is kept with the target and read back', (t) async {
      phone(t);
      final s = await appT(t, noProfile: true, meals: false);
      expect(s.profile, isNull);
      await t.pumpWidget(host(MealSetupScreen(s: s)));
      await settle(t);
      await t.enterText(find.byKey(const Key('setupWeight')), '80');
      await t.enterText(find.byKey(const Key('setupHeight')), '180');
      await t.enterText(find.byKey(const Key('setupAge')), '35');
      await t.pump();
      await t.scrollUntilVisible(find.byKey(const Key('setupSave')), 300, scrollable: down());
      await t.tap(find.byKey(const Key('setupSave')));
      await settle(t);
      late MealTarget? tg;
      late NutritionInputs i;
      await t.runAsync(() async {
        tg = await s.repo.meals.targetOn(today);
        i = (await inputsNow(s)).$1;
      });
      expect(tg, isNotNull);
      expect(tg!.extra['cm'], 180);
      expect(tg!.extra['age'], 35);
      expect(tg!.extra['kg'], 80);
      expect(i.heightCm, 180);
      expect(i.age, 35);
      expect(i.kg, 80);
      expect(s.profile, isNull, reason: 'no workout profile is made from the meal setup');
      await close(t, s);
    });

    testWidgets('7. setup with hidden numbers: the rate line has no "kg a week"', (t) async {
      phone(t);
      final s = await appT(t, hide: true, goal: 'lose');
      await t.pumpWidget(host(MealSetupScreen(s: s)));
      await settle(t);
      await t.scrollUntilVisible(find.byKey(const Key('setupRateWords')), 300, scrollable: down());
      final w = t.widget<Text>(find.byKey(const Key('setupRateWords'))).data!;
      expect(w, isNot(contains('kg')));
      expect(w, contains('%'));
      await close(t, s);

      final shown = await appT(t, goal: 'lose');
      await t.pumpWidget(host(MealSetupScreen(s: shown)));
      await settle(t);
      await t.scrollUntilVisible(find.byKey(const Key('setupRateWords')), 300, scrollable: down());
      expect(t.widget<Text>(find.byKey(const Key('setupRateWords'))).data, contains('kg a week'));
      await close(t, shown);
    });
  });

  group('8. one own-food helper', () {
    test('own food: fiber kept, no staple rank, the entry id; the list food first unless the name matches', () {
      final mine = MyFood(id: 'c1', name: 'Chicken curry', kcal100: 150, p100: 12, c100: 8, f100: 7, fiber100: 2, portions: const [FoodPortion('1 bowl', 300)]);
      final f = foodOfMine(mine);
      expect(f.source, 'custom');
      expect(f.rank, 0);
      expect(f.fiber100, 2);
      expect(f.fiberFor(300), closeTo(6, 1e-9));
      expect(entryFoodId(f), 'c1');
      expect(entryFoodId(foods.byId('1')!), 'b:1');
      expect(entryOf(f, day: today, slot: 'lunch', grams: 300).fiber, closeTo(6, 1e-9));
      expect(entryOf(foods.byId('1')!, day: today, slot: 'lunch', grams: 100).fiber, isNull);

      final list = foods.withCustom([f, foodOfMine(MyFood(id: 'c2', name: 'Rice', kcal100: 120))]);
      expect(list.search('chicken').first.id, '1', reason: '"chicken" still finds the list food first');
      expect(list.search('chicken curry').first.id, 'c1');
      expect(list.search('rice').first.id, 'c2', reason: 'an own food called just "Rice" wins');
      expect(list.search('', limit: 1).single.source, 'custom', reason: 'own foods lead the empty-query list');
    });

    test('the AI logs an own food with its fiber', () async {
      final s = await app();
      await s.repo.meals.saveFood(MyFood(id: s.repo.meals.newFoodId(), name: 'Bran mix', kcal100: 300, p100: 10, c100: 50, f100: 5, fiber100: 20));
      await warmMealTools(s, foods: foods);
      final r = parseToolReply('DO: food log breakfast 50g bran mix', s);
      expect(r.errors, isEmpty);
      await s.runActions('bran', r.actions);
      final e = (await s.repo.meals.day(today)).single;
      expect(e.fiber, closeTo(10, 1e-9));
      expect(e.foodId, isNot(startsWith('b:')));
      await s.repo.close();
    });
  });
}
