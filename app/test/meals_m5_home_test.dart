import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/ai/ai.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/meals/entry.dart';
import 'package:workout/meals/food.dart';
import 'package:workout/meals/ui/food_today_card.dart';
import 'package:workout/meals/ui/meal_day_screen.dart';
import 'package:workout/meals/ui/meal_plan_screen.dart';
import 'package:workout/meals/ui/meal_ui.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/theme.dart';

/// Meal Plan M5, the home: Quick add, Gallery beside Photo, the late-dinner Again row with its
/// long press, Food history from the app bar, the Today card switching to the Meals tab, fibre,
/// portion counts and the note in the entry sheet, calm "above target" words, "Partly logged".
void main() {
  sqfliteFfiInit();
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (c) async => null);
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  final foods = FoodList.of([
    Food(id: '1', name: 'Chicken breast, roasted', alt: const ['chicken'], kcal100: 165, p100: 31, c100: 0, f100: 3.6, portions: const [Portion('typical portion', 120), Portion('1 cup, diced', 140)], source: 'fndds', rank: 50),
    Food(id: '2', name: 'Rice, white, cooked', alt: const ['rice'], kcal100: 130, p100: 2.7, c100: 28, f100: 0.3, portions: const [Portion('1 cup', 158)], source: 'fndds', rank: 60),
    Food(id: '3', name: 'Oats, cooked with water', alt: const ['porridge'], kcal100: 71, p100: 2.5, c100: 12, f100: 1.5, portions: const [Portion('1 cup', 234)], source: 'fndds', rank: 40),
  ]);
  loadFoodList = () async => foods;
  final man = Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg, age: 35, bodyKg: 80, heightCm: 180, sex: 'm');
  final today = dayKey(DateTime.now());
  final yesterday = addDays(today, -1);

  Future<AppState> make(WidgetTester t, {Profile? p, bool on = true, bool hide = false, bool offered = true, bool workout = false, bool target = true, AiConfig? ai}) async {
    final dir = Directory.systemTemp.createTempSync('m5h');
    late AppState s;
    await t.runAsync(() async {
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(p ?? man);
      await s.makeBuiltInPlan();
      if (workout) {
        await s.startWorkout();
        final it = s.session!.day.items.first;
        await s.repo.logSet(s.session!.id, it.exerciseId, 60, 8, slot: liftKey(it));
        await s.finishWorkout();
      }
      await s.saveSettings(s.settings.copyWith(mealsOn: on, mealHide: hide, mealsOffered: offered, aiOn: ai != null, ai: ai));
      if (target) await s.repo.meals.setTarget(MealTarget(fromDay: addDays(today, -30), kcal: 2500, protein: 160, carbs: 280, fat: 80, goal: 'keep'));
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

  Finder down() => find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;

  void phone(WidgetTester t) {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
  }

  Widget host(Widget child, {double scale = 1, bool scaffold = false}) => MaterialApp(
        theme: buildTheme(),
        home: Builder(
          builder: (c) => MediaQuery(
            data: MediaQuery.of(c).copyWith(textScaler: TextScaler.linear(scale)),
            child: scaffold ? Scaffold(body: ListView(children: [child])) : child,
          ),
        ),
      );

  MealEntry chicken(String day, {String slot = 'lunch', double grams = 150}) => MealEntry(
      day: day, slot: slot, at: DateTime.now(), foodId: 'b:1', name: 'Chicken breast, roasted', grams: grams, kcal: 1.65 * grams, p: .31 * grams, c: 0, f: .036 * grams, source: 'search');

  Future<List<MealEntry>> logged(WidgetTester t, AppState s, String day) async {
    late List<MealEntry> l;
    await t.runAsync(() async => l = await s.repo.meals.day(day));
    return l;
  }

  Future<void> log(WidgetTester t, AppState s, List<MealEntry> l) async {
    await t.runAsync(() => s.repo.meals.logAll(l));
    s.foodChanged();
  }

  Future<void> clear(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 3);
  }

  group('the late-dinner rule', () {
    test('21:00 to midnight with dinner still empty: dinner; else the clock', () {
      expect(homeSlot(dinnerLogged: false, now: DateTime(2026, 12, 7, 21, 30)), 'dinner');
      expect(homeSlot(dinnerLogged: false, now: DateTime(2026, 12, 7, 23, 59)), 'dinner');
      expect(homeSlot(dinnerLogged: true, now: DateTime(2026, 12, 7, 21, 30)), 'snack');
      expect(homeSlot(dinnerLogged: false, now: DateTime(2026, 12, 7, 19)), 'dinner');
      expect(homeSlot(dinnerLogged: false, now: DateTime(2026, 12, 7, 8)), 'breakfast');
      expect(homeSlot(dinnerLogged: true, now: DateTime(2026, 12, 7, 12)), 'lunch');
    });

    test('TalkBack words: "Log oats to breakfast"; Undo is read out', () {
      expect(againWords('oats', 'breakfast'), 'Log oats to breakfast');
      expect(againWords('Rice', 'snack'), 'Log Rice to snacks');
      expect(undoneWords('Added oats'), 'Undone: Added oats');
    });
  });

  group('M5 home', () {
    testWidgets('Quick add: calories and protein in one sheet, Add logs it with Undo; Enter on protein adds too', (t) async {
      phone(t);
      final s = await make(t);
      await t.pumpWidget(host(const MealPlanScreen()));
      await settle(t);
      await t.ensureVisible(find.byKey(const Key('quickAdd')));
      await t.tap(find.byKey(const Key('quickAdd')));
      await settle(t);
      expect(find.text('Quick add'), findsWidgets);
      await t.enterText(find.byKey(const Key('quickKcal')), '500');
      await t.enterText(find.byKey(const Key('quickProtein')), '30');
      await t.tap(find.byKey(const Key('quickAddGo')));
      await settle(t);
      var l = await logged(t, s, today);
      expect(l.length, 1);
      expect(l.single.kcal, 500);
      expect(l.single.p, 30);
      expect(l.single.grams, isNull);
      expect(l.single.source, 'quick');
      expect(l.single.slot, homeSlot(dinnerLogged: false));
      await t.tap(find.text('Undo'));
      await settle(t);
      expect(await logged(t, s, today), isEmpty);
      // the hurry case: calories, Enter (next), protein, Enter (done) adds
      await t.ensureVisible(find.byKey(const Key('quickAdd')));
      await t.tap(find.byKey(const Key('quickAdd')));
      await settle(t);
      await t.enterText(find.byKey(const Key('quickKcal')), '300');
      await t.testTextInput.receiveAction(TextInputAction.next);
      await t.enterText(find.byKey(const Key('quickProtein')), '20');
      await t.testTextInput.receiveAction(TextInputAction.done);
      await settle(t);
      l = await logged(t, s, today);
      expect(l.length, 1);
      expect(l.single.kcal, 300);
      expect(t.takeException(), isNull);
      await clear(t);
    });

    testWidgets('Quick add: no calories says so and adds nothing', (t) async {
      phone(t);
      final s = await make(t);
      await t.pumpWidget(host(const MealPlanScreen()));
      await settle(t);
      await t.ensureVisible(find.byKey(const Key('quickAdd')));
      await t.tap(find.byKey(const Key('quickAdd')));
      await settle(t);
      await t.tap(find.byKey(const Key('quickAddGo')));
      await settle(t);
      expect(find.textContaining('Calories: more than 0'), findsOneWidget);
      expect(await logged(t, s, today), isEmpty);
      await clear(t);
    });

    testWidgets('Gallery sits beside Photo on the home', (t) async {
      phone(t);
      await make(t);
      await t.pumpWidget(host(const MealPlanScreen()));
      await settle(t);
      expect(find.byKey(const Key('sayItPhoto')), findsOneWidget);
      expect(find.byKey(const Key('sayItGallery')), findsOneWidget);
      expect(find.text('Gallery'), findsOneWidget);
      await clear(t);
    });

    testWidgets('Again chip: read as "Log <food> to <meal>"; a long press picks the meal for a recent food', (t) async {
      phone(t);
      final s = await make(t);
      await log(t, s, [chicken(yesterday)]);
      final h = t.ensureSemantics();
      await t.pumpWidget(host(const MealPlanScreen()));
      await settle(t);
      await t.scrollUntilVisible(find.byKey(const Key('againRow')), 300, scrollable: down());
      final slot = homeSlot(dinnerLogged: false);
      expect(find.bySemanticsLabel(againWords('Chicken breast, roasted', slot)), findsOneWidget);
      await t.ensureVisible(find.byKey(const Key('again_recent_0')));
      await t.longPress(find.byKey(const Key('again_recent_0')));
      await settle(t);
      expect(find.text('Add Chicken breast, roasted to which meal?'), findsOneWidget);
      await t.tap(find.byKey(const Key('pickSlot_breakfast')));
      await settle(t);
      final l = await logged(t, s, today);
      expect(l.length, 1);
      expect(l.single.slot, 'breakfast');
      expect(l.single.source, 'recent');
      await t.tap(find.text('Undo'));
      await settle(t);
      expect(await logged(t, s, today), isEmpty);
      h.dispose();
      await clear(t);
    });

    testWidgets('Again chips are at least 48 dp tall', (t) async {
      phone(t);
      final s = await make(t);
      await log(t, s, [chicken(yesterday)]);
      await t.pumpWidget(host(const MealPlanScreen()));
      await settle(t);
      await t.scrollUntilVisible(find.byKey(const Key('againRow')), 300, scrollable: down());
      expect(t.getSize(find.byKey(const Key('again_recent_0'))).height, greaterThanOrEqualTo(48));
      await clear(t);
    });

    testWidgets('Food history from the Meal Plan app bar', (t) async {
      phone(t);
      final s = await make(t);
      await log(t, s, [chicken(yesterday)]);
      await t.pumpWidget(host(const MealPlanScreen()));
      await settle(t);
      await t.tap(find.byKey(const Key('planHistory')));
      await settle(t);
      expect(find.text('Food history'), findsOneWidget);
      expect(find.byKey(ValueKey('foodDay-$yesterday')), findsOneWidget);
      expect(t.takeException(), isNull);
      await clear(t);
    });

    testWidgets('Food today card: with Home there it switches to the Meals tab (no second page)', (t) async {
      phone(t);
      final s = await make(t);
      var shown = 0;
      bindMealApp(s, showTab: () => shown++);
      addTearDown(() => bindMealApp(s));
      await t.pumpWidget(host(const FoodTodayCard(), scaffold: true));
      await settle(t);
      await t.tap(find.text('Food today'));
      await settle(t);
      expect(shown, 1);
      expect(find.text('Meal Plan'), findsNothing); // no page pushed
      await clear(t);
    });

    testWidgets('totals: a Fibre line with no target; "above target" in the same dim colour', (t) async {
      phone(t);
      await make(t);
      final target = MealTarget(fromDay: addDays(today, -30), kcal: 2500, protein: 160, carbs: 280, fat: 80, goal: 'keep');
      await t.pumpWidget(host(Scaffold(body: ListView(children: [TotalsBlock(totals: DayTotals(today, kcal: 3000, p: 100, fiber: 12, entries: 1), target: target)]))));
      await settle(t, 2);
      expect(find.text('Fibre'), findsOneWidget);
      expect(find.text('12 g'), findsOneWidget);
      final above = t.widget<Text>(find.text('3,000 of 2,500 kcal, above target'));
      final below = t.widget<Text>(find.text('100 of 160 g'));
      expect(above.style?.color, C.dim);
      expect(above.style?.color, below.style?.color);
      await clear(t);
    });

    testWidgets('entry sheet: a portion entry by count, fibre and the note', (t) async {
      phone(t);
      final s = await make(t);
      await log(t, s, [
        MealEntry(day: today, slot: 'breakfast', at: DateTime.now(), name: 'Toast', grams: 60, portion: '1 slice', qty: 2, kcal: 160, p: 6, c: 30, f: 2, fiber: 4, note: 'from the bakery'),
      ]);
      await t.pumpWidget(host(MealDayScreen(day: today)));
      await settle(t);
      await t.tap(find.text('Toast'));
      await settle(t);
      expect(find.byKey(const Key('entryCount')), findsOneWidget);
      expect(find.byKey(const Key('entryBox_Fibre')), findsOneWidget);
      expect(find.text('from the bakery'), findsOneWidget);
      await t.enterText(find.byKey(const Key('entryCount')), '3');
      await t.pump();
      expect(find.widgetWithText(TextField, '90'), findsOneWidget); // the grams follow the count
      expect(find.widgetWithText(TextField, '240'), findsOneWidget); // and the calories
      await t.enterText(find.descendant(of: find.byKey(const Key('entryBox_Fibre')), matching: find.byType(TextField)), '5');
      await t.enterText(find.byKey(const Key('entryNote')), 'own bread');
      await t.pump();
      await t.ensureVisible(find.byKey(const Key('entrySave')));
      await t.tap(find.byKey(const Key('entrySave')));
      await settle(t);
      final e = (await logged(t, s, today)).single;
      expect(e.qty, 3);
      expect(e.grams, 90);
      expect(e.kcal, closeTo(240, .5));
      expect(e.fiber, 5);
      expect(e.note, 'own bread');
      await clear(t);
    });

    testWidgets('"Partly logged" on the day screen marks the day; the estimate can leave it out; a copy does not carry it', (t) async {
      phone(t);
      final s = await make(t);
      await log(t, s, [chicken(yesterday)]);
      await t.pumpWidget(host(MealDayScreen(day: yesterday)));
      await settle(t);
      await t.scrollUntilVisible(find.byKey(const Key('dayPartly')), 200, scrollable: down());
      expect(t.widget<SwitchListTile>(find.byKey(const Key('dayPartly'))).value, isFalse);
      await t.tap(find.byKey(const Key('dayPartly')));
      await settle(t);
      late Set<String> got;
      await t.runAsync(() async => got = await partlyDays(s, addDays(today, -10), today));
      expect(got, {yesterday});
      expect(dayPartly(yesterday, await logged(t, s, yesterday)), isTrue);
      expect(t.widget<SwitchListTile>(find.byKey(const Key('dayPartly'))).value, isTrue);
      // a copy to today is a full new day, not a partly logged one
      await t.runAsync(() => s.repo.meals.copy(yesterday, today));
      await t.runAsync(() async => got = await partlyDays(s, addDays(today, -10), today));
      expect(got, {yesterday});
      // off again
      await t.tap(find.byKey(const Key('dayPartly')));
      await settle(t);
      await t.runAsync(() async => got = await partlyDays(s, addDays(today, -10), today));
      expect(got, isEmpty);
      await clear(t);
    });

    testWidgets('the home shows no "Partly logged" switch (the day screen has it)', (t) async {
      phone(t);
      final s = await make(t);
      await log(t, s, [chicken(today)]);
      await t.pumpWidget(host(const MealPlanScreen()));
      await settle(t);
      expect(find.byKey(const Key('dayPartly')), findsNothing);
      await clear(t);
    });
  });
}
