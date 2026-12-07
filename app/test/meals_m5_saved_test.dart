import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/meals/entry.dart';
import 'package:workout/meals/food.dart';
import 'package:workout/meals/meal_repo.dart';
import 'package:workout/meals/ui/meal_add_screen.dart';
import 'package:workout/meals/ui/meal_ui.dart';
import 'package:workout/meals/ui/recipe_screen.dart';
import 'package:workout/meals/ui/saved_meal_sheet.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/theme.dart';

/// Meal Plan M5 "saved": the saved meal sheet (amounts, ½-2x, rename, which meal), My foods
/// (edit, hide with Undo), recipes (ingredients + cooked weight + portions, src 'recipe'), and the
/// Recent taps that must never throw.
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
  final man = Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg, age: 35, bodyKg: 80, heightCm: 180, sex: 'm');
  final today = dayKey(DateTime.now());

  Future<Repo> fresh(String tag) async => Repo.open('${Directory.systemTemp.createTempSync(tag).path}/r.db', factory: databaseFactoryFfi);

  group('repo', () {
    test('a recipe: per 100 g from the ingredients and the cooked weight, one portion = cooked / serves, kept in the food\'s json', () async {
      final r = await fresh('m5r1');
      final m = r.meals;
      final rec = Recipe(items: const [
        SavedItem(foodId: 'b:2', name: 'Rice', grams: 300, kcal: 390, p: 8, c: 84, f: 1),
        SavedItem(foodId: 'b:1', name: 'Chicken', grams: 400, kcal: 660, p: 124, f: 14),
        SavedItem(name: 'Oil', kcal: 90, f: 10),
      ], cookedGrams: 1000, serves: 4);
      expect(rec.problem, isNull);
      expect(rec.rawGrams, 700);
      expect(rec.portionGrams, 250);
      final f = await m.saveRecipe('  Chicken rice  ', rec);
      final back = (await m.myFood(f.id))!;
      expect(back.src, 'recipe');
      expect(back.name, 'Chicken rice');
      expect(back.kcal100, closeTo(114, 1e-9));
      expect(back.p100, closeTo(13.2, 1e-9));
      expect(back.portions.single.name, '1 portion');
      expect(back.portions.single.grams, 250);
      final again = Recipe.of(back)!;
      expect(again.items, hasLength(3));
      expect(again.cookedGrams, 1000);
      expect(again.serves, 4);
      // a portion logs as a quarter of the dish
      final e = back.entry(today, 'dinner', 250, portion: '1 portion', qty: 1);
      expect(e.kcal, closeTo(285, 1e-9));
      // the food list knows it as one of my recipes; search finds it as an own food
      final food = foodOfMine(back);
      expect(food.source, 'recipe');
      expect(food.isMine, isTrue);
      expect(entryFoodId(food), f.id);
      expect(foods.withCustom([food]).search('chicken rice').first.id, f.id);
      expect(foods.withCustom([food]).search('').first.id, f.id, reason: 'with no words typed, own foods (recipes too) lead');
      // a plain food is no recipe
      expect(Recipe.of(MyFood(id: 'x', name: 'Bread', kcal100: 250)), isNull);
      expect(Recipe.of(MyFood(id: 'y', src: 'recipe', name: 'Damaged', kcal100: 250, extra: const {'items': 5})), isNull, reason: 'a damaged recipe part logs as a plain food');
      await r.close();
    });

    test('a recipe that 100 g cannot hold, no ingredient or no name is refused', () async {
      final r = await fresh('m5r2');
      final rec = Recipe(items: const [SavedItem(name: 'Butter', grams: 250, kcal: 1800, f: 200)], cookedGrams: 100);
      expect(rec.problem, contains('cooked weight'));
      expect(() => r.meals.saveRecipe('Butter', rec), throwsArgumentError);
      expect(Recipe(items: const [], cookedGrams: 100).problem, contains('ingredient'));
      expect(Recipe(items: const [SavedItem(name: 'A', kcal: 10)], cookedGrams: 100, serves: 0).problem, contains('Portions'));
      expect(() => r.meals.saveRecipe(' ', Recipe(items: const [SavedItem(name: 'A', kcal: 10)], cookedGrams: 100)), throwsArgumentError);
      expect(await r.meals.myFoods(hidden: true), isEmpty);
      await r.close();
    });

    test('saved meals: log ½ or 2x or edited items; rename keeps the items and hands back the old one', () async {
      final r = await fresh('m5r3');
      final m = r.meals;
      final meal = await m.saveMeal('Usual breakfast', const [
        SavedItem(foodId: 'b:3', name: 'Oats', grams: 80, portion: '1 cup', qty: 1, kcal: 300, p: 10, c: 54, f: 6, fiber: 8),
        SavedItem(name: 'Coffee', kcal: 20),
      ]);
      final half = await m.logSaved(meal, today, 'breakfast', scale: .5);
      expect([for (final e in half) e.kcal], [150, 10]);
      expect(half.first.grams, 40);
      expect(half.first.qty, .5);
      expect(half.first.fiber, 4);
      expect(half.map((e) => e.batch).toSet(), hasLength(1));
      final twice = await m.logSaved(meal, today, 'dinner', scale: 2);
      expect([for (final e in twice) e.kcal], [600, 40]);
      final mine = await m.logSaved(meal, today, 'snack', items: [scaleSavedItem(meal.items.first, 1.5)]);
      expect(mine.single.grams, 120);
      expect(mine.single.kcal, 450);
      expect(() => m.logSaved(meal, today, 'snack', scale: 0), throwsArgumentError);
      await expectLater(m.logSaved(meal, today, 'snack', scale: 100), throwsArgumentError, reason: '30,000 kcal is past the limit');
      expect(await m.day(today), hasLength(5), reason: 'a refused log adds nothing');
      final before = await m.renameSavedMeal(meal.id, '  Oats and coffee ');
      expect(before!.name, 'Usual breakfast');
      final now = (await m.savedMeals()).single;
      expect(now.name, 'Oats and coffee');
      expect(now.items, hasLength(2));
      expect(now.created.millisecondsSinceEpoch, meal.created.millisecondsSinceEpoch);
      await expectLater(m.renameSavedMeal(meal.id, ''), throwsArgumentError);
      expect(await m.renameSavedMeal('nope', 'x'), isNull);
      await m.restoreSavedMeal(before);
      expect((await m.savedMeals()).single.name, 'Usual breakfast');
      await r.close();
    });
  });

  // ---- screens ----

  Future<AppState> make(WidgetTester t, {bool hide = false}) async {
    final dir = Directory.systemTemp.createTempSync('m5s');
    late AppState s;
    await t.runAsync(() async {
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(man);
      await s.makeBuiltInPlan();
      await s.saveSettings(s.settings.copyWith(mealsOn: true, mealHide: hide, mealsOffered: true));
    });
    bindMealApp(s);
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

  Widget host(Widget child) => MaterialApp(theme: buildTheme(), home: child);

  Finder down() => find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;

  Future<void> reach(WidgetTester t, String key) => t.scrollUntilVisible(find.byKey(Key(key)), 200, scrollable: down());

  Future<List<MealEntry>> logged(WidgetTester t, AppState s, String day) async {
    late List<MealEntry> l;
    await t.runAsync(() async => l = await s.repo.meals.day(day));
    return l;
  }

  Future<void> clear(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 3);
  }

  Future<SavedMeal> breakfast(WidgetTester t, AppState s) async {
    late SavedMeal m;
    await t.runAsync(() async => m = await s.repo.meals.saveMeal('Usual breakfast', const [
          SavedItem(foodId: 'b:3', name: 'Oats', grams: 80, kcal: 300, p: 10, c: 54, f: 6),
          SavedItem(name: 'Coffee', kcal: 20),
        ]));
    s.foodChanged();
    return m;
  }

  /// A page with one button that opens the saved meal sheet the way the home's long-press does.
  Widget opener(AppState s, SavedMeal m, {String? slot}) => Scaffold(
        body: Builder(builder: (c) => Center(child: TextButton(onPressed: () => openSavedMealSheet(c, s, m, day: today, slot: slot), child: const Text('open')))),
      );

  group('saved meal sheet', () {
    testWidgets('2x into dinner logs every item doubled in one batch; Undo takes it all back', (t) async {
      phone(t);
      final s = await make(t);
      final m = await breakfast(t, s);
      await t.pumpWidget(host(opener(s, m, slot: 'breakfast')));
      await t.tap(find.text('open'));
      await settle(t);
      expect(find.text('Oats'), findsOneWidget);
      expect(find.text('Coffee'), findsOneWidget);
      await t.tap(find.byKey(const Key('savedScale_2x')));
      await t.pump();
      expect(t.widget<TextField>(find.byKey(const Key('savedAmount_0'))).controller!.text, '160');
      expect(t.widget<TextField>(find.byKey(const Key('savedAmount_1'))).controller!.text, '2');
      await t.tap(find.byKey(const Key('savedSlot_dinner')));
      await t.pump();
      expect(find.text('Add to dinner'), findsOneWidget);
      await t.tap(find.byKey(const Key('savedMealAdd')));
      await settle(t);
      final l = await logged(t, s, today);
      expect([for (final e in l) e.slot], ['dinner', 'dinner']);
      expect([for (final e in l) e.kcal], [600, 40]);
      expect(l.first.grams, 160);
      expect(find.text('Added Usual breakfast to dinner'), findsOneWidget);
      await t.tap(find.text('Undo'));
      await settle(t);
      expect(await logged(t, s, today), isEmpty);
      await clear(t);
    });

    testWidgets('an amount typed by hand; 0 leaves an item out; a new name is saved', (t) async {
      phone(t);
      final s = await make(t);
      final m = await breakfast(t, s);
      await t.pumpWidget(host(opener(s, m, slot: 'lunch')));
      await t.tap(find.text('open'));
      await settle(t);
      await t.enterText(find.byKey(const Key('savedName')), 'Oats, quick');
      await t.pump();
      await t.tap(find.byKey(const Key('savedRename')));
      await settle(t);
      expect(find.text('Name saved.'), findsOneWidget);
      await t.enterText(find.byKey(const Key('savedAmount_0')), '120');
      await t.enterText(find.byKey(const Key('savedAmount_1')), '0');
      await t.pump();
      await t.tap(find.byKey(const Key('savedMealAdd')));
      await settle(t);
      final l = await logged(t, s, today);
      expect(l.single.name, 'Oats');
      expect(l.single.grams, 120);
      expect(l.single.kcal, 450);
      expect(l.single.slot, 'lunch');
      late List<SavedMeal> saved;
      await t.runAsync(() async => saved = await s.repo.meals.savedMeals());
      expect(saved.single.name, 'Oats, quick');
      expect(saved.single.items, hasLength(2), reason: 'the saved meal itself keeps every item');
      await clear(t);
    });

    testWidgets('every amount 0 or not a number: a plain-words problem, nothing logged', (t) async {
      phone(t);
      final s = await make(t);
      final m = await breakfast(t, s);
      await t.pumpWidget(host(opener(s, m)));
      await t.tap(find.text('open'));
      await settle(t);
      await t.enterText(find.byKey(const Key('savedAmount_0')), '0');
      await t.enterText(find.byKey(const Key('savedAmount_1')), '0');
      await t.pump();
      await t.tap(find.byKey(const Key('savedMealAdd')));
      await settle(t);
      expect(find.textContaining('nothing to add'), findsOneWidget);
      await t.enterText(find.byKey(const Key('savedAmount_0')), 'lots');
      await t.pump();
      await t.tap(find.byKey(const Key('savedMealAdd')));
      await settle(t);
      expect(find.textContaining('should be a number'), findsOneWidget);
      expect(await logged(t, s, today), isEmpty);
      await clear(t);
    });

    testWidgets('Recent & saved: a tap on a usual meal opens the sheet, its + logs it as saved', (t) async {
      phone(t);
      final s = await make(t);
      await breakfast(t, s);
      await t.pumpWidget(host(MealAddScreen(s: s, day: today, slot: 'breakfast', tab: 1)));
      await settle(t);
      await t.tap(find.text('Usual breakfast'));
      await settle(t);
      expect(find.byKey(const Key('savedMealAdd')), findsOneWidget);
      await t.tapAt(const Offset(10, 10)); // close the sheet
      await settle(t);
      await t.tap(find.byTooltip('Add Usual breakfast as saved'));
      await settle(t);
      expect((await logged(t, s, today)).map((e) => e.source).toSet(), {'saved'});
      await clear(t);
    });
  });

  group('My foods', () {
    testWidgets('Hide takes a food off the lists (never deleted) and Undo brings it back; Edit changes it', (t) async {
      phone(t);
      final s = await make(t);
      late MyFood bread;
      await t.runAsync(() async => bread = await s.repo.meals.saveFood(MyFood(id: s.repo.meals.newFoodId(), name: 'My bread', kcal100: 250, p100: 9, c100: 48, f100: 3, portions: const [FoodPortion('1 slice', 40)])));
      s.foodChanged();
      await t.pumpWidget(host(MealAddScreen(s: s, day: today, tab: 1)));
      await settle(t);
      expect(find.text('My bread'), findsOneWidget);
      expect(find.text('My food · 250 kcal per 100 g'), findsOneWidget);
      await t.tap(find.byTooltip('More for My bread'));
      await settle(t);
      await t.tap(find.text('Hide'));
      await settle(t, 20); // the hide, the reload and the list rebuild all wait on the database
      expect(find.text('My bread'), findsNothing);
      late List<MyFood> all;
      await t.runAsync(() async => all = await s.repo.meals.myFoods(hidden: true));
      expect(all.single.hidden, isTrue, reason: 'hidden, never deleted');
      await t.tap(find.text('Undo'));
      await settle(t);
      expect(find.text('My bread'), findsOneWidget);
      // edit
      await t.tap(find.byTooltip('More for My bread'));
      await settle(t);
      await t.tap(find.text('Edit'));
      await settle(t);
      await t.enterText(find.byKey(const Key('myFoodName')), 'Rye bread');
      await t.enterText(find.byKey(const Key('myFoodKcal')), '230');
      await t.tap(find.byKey(const Key('myFoodSave')));
      await settle(t);
      late MyFood now;
      await t.runAsync(() async => now = (await s.repo.meals.myFood(bread.id))!);
      expect(now.name, 'Rye bread');
      expect(now.kcal100, 230);
      expect(now.portions.single.grams, 40);
      expect(now.created.millisecondsSinceEpoch, bread.created.millisecondsSinceEpoch);
      expect(find.text('Rye bread'), findsOneWidget);
      // numbers a food cannot hold are refused in plain words
      await t.tap(find.byTooltip('More for Rye bread'));
      await settle(t);
      await t.tap(find.text('Edit'));
      await settle(t);
      await t.enterText(find.byKey(const Key('myFoodKcal')), '2000');
      await t.tap(find.byKey(const Key('myFoodSave')));
      await settle(t);
      expect(find.textContaining('up to 900'), findsOneWidget);
      await clear(t);
    });

    testWidgets('hidden numbers: My foods shows no calories', (t) async {
      phone(t);
      final s = await make(t, hide: true);
      await t.runAsync(() => s.repo.meals.saveFood(MyFood(id: s.repo.meals.newFoodId(), name: 'My bread', kcal100: 250)));
      s.foodChanged();
      await t.pumpWidget(host(MealAddScreen(s: s, day: today, tab: 1)));
      await settle(t);
      expect(find.text('My bread'), findsOneWidget);
      expect(find.textContaining('kcal'), findsNothing);
      await clear(t);
    });
  });

  group('recipes', () {
    testWidgets('build one from a searched and a typed ingredient, cooked weight and portions; Save and add logs one portion', (t) async {
      phone(t);
      final s = await make(t);
      // opened over a page, as the app does (Save pops back to it)
      await t.pumpWidget(host(Scaffold(body: Builder(builder: (c) => Center(child: TextButton(onPressed: () => openRecipe(c, s, day: today, slot: 'dinner'), child: const Text('recipe')))))));
      await t.tap(find.text('recipe'));
      await settle(t);
      await t.enterText(find.byKey(const Key('recipeName')), 'Chicken rice');
      await t.enterText(find.byKey(const Key('recipeSearch')), 'rice');
      await settle(t);
      await t.tap(find.text('Rice, white, cooked'));
      await t.pump();
      await t.enterText(find.byKey(const Key('recipePickedGrams')), '300');
      await t.tap(find.byKey(const Key('recipeAddPicked')));
      await t.pump();
      await t.tap(find.byKey(const Key('recipeTypeOne')));
      await t.pump();
      await t.enterText(find.byKey(const Key('recipeTypedName')), 'Olive oil');
      await t.enterText(find.byKey(const Key('recipeTypedKcal')), '90');
      await t.enterText(find.byKey(const Key('recipeTypedF')), '10');
      await reach(t, 'recipeAddTyped');
      await t.tap(find.byKey(const Key('recipeAddTyped')));
      await t.pump();
      expect(find.text('Olive oil'), findsOneWidget);
      await reach(t, 'recipeCooked');
      await t.enterText(find.byKey(const Key('recipeCooked')), '600');
      await reach(t, 'recipeServes');
      await t.enterText(find.byKey(const Key('recipeServes')), '2');
      await t.pump();
      expect(find.textContaining('1 portion: 300 g'), findsOneWidget);
      await reach(t, 'recipeSaveAdd');
      await t.tap(find.byKey(const Key('recipeSaveAdd')));
      await settle(t);
      late List<MyFood> mine;
      await t.runAsync(() async => mine = await s.repo.meals.myFoods());
      final f = mine.single;
      expect(f.src, 'recipe');
      expect(f.kcal100, closeTo((390 + 90) / 6, 1e-9));
      final r = Recipe.of(f)!;
      expect(r.items.map((x) => x.name), ['Rice, white, cooked', 'Olive oil']);
      expect(r.items.first.foodId, 'b:2');
      expect(r.serves, 2);
      final l = await logged(t, s, today);
      expect(l.single.foodId, f.id);
      expect(l.single.slot, 'dinner');
      expect(l.single.grams, 300);
      expect(l.single.kcal, closeTo(240, 1e-9));
      await clear(t);
    });

    testWidgets('a cooked weight too low for what went in is said in plain words, nothing saved', (t) async {
      phone(t);
      final s = await make(t);
      await t.pumpWidget(host(RecipeScreen(s: s)));
      await settle(t);
      await t.enterText(find.byKey(const Key('recipeName')), 'Butter pot');
      await t.tap(find.byKey(const Key('recipeTypeOne')));
      await t.pump();
      await t.enterText(find.byKey(const Key('recipeTypedName')), 'Butter');
      await t.enterText(find.byKey(const Key('recipeTypedGrams')), '250');
      await t.enterText(find.byKey(const Key('recipeTypedKcal')), '1800');
      await reach(t, 'recipeAddTyped');
      await t.tap(find.byKey(const Key('recipeAddTyped')));
      await t.pump();
      await reach(t, 'recipeCooked');
      await t.enterText(find.byKey(const Key('recipeCooked')), '100');
      await reach(t, 'recipeSave');
      await t.tap(find.byKey(const Key('recipeSave')));
      await settle(t);
      expect(find.textContaining('check the cooked weight'), findsOneWidget);
      late List<MyFood> mine;
      await t.runAsync(() async => mine = await s.repo.meals.myFoods(hidden: true));
      expect(mine, isEmpty);
      await clear(t);
    });

    testWidgets('a saved recipe opens again from My foods with its ingredients, and its portion sheet offers "1 portion"', (t) async {
      phone(t);
      final s = await make(t);
      await t.runAsync(() => s.repo.meals.saveRecipe('Chilli', Recipe(items: const [SavedItem(name: 'Beef', grams: 500, kcal: 1250, p: 100, f: 90)], cookedGrams: 1000, serves: 4)));
      s.foodChanged();
      await t.pumpWidget(host(MealAddScreen(s: s, day: today, slot: 'lunch', tab: 1)));
      await settle(t);
      expect(find.text('Recipe · 4 portions · 313 kcal a portion'), findsOneWidget);
      await t.tap(find.text('Chilli'));
      await settle(t);
      expect(find.text('One of my recipes'), findsOneWidget);
      expect(find.text('1 portion (250 g)'), findsOneWidget);
      await t.tap(find.byKey(const Key('portionAdd')));
      await settle(t);
      expect((await logged(t, s, today)).single.kcal, closeTo(312.5, 1e-9));
      await t.tap(find.byTooltip('More for Chilli'));
      await settle(t);
      await t.tap(find.text('Change the recipe'));
      await settle(t);
      expect(find.text('Change recipe'), findsOneWidget);
      expect(find.text('Beef'), findsOneWidget);
      expect(t.widget<TextField>(find.byKey(const Key('recipeCooked'))).controller!.text, '1000');
      await clear(t);
    });
  });

  group('Recent taps', () {
    testWidgets('a refused log (a day the diary cannot take) says so in plain words instead of throwing', (t) async {
      phone(t);
      final s = await make(t);
      await t.runAsync(() => s.repo.meals.log(MealEntry(day: today, slot: 'lunch', at: DateTime.now(), name: 'Soup', grams: 300, kcal: 200)));
      s.foodChanged();
      await t.pumpWidget(host(MealAddScreen(s: s, day: '1980-01-01', slot: 'lunch', tab: 1)));
      await settle(t);
      await t.tap(find.text('Soup'));
      await settle(t);
      expect(t.takeException(), isNull);
      expect(find.textContaining('Not added'), findsOneWidget);
      await t.tap(find.byTooltip('Add Soup again'));
      await settle(t);
      expect(t.takeException(), isNull);
      expect(find.textContaining('Not added'), findsOneWidget);
      await clear(t);
    });
  });
}
