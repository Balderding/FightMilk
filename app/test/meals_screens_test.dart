import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/ai/ai.dart';
import 'package:workout/ai/meal_photo.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/meals/entry.dart';
import 'package:workout/meals/food.dart';
import 'package:workout/meals/meal_camera.dart';
import 'package:workout/meals/ui/food_today_card.dart';
import 'package:workout/meals/ui/meal_add_screen.dart';
import 'package:workout/meals/ui/meal_day_screen.dart';
import 'package:workout/meals/ui/meal_photo_screen.dart';
import 'package:workout/meals/ui/meal_plan_screen.dart';
import 'package:workout/meals/ui/meal_setup_screen.dart';
import 'package:workout/meals/ui/meal_ui.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/theme.dart';
import 'package:workout/ui/today_screen.dart';
import 'package:workout/ui/wide_layout.dart';

/// Meal Plan wave M2 screens: the Food today card and the one "turn it on?" card, the Meal Plan
/// home and gauge, any day with edit / remove / Undo / copy, the add flows (search, recent and
/// saved, copy, type it in, photo with its send preview and review), the setup screen with its
/// safety rules, the tablet rail item; hide numbers and 200 % text on every screen.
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
    final dir = Directory.systemTemp.createTempSync('m2s');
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

  group('Food today card', () {
    testWidgets('on: today\'s calories and macros against the target, + opens Add food in one tap, the card opens the Meal Plan', (t) async {
      phone(t);
      final s = await make(t);
      await log(t, s, [chicken(today)]);
      await t.pumpWidget(host(const FoodTodayCard(), scaffold: true));
      await settle(t);
      expect(find.text('Food today'), findsOneWidget);
      expect(find.text('248 of 2,500 kcal'), findsOneWidget);
      expect(find.text('47 of 160 g'), findsOneWidget);
      await t.tap(find.byKey(const Key('foodTodayAdd')));
      await settle(t);
      expect(find.text('Add food · Today'), findsOneWidget);
      await t.pageBack();
      await settle(t, 16); // the pop animation ignores taps until it ends
      await t.tap(find.text('Food today'));
      await settle(t);
      expect(find.text('Meal Plan'), findsOneWidget);
      await clear(t);
    });

    testWidgets('Simple mode: calories only on the card', (t) async {
      phone(t);
      final s = await make(t);
      await t.runAsync(() => s.saveSettings(s.settings.copyWith(simple: true)));
      await t.pumpWidget(host(const FoodTodayCard(), scaffold: true));
      await settle(t);
      expect(find.text('Calories'), findsOneWidget);
      expect(find.text('Protein'), findsNothing);
      await clear(t);
    });

    testWidgets('above target: plain words, no warning colour', (t) async {
      phone(t);
      final s = await make(t);
      await log(t, s, [chicken(today, grams: 2000)]);
      await t.pumpWidget(host(const FoodTodayCard(), scaffold: true));
      await settle(t);
      expect(find.text('3,300 of 2,500 kcal, above target'), findsOneWidget);
      final bar = t.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator).first);
      expect(bar.color, C.dim);
      await clear(t);
    });

    testWidgets('existing install (has workouts): the one "turn it on?" card; No thanks puts it away for good', (t) async {
      phone(t);
      final s = await make(t, on: false, offered: false, workout: true);
      await t.pumpWidget(host(const FoodTodayCard(), scaffold: true));
      await settle(t);
      expect(find.byKey(const Key('mealOfferCard')), findsOneWidget);
      await t.tap(find.byKey(const Key('mealOfferNo')));
      await settle(t);
      expect(s.settings.mealsOffered, isTrue);
      expect(s.settings.mealsOn, isFalse);
      expect(find.byKey(const Key('mealOfferCard')), findsNothing);
      await clear(t);
    });

    testWidgets('existing install: Turn it on switches the Meal Plan on and opens the setup', (t) async {
      phone(t);
      final s = await make(t, on: false, offered: false, workout: true);
      await t.pumpWidget(host(const FoodTodayCard(), scaffold: true));
      await settle(t);
      await t.tap(find.byKey(const Key('mealOfferYes')));
      await settle(t);
      expect(s.settings.mealsOn, isTrue);
      expect(find.text('Goal and targets'), findsOneWidget);
      await clear(t);
    });

    testWidgets('new install (no workout yet): no card, and it never comes', (t) async {
      phone(t);
      final s = await make(t, on: false, offered: false);
      await t.pumpWidget(host(const FoodTodayCard(), scaffold: true));
      await settle(t);
      expect(find.byKey(const Key('mealOfferCard')), findsNothing);
      expect(s.settings.mealsOffered, isTrue);
      expect(s.settings.mealsOn, isFalse);
      await clear(t);
    });

    testWidgets('Today shows the card when the Meal Plan is on', (t) async {
      phone(t);
      final s = await make(t);
      await t.pumpWidget(host(Scaffold(body: TodayScreen(s: s))));
      await settle(t);
      await t.scrollUntilVisible(find.byKey(const Key('foodTodayCard')), 300, scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first);
      expect(find.byKey(const Key('foodTodayCard')), findsOneWidget);
      await clear(t);
    });
  });

  group('day screen', () {
    testWidgets('meals by slot, totals against THAT day\'s target, remove with Undo', (t) async {
      phone(t);
      final s = await make(t);
      // yesterday had another target
      await t.runAsync(() => s.repo.meals.setTarget(MealTarget(fromDay: yesterday, onlyDay: true, kcal: 1800, protein: 150)));
      await log(t, s, [chicken(yesterday), chicken(yesterday, slot: 'dinner', grams: 100)]);
      await t.pumpWidget(host(MealDayScreen(day: yesterday)));
      await settle(t);
      expect(find.text('Yesterday'), findsOneWidget);
      expect(find.text('413 of 1,800 kcal'), findsOneWidget);
      expect(find.text('Lunch'), findsOneWidget);
      await t.tap(find.text('248 kcal').last);
      await settle(t);
      await t.tap(find.byKey(const Key('entryDelete')));
      await settle(t);
      expect((await logged(t, s, yesterday)).length, 1);
      expect(find.text('165 of 1,800 kcal'), findsOneWidget);
      await t.tap(find.text('Undo'));
      await settle(t);
      expect((await logged(t, s, yesterday)).length, 2);
      await clear(t);
    });

    testWidgets('edit: a new amount scales the numbers; Undo puts it back', (t) async {
      phone(t);
      final s = await make(t);
      await log(t, s, [chicken(today)]);
      await t.pumpWidget(host(MealDayScreen(day: today)));
      await settle(t);
      await t.tap(find.text('Chicken breast, roasted'));
      await settle(t);
      await t.enterText(find.widgetWithText(TextField, 'Amount'), '300');
      await t.pump();
      await t.tap(find.byKey(const Key('entrySave')));
      await settle(t);
      final e = (await logged(t, s, today)).single;
      expect(e.grams, 300);
      expect(e.kcal, closeTo(495, .5));
      await t.tap(find.text('Undo'));
      await settle(t);
      expect((await logged(t, s, today)).single.grams, 150);
      await clear(t);
    });

    testWidgets('copy a meal to today with the slot menu', (t) async {
      phone(t);
      final s = await make(t);
      await log(t, s, [chicken(yesterday), chicken(yesterday, slot: 'dinner')]);
      await t.pumpWidget(host(MealDayScreen(day: yesterday)));
      await settle(t);
      await t.tap(find.byTooltip('More for lunch'));
      await settle(t);
      await t.tap(find.text('Copy this meal to…'));
      await settle(t);
      await t.tap(find.text('Today'));
      await settle(t);
      final l = await logged(t, s, today);
      expect(l.length, 1);
      expect(l.single.source, 'copy');
      expect(l.single.slot, 'lunch');
      await clear(t);
    });
  });

  group('add food', () {
    testWidgets('search: one tap on + logs the usual portion from the food list', (t) async {
      phone(t);
      final s = await make(t);
      await t.pumpWidget(host(MealAddScreen(day: today, slot: 'dinner')));
      await settle(t);
      await t.enterText(find.byKey(const Key('foodSearch')), 'chicken');
      await settle(t);
      await t.tap(find.byTooltip('Add Chicken breast, roasted, usual portion (120 g)'));
      await settle(t);
      final e = (await logged(t, s, today)).single;
      expect(e.foodId, 'b:1');
      expect(e.slot, 'dinner');
      expect(e.grams, 120);
      expect(e.kcal, closeTo(198, .1));
      expect(e.source, 'search');
      await clear(t);
    });

    testWidgets('search: the portion sheet takes another portion and an amount', (t) async {
      phone(t);
      final s = await make(t);
      await t.pumpWidget(host(MealAddScreen(day: today, slot: 'lunch')));
      await settle(t);
      await t.enterText(find.byKey(const Key('foodSearch')), 'rice');
      await settle(t);
      await t.tap(find.text('Rice, white, cooked'));
      await settle(t);
      await t.enterText(find.byKey(const Key('portionQty')), '2');
      await t.pump();
      await t.tap(find.byKey(const Key('portionAdd')));
      await settle(t);
      final e = (await logged(t, s, today)).single;
      expect(e.grams, 316);
      expect(e.portion, '1 cup');
      expect(e.qty, 2);
      await clear(t);
    });

    testWidgets('type it in: a name and calories; a quick add with calories only', (t) async {
      phone(t);
      final s = await make(t);
      await t.pumpWidget(host(MealAddScreen(day: today, slot: 'snack', tab: 3)));
      await settle(t);
      await t.enterText(find.byKey(const Key('typeName')), 'Lasagne');
      await t.enterText(find.byKey(const Key('typeKcal')), '650');
      await t.enterText(find.byKey(const Key('typeP')), '30');
      await t.tap(find.byKey(const Key('typeAdd')));
      await settle(t);
      await t.enterText(find.byKey(const Key('typeKcal')), '200');
      await t.tap(find.byKey(const Key('typeAdd')));
      await settle(t);
      final l = await logged(t, s, today);
      expect([for (final e in l) e.name], ['Lasagne', 'Quick add']);
      expect([for (final e in l) e.source], ['manual', 'quick']);
      expect(l.first.p, 30);
      await clear(t);
    });

    testWidgets('recent: what was eaten lately is one tap again; copy a past day', (t) async {
      phone(t);
      final s = await make(t);
      await log(t, s, [chicken(yesterday), chicken(yesterday, slot: 'breakfast', grams: 50)]);
      await t.pumpWidget(host(MealAddScreen(day: today, slot: 'lunch', tab: 1)));
      await settle(t);
      await t.tap(find.byTooltip('Add Chicken breast, roasted again'));
      await settle(t);
      expect((await logged(t, s, today)).single.source, 'recent');
      // copy the whole of yesterday
      await t.tap(find.text('Copy'));
      await settle(t);
      await t.tap(find.text('Yesterday'));
      await settle(t);
      await t.tap(find.text('The whole day'));
      await settle(t);
      expect((await logged(t, s, today)).length, 3);
      await clear(t);
    });
  });

  group('photo', () {
    final jpeg = Uint8List.fromList(img.encodeJpg(img.Image(width: 40, height: 30)..clear(img.ColorRgb8(200, 160, 90))));
    final claude = const AiConfig(kind: AiKind.claude, model: 'claude-opus-5-5');
    MealPhotoResult answer() => MealPhotoResult(status: MealPhotoStatus.ok, items: const [
          MealPhotoItem(name: 'chicken breast', grams: 150, kcal100: 170, p100: 30, c100: 0, f100: 4, kcal: 255, p: 45, c: 0, f: 6, confidence: .8, measure: '1 breast'),
          MealPhotoItem(name: 'garlic sauce', grams: 40, kcal100: 400, p100: 1, c100: 5, f100: 42, kcal: 160, p: .4, c: 2, f: 16.8, confidence: .3),
        ], questions: const [
          MealQuestion('Was it cooked in oil?', ['Yes', 'No'], 'chicken breast', 80),
        ]);

    setUp(() {
      prepareMealPhotoForSend = (b) async => jpeg;
    });

    testWidgets('preview of what is sent, Analyze, review (food list / AI estimate, range, rough), Save', (t) async {
      phone(t);
      final s = await make(t, ai: claude);
      var sent = 0;
      String? noteSent;
      analyseMealPhoto = (c, j, {note, required key, required client, slot, modelChoice = ''}) async {
        sent++;
        noteSent = note;
        return answer();
      };
      await t.pumpWidget(host(MealPhotoScreen(day: today, slot: 'dinner', original: jpeg)));
      await settle(t);
      expect(sent, 0); // nothing leaves before the tap
      expect(find.text('This is exactly what will be sent'), findsOneWidget);
      await t.scrollUntilVisible(find.textContaining('not used for training'), 300, scrollable: down()); // below the photo rows
      expect(find.textContaining('not used for training'), findsOneWidget);
      await t.scrollUntilVisible(find.byKey(const Key('photoNote')), -300, scrollable: down());
      await t.enterText(find.byKey(const Key('photoNote')), 'large plate');
      await t.scrollUntilVisible(find.byKey(const Key('photoAnalyze')), 300, scrollable: down());
      await t.tap(find.byKey(const Key('photoAnalyze')));
      await settle(t);
      expect(sent, 1);
      expect(noteSent, 'large plate');
      expect(find.text('Check the items'), findsOneWidget);
      expect(find.textContaining('from food list: Chicken breast, roasted'), findsOneWidget);
      expect(find.text('AI estimate'), findsOneWidget);
      expect(find.textContaining('Photo portions are rough'), findsOneWidget);
      expect(find.byKey(const Key('photoRange')), findsOneWidget);
      // the unsure sauce starts unticked
      expect(t.widget<Checkbox>(find.byKey(const Key('photoItemOn1'))).value, isFalse);
      await t.tap(find.text('Yes'));
      await t.pump();
      await t.scrollUntilVisible(find.byKey(const Key('photoSave')), 300, scrollable: down());
      await t.ensureVisible(find.byKey(const Key('photoSave')));
      await t.pump();
      await t.tap(find.byKey(const Key('photoSave')));
      await settle(t);
      final l = await logged(t, s, today);
      expect(l.length, 1);
      expect(l.single.source, 'photo');
      expect(l.single.foodId, 'b:1'); // the food list's numbers
      expect(l.single.kcal, closeTo(247.5, .1));
      expect(l.single.confidence, .8);
      expect(l.single.note, contains('cooked in oil? Yes'));
      await clear(t);
    });

    testWidgets('the AI cannot see photos (on-phone model): says so and offers typing it in', (t) async {
      phone(t);
      final s = await make(t, ai: const AiConfig(kind: AiKind.onDevice, model: 'lfm2.5-1.2b-instruct'));
      final why = await photoBlocker(s);
      expect(why, contains('can see pictures'));
      await t.pumpWidget(host(MealPhotoScreen(day: today, slot: 'lunch', blocked: why)));
      await settle(t);
      expect(find.byKey(const Key('photoTypeInstead')), findsOneWidget);
      await clear(t);
    });

    testWidgets('AI off: photos need Ask AI', (t) async {
      phone(t);
      final s = await make(t);
      expect(await photoBlocker(s), contains('need Ask AI'));
      await clear(t);
    });

    test('privacy lines', () {
      expect(photoPrivacyLine(AiKind.claude), contains('30 days'));
      expect(photoPrivacyLine(AiKind.openai), contains('not used for training'));
      expect(photoPrivacyLine(AiKind.gemini), contains('training'));
      expect(photoPrivacyLine(AiKind.gemini), contains('people may see'));
    });

    test('an AI item matches the food list only when its energy is close', () {
      expect(matchFood(foods, 'chicken breast', kcal100: 170)?.id, '1');
      expect(matchFood(foods, 'chicken breast', kcal100: 400), isNull); // fried in batter: keep the AI's
      expect(matchFood(foods, 'pizza', kcal100: 270), isNull);
    });
  });

  group('words (What did I eat?)', () {
    final claude = const AiConfig(kind: AiKind.claude, model: 'claude-opus-5-5');
    MealPhotoResult answer() => MealPhotoResult(status: MealPhotoStatus.ok, items: const [
          MealPhotoItem(name: 'fried egg', grams: 100, kcal100: 196, p100: 13.6, c100: 0.8, f100: 15, kcal: 196, p: 13.6, c: .8, f: 15, confidence: .8, measure: '2 eggs'),
          MealPhotoItem(name: 'butter', grams: 10, kcal100: 717, p100: .9, c100: .1, f100: 81, kcal: 71.7, p: .1, c: 0, f: 8.1, confidence: .3),
        ], questions: const [
          MealQuestion('How much butter?', ['A little', 'A lot'], 'butter', 60),
        ]);

    testWidgets('type it, see exactly what is sent, Analyze sends the words only, Save logs as AI', (t) async {
      phone(t);
      final s = await make(t, ai: claude);
      var sent = 0;
      String? wordsSent, noteSent;
      analyseMealText = (c, w, {note, required key, required client, slot, modelChoice = ''}) async {
        sent++;
        wordsSent = w;
        noteSent = note;
        return answer();
      };
      await t.pumpWidget(host(MealPhotoScreen(day: today, slot: 'breakfast', words: true)));
      await settle(t);
      expect(find.text('What did I eat?'), findsOneWidget);
      expect(find.text('This is exactly what will be sent'), findsOneWidget);
      expect(find.textContaining('not used for training'), findsOneWidget);
      // nothing to send yet: Analyze is off
      await t.scrollUntilVisible(find.byKey(const Key('photoAnalyze')), 300, scrollable: down());
      expect(t.widget<ButtonStyleButton>(find.byKey(const Key('photoAnalyze'))).onPressed, isNull);
      await t.scrollUntilVisible(find.byKey(const Key('wordsText')), -300, scrollable: down());
      await t.enterText(find.byKey(const Key('wordsText')), 'two fried eggs');
      await t.pump();
      expect(find.textContaining('What the person ate: "two fried eggs"'), findsOneWidget);
      expect(sent, 0);
      await t.scrollUntilVisible(find.byKey(const Key('photoAnalyze')), 300, scrollable: down());
      await t.tap(find.byKey(const Key('photoAnalyze')));
      await settle(t);
      expect(sent, 1);
      expect(wordsSent, 'two fried eggs');
      expect(noteSent, isNull);
      expect(find.text('Check the items'), findsOneWidget);
      expect(find.textContaining('Portions from words are rough'), findsOneWidget);
      // the unsure butter starts unticked
      expect(t.widget<Checkbox>(find.byKey(const Key('photoItemOn1'))).value, isFalse);
      // answering a question and asking again goes back through the preview (no silent send)
      await t.tap(find.text('A little'));
      await t.pump();
      await t.tap(find.byKey(const Key('photoAskAgain')));
      await settle(t);
      expect(sent, 1);
      expect(find.text('This is exactly what will be sent'), findsOneWidget);
      await t.scrollUntilVisible(find.byKey(const Key('photoBackToItems')), 300, scrollable: down());
      await t.tap(find.byKey(const Key('photoBackToItems')));
      await settle(t);
      await t.scrollUntilVisible(find.byKey(const Key('photoSave')), 300, scrollable: down());
      await t.tap(find.byKey(const Key('photoSave')));
      await t.tap(find.byKey(const Key('photoSave')), warnIfMissed: false); // a double tap logs once
      await settle(t);
      final l = await logged(t, s, today);
      expect(l.length, 1);
      expect(l.single.source, 'ai');
      expect(l.single.slot, 'breakfast');
      expect(l.single.name, 'fried egg');
      expect(l.single.note, contains('How much butter? A little'));
      await clear(t);
    });

    testWidgets('a failed answer ends on the problem stage; Try again goes back to the preview', (t) async {
      phone(t);
      await make(t, ai: claude);
      var sent = 0;
      analyseMealText = (c, w, {note, required key, required client, slot, modelChoice = ''}) async {
        sent++;
        return MealPhotoResult.failed('The AI answer could not be read. Try again.');
      };
      await t.pumpWidget(host(MealPhotoScreen(day: today, slot: 'lunch', words: true, said: 'soup')));
      await settle(t);
      await t.scrollUntilVisible(find.byKey(const Key('photoAnalyze')), 300, scrollable: down());
      await t.tap(find.byKey(const Key('photoAnalyze')));
      await settle(t);
      expect(find.textContaining('could not be read'), findsOneWidget);
      await t.tap(find.byKey(const Key('photoTryAgain')));
      await settle(t);
      expect(sent, 1);
      expect(find.text('This is exactly what will be sent'), findsOneWidget);
      await clear(t);
    });

    testWidgets('a thrown error is a problem, never an endless spinner', (t) async {
      phone(t);
      await make(t, ai: claude);
      analyseMealText = (c, w, {note, required key, required client, slot, modelChoice = ''}) async => throw const FormatException('bad url');
      await t.pumpWidget(host(MealPhotoScreen(day: today, slot: 'lunch', words: true, said: 'soup')));
      await settle(t);
      await t.scrollUntilVisible(find.byKey(const Key('photoAnalyze')), 300, scrollable: down());
      await t.tap(find.byKey(const Key('photoAnalyze')));
      await settle(t);
      expect(find.textContaining('Your meal could not be sent'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      await clear(t);
    });

    testWidgets('blockers: AI off, on-phone model', (t) async {
      phone(t);
      final off = await make(t);
      expect(await wordsBlocker(off), contains('needs Ask AI'));
      await clear(t);
      final dev = await make(t, ai: const AiConfig(kind: AiKind.onDevice, model: 'lfm2.5-1.2b-instruct'));
      expect(await wordsBlocker(dev), cantReadWordsText);
      await t.pumpWidget(host(MealPhotoScreen(day: today, slot: 'lunch', words: true, blocked: cantReadWordsText)));
      await settle(t);
      expect(find.byKey(const Key('photoTypeInstead')), findsOneWidget);
      await clear(t);
    });

    testWidgets('Add food has "Say what I ate"; the Meal Plan home has the What did I eat? card', (t) async {
      phone(t);
      await make(t, ai: claude);
      await t.pumpWidget(host(const MealAddScreen()));
      await settle(t);
      expect(find.byKey(const Key('addSayIt')), findsOneWidget);
      await clear(t);
      await t.pumpWidget(host(const MealPlanScreen()));
      await settle(t);
      expect(find.byKey(const Key('sayItCard')), findsOneWidget);
      await t.enterText(find.byKey(const Key('sayItText')), 'a banana');
      await t.tap(find.byKey(const Key('sayItGo')));
      await settle(t);
      // the words screen opens with what was typed (here blocked: the test phone has no key)
      final w = t.widget<MealPhotoScreen>(find.byType(MealPhotoScreen));
      expect(w.words, isTrue);
      expect(w.said, 'a banana');
      await clear(t);
    });

    testWidgets('Meals tab: off shows the turn-on card; on shows the Meal Plan home', (t) async {
      phone(t);
      final s = await make(t, on: false, target: false);
      await t.pumpWidget(host(const MealsTab()));
      await settle(t);
      expect(find.byKey(const Key('mealsTabOff')), findsOneWidget);
      await t.tap(find.byKey(const Key('mealsTabTurnOn')));
      await settle(t);
      expect(s.settings.mealsOn, isTrue);
      await clear(t);
      await t.pumpWidget(host(const MealsTab()));
      await settle(t);
      expect(find.byKey(const Key('mealsTabOff')), findsNothing);
      expect(find.text('Meal Plan'), findsOneWidget);
      await clear(t);
    });
  });

  group('setup', () {
    testWidgets('targets from the profile; saving turns the Meal Plan on and sets them from today', (t) async {
      phone(t);
      final s = await make(t, on: false, target: false);
      await t.pumpWidget(host(const MealSetupScreen()));
      await settle(t);
      expect(find.byKey(const Key('mealDisclaimer')), findsOneWidget);
      expect(find.textContaining('insulin'), findsOneWidget);
      await t.scrollUntilVisible(find.byKey(const Key('setupTargets')), 300, scrollable: down()); // a lazy list: below the fold is not built
      expect(find.byKey(const Key('setupTargets')), findsOneWidget);
      await t.scrollUntilVisible(find.byKey(const Key('setupSave')), 300, scrollable: down());
      await t.tap(find.byKey(const Key('setupSave')));
      await settle(t);
      expect(s.settings.mealsOn, isTrue);
      late MealTarget? tg;
      await t.runAsync(() async => tg = await s.repo.meals.targetOn(today));
      expect(tg, isNotNull);
      expect(tg!.kcal, greaterThan(1500));
      expect(tg!.protein, isNotNull);
      await clear(t);
    });

    testWidgets('missing height is asked once and saved to the profile', (t) async {
      phone(t);
      final s = await make(t, p: man.copyWith(), target: false);
      await t.runAsync(() => s.saveProfile(Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg, age: 35, bodyKg: 80, sex: 'm')));
      await t.pumpWidget(host(const MealSetupScreen()));
      await settle(t);
      expect(find.byKey(const Key('setupHeight')), findsOneWidget);
      await t.scrollUntilVisible(find.byKey(const Key('setupSave')), 300, scrollable: down());
      expect(t.widget<FilledButton>(find.byKey(const Key('setupSave'))).onPressed, isNull);
      await t.scrollUntilVisible(find.byKey(const Key('setupHeight')), -300, scrollable: down());
      await t.enterText(find.byKey(const Key('setupHeight')), '175');
      await t.pump();
      await t.scrollUntilVisible(find.byKey(const Key('setupSave')), 300, scrollable: down());
      await t.tap(find.byKey(const Key('setupSave')));
      await settle(t);
      expect(s.profile!.heightCm, 175);
      await clear(t);
    });

    testWidgets('age 16: targets like everyone', (t) async {
      phone(t);
      final s = await make(t, p: man.copyWith(age: 16), on: false, target: false);
      await t.pumpWidget(host(const MealSetupScreen()));
      await settle(t);
      await t.scrollUntilVisible(find.byKey(const Key('setupTargets')), 300, scrollable: down()); // below the fold of a lazy list
      expect(find.byKey(const Key('setupTargets')), findsOneWidget);
      await t.scrollUntilVisible(find.byKey(const Key('setupSave')), 300, scrollable: down());
      await t.tap(find.byKey(const Key('setupSave')));
      await settle(t);
      late MealTarget? tg;
      await t.runAsync(() async => tg = await s.repo.meals.targetOn(today));
      expect(tg, isNotNull);
      expect(s.settings.mealsOn, isTrue);
      await clear(t);
    });

    testWidgets('lose is not offered under BMI 18.5, nor in careful mode', (t) async {
      phone(t);
      await make(t, p: man.copyWith(bodyKg: 55), target: false); // BMI 17
      await t.pumpWidget(host(const MealSetupScreen()));
      await settle(t);
      await t.scrollUntilVisible(find.byKey(const Key('goal_lose')), 300, scrollable: down());
      expect(t.widget<ChoiceChip>(find.byKey(const Key('goal_lose'))).onSelected, isNull);
      expect(find.textContaining('BMI under 18.5'), findsOneWidget);
      await clear(t);

      await make(t, p: man.copyWith(sex: 'f', pregnancy: 'pregnant'), target: false);
      await t.pumpWidget(host(const MealSetupScreen()));
      await settle(t);
      expect(find.text('Careful mode'), findsOneWidget);
      await t.scrollUntilVisible(find.byKey(const Key('goal_lose')), 300, scrollable: down());
      expect(t.widget<ChoiceChip>(find.byKey(const Key('goal_lose'))).onSelected, isNull);
      await clear(t);
    });
  });

  group('hide numbers', () {
    testWidgets('no calories or grams of macros on the card, home, day, add and setup screens', (t) async {
      phone(t);
      final s = await make(t, hide: true);
      await log(t, s, [chicken(today)]);
      for (final w in <Widget>[
        const FoodTodayCard(),
        const MealPlanScreen(),
        MealDayScreen(day: today),
        MealAddScreen(day: today, tab: 1),
        const MealSetupScreen(),
      ]) {
        await t.pumpWidget(host(w, scaffold: w is FoodTodayCard));
        await settle(t);
        expect(find.textContaining('kcal'), findsNothing, reason: '$w');
        expect(find.textContaining(RegExp(r'\d+ of \d+')), findsNothing, reason: '$w');
        await clear(t);
      }
      // the name is still shown
      await t.pumpWidget(host(MealDayScreen(day: today)));
      await settle(t);
      expect(find.text('Chicken breast, roasted'), findsOneWidget);
      await clear(t);
    });
  });

  group('M4 check', () {
    final claude = const AiConfig(kind: AiKind.claude, model: 'claude-opus-5-5');
    final jpeg = Uint8List.fromList(img.encodeJpg(img.Image(width: 40, height: 30)..clear(img.ColorRgb8(200, 160, 90))));
    // names and energy that match nothing in the test food list: both stay AI estimates
    MealPhotoResult answer() => MealPhotoResult(status: MealPhotoStatus.ok, items: const [
          MealPhotoItem(name: 'peanut butter', grams: 30, kcal100: 588, p100: 25, c100: 20, f100: 50, kcal: 176.4, p: 7.5, c: 6, f: 15, fiber100: 6, fiber: 1.8, confidence: .8, measure: '2 tbsp'),
          MealPhotoItem(name: 'jam', grams: 20, kcal100: 250, p100: .4, c100: 60, f100: .1, kcal: 50, p: .08, c: 12, f: .02, confidence: .3),
        ]);

    Future<void> open(WidgetTester t, Widget screen) async {
      prepareMealPhotoForSend = (b) async => jpeg;
      analyseMealPhoto = (c, j, {note, required key, required client, slot, modelChoice = ''}) async => answer();
      analyseMealText = (c, w, {note, required key, required client, slot, modelChoice = ''}) async => answer();
      await t.pumpWidget(host(screen));
      await settle(t);
    }

    Future<void> analyse(WidgetTester t) async {
      await t.scrollUntilVisible(find.byKey(const Key('photoAnalyze')), 300, scrollable: down());
      await t.tap(find.byKey(const Key('photoAnalyze')));
      await settle(t);
    }

    Future<void> noSnack(WidgetTester t) async {
      t.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger)).removeCurrentSnackBar();
      await t.pump();
    }

    Future<void> tapSave(WidgetTester t) async {
      await t.scrollUntilVisible(find.byKey(const Key('photoSave')), 300, scrollable: down());
      await t.tap(find.byKey(const Key('photoSave')));
      await settle(t);
    }

    Future<List<SavedMeal>> usual(WidgetTester t, AppState s) async {
      late List<SavedMeal> l;
      await t.runAsync(() async => l = await s.repo.meals.savedMeals());
      return l;
    }

    String fieldText(WidgetTester t, String key) => t.widget<TextField>(find.byKey(Key(key))).controller!.text;

    testWidgets('save as a usual meal too: the name starts from the words; one Undo takes back the log and the meal', (t) async {
      phone(t);
      final s = await make(t, ai: claude);
      await open(t, MealPhotoScreen(day: today, slot: 'breakfast', words: true, said: 'peanut butter on toast'));
      await analyse(t);
      expect(find.text('Check the items'), findsOneWidget);
      expect(find.byKey(const Key('photoMealName')), findsNothing); // off unless asked
      await t.scrollUntilVisible(find.byKey(const Key('photoKeepMeal')), 300, scrollable: down());
      await t.tap(find.byKey(const Key('photoKeepMeal')));
      await t.pump();
      await t.scrollUntilVisible(find.byKey(const Key('photoMealName')), 300, scrollable: down());
      expect(fieldText(t, 'photoMealName'), 'Peanut butter on toast');
      await t.enterText(find.byKey(const Key('photoMealName')), 'PB toast');
      await t.pump();
      await tapSave(t);
      final l = await logged(t, s, today);
      expect(l.map((e) => e.name), ['peanut butter']); // the unsure jam stayed unticked
      expect(l.single.fiber, closeTo(1.8, 1e-9)); // the AI's fibre goes with it
      final m = await usual(t, s);
      expect(m.single.name, 'PB toast');
      expect(m.single.items.single.name, 'peanut butter');
      expect(find.textContaining('saved "PB toast" as a usual meal'), findsOneWidget);
      await t.tap(find.text('Undo'));
      await settle(t);
      expect(await logged(t, s, today), isEmpty);
      expect(await usual(t, s), isEmpty);
      await clear(t);
    });

    testWidgets('meal and day chips: Save goes to the picked meal and day; the photo note asks for grams', (t) async {
      phone(t);
      final s = await make(t, ai: claude);
      final old = addDays(today, -5);
      await open(t, MealPhotoScreen(day: old, slot: 'lunch', original: jpeg));
      await t.scrollUntilVisible(find.byKey(const Key('photoNote')), 300, scrollable: down());
      expect(find.text('Grams or what\'s in it (optional)'), findsOneWidget);
      await analyse(t);
      expect(find.text('Check the items'), findsOneWidget);
      await t.scrollUntilVisible(find.byKey(Key('photoDay_$old')), 300, scrollable: down());
      // starts as the screen was opened: lunch on that day
      expect(t.widget<ChoiceChip>(find.byKey(const Key('photoSlot_lunch'))).selected, isTrue);
      expect(t.widget<ChoiceChip>(find.byKey(Key('photoDay_$old'))).selected, isTrue);
      expect(find.byKey(Key('photoDay_$today')), findsOneWidget);
      await t.tap(find.byKey(const Key('photoSlot_dinner')));
      await t.pump();
      await t.scrollUntilVisible(find.byKey(Key('photoDay_$yesterday')), 300, scrollable: down());
      await t.tap(find.byKey(Key('photoDay_$yesterday')));
      await t.pump();
      expect(find.text('Save to dinner, yesterday'), findsOneWidget);
      await tapSave(t);
      expect(await logged(t, s, old), isEmpty);
      final l = await logged(t, s, yesterday);
      expect(l.single.slot, 'dinner');
      expect(l.single.source, 'photo');
      expect(await usual(t, s), isEmpty); // no usual meal unless asked
      await clear(t);
    });

    testWidgets('a row added by hand that is not in the food list needs its calories; one in the list uses its numbers', (t) async {
      phone(t);
      final s = await make(t, ai: claude);
      await open(t, MealPhotoScreen(day: today, slot: 'snack', words: true, said: 'peanut butter'));
      await analyse(t);
      await t.scrollUntilVisible(find.byKey(const Key('photoAddItem')), 300, scrollable: down());
      await t.tap(find.byKey(const Key('photoAddItem')));
      await t.pump();
      await t.scrollUntilVisible(find.byKey(const Key('photoItemName2')), 300, scrollable: down());
      await t.enterText(find.byKey(const Key('photoItemName2')), 'grandma cake');
      await t.pump();
      expect(find.byKey(const Key('photoItemKcal2')), findsOneWidget);
      await tapSave(t);
      expect(find.textContaining('grandma cake is not in the food list'), findsOneWidget);
      expect(await logged(t, s, today), isEmpty); // never a silent 0 kcal
      await noSnack(t);
      await t.scrollUntilVisible(find.byKey(const Key('photoItemKcal2')), -300, scrollable: down());
      await t.enterText(find.byKey(const Key('photoItemKcal2')), '350');
      await t.pump();
      await t.scrollUntilVisible(find.byKey(const Key('photoAddItem')), 300, scrollable: down());
      await t.tap(find.byKey(const Key('photoAddItem')));
      await t.pump();
      await t.scrollUntilVisible(find.byKey(const Key('photoItemName3')), 300, scrollable: down());
      await t.enterText(find.byKey(const Key('photoItemName3')), 'rice');
      await t.pump();
      expect(find.byKey(const Key('photoItemKcal3')), findsNothing); // in the food list: its numbers
      await tapSave(t);
      final l = await logged(t, s, today);
      expect(l.map((e) => e.name), ['peanut butter', 'grandma cake', 'rice']);
      expect(l[1].kcal, 350);
      expect(l[1].foodId, isNull);
      expect(l[2].foodId, 'b:2');
      expect(l[2].kcal, closeTo(130, .01));
      await clear(t);
    });

    testWidgets('TalkBack hears when the items are ready and when it fails; removing a row has Undo', (t) async {
      phone(t);
      await make(t, ai: claude);
      final heard = <String>[];
      final bm = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      bm.setMockDecodedMessageHandler<dynamic>(SystemChannels.accessibility, (m) async {
        heard.add('$m');
        return null;
      });
      addTearDown(() => bm.setMockDecodedMessageHandler<dynamic>(SystemChannels.accessibility, null));
      await open(t, MealPhotoScreen(day: today, slot: 'lunch', words: true, said: 'peanut butter and jam'));
      await analyse(t);
      expect(heard.where((m) => m.contains('Found 2 items')), isNotEmpty);
      await t.ensureVisible(find.byTooltip('Remove peanut butter'));
      await t.pump();
      await t.tap(find.byTooltip('Remove peanut butter'));
      await t.pump();
      expect(fieldText(t, 'photoItemName0'), 'jam');
      expect(find.byKey(const Key('photoItemName1')), findsNothing);
      expect(find.text('Removed peanut butter'), findsOneWidget);
      await settle(t); // the snack slides in before its Undo can be tapped
      await t.tap(find.text('Undo'));
      await settle(t);
      expect(fieldText(t, 'photoItemName0'), 'peanut butter');
      expect(fieldText(t, 'photoItemName1'), 'jam');
      await clear(t);
      // a failed answer is read out too
      await open(t, MealPhotoScreen(day: today, slot: 'lunch', words: true, said: 'soup'));
      analyseMealText = (c, w, {note, required key, required client, slot, modelChoice = ''}) async => MealPhotoResult.failed('The AI answer could not be read. Try again.');
      await analyse(t);
      expect(heard.where((m) => m.contains('could not be read')), isNotEmpty);
      await clear(t);
    });

    testWidgets('Type it in instead keeps what was said', (t) async {
      phone(t);
      await make(t, ai: claude);
      await open(t, MealPhotoScreen(day: today, slot: 'lunch', words: true, said: 'two  fried\neggs', blocked: cantReadWordsText));
      await t.tap(find.byKey(const Key('photoTypeInstead')));
      await settle(t);
      expect(fieldText(t, 'typeName'), 'two fried eggs');
      await clear(t);
    });
  });

  group('M5 check', () {
    const local = AiConfig(kind: AiKind.local, model: 'qwen-vl', baseUrl: 'http://192.168.1.20:8081');

    testWidgets('not set up: "Open Ask AI settings" opens them; back with a usable AI, the words screen is ready (nothing sent)', (t) async {
      phone(t);
      final s = await make(t, ai: const AiConfig(kind: AiKind.onDevice, model: 'lfm2.5-1.2b-instruct'));
      var opened = 0, sent = 0;
      openAskAiSettings = (c, st) async {
        opened++;
      };
      analyseMealText = (c, w, {note, required key, required client, slot, modelChoice = ''}) async {
        sent++;
        return MealPhotoResult.failed('x');
      };
      await t.pumpWidget(host(MealPhotoScreen(day: today, slot: 'lunch', words: true, said: 'two eggs', blocked: cantReadWordsText)));
      await settle(t);
      expect(find.byKey(const Key('photoTypeInstead')), findsOneWidget);
      await t.tap(find.byKey(const Key('photoOpenAiSettings')));
      await settle(t);
      expect(opened, 1);
      // nothing changed in Settings: still says why, button still there
      expect(find.text(cantReadWordsText), findsOneWidget);
      expect(find.byKey(const Key('photoOpenAiSettings')), findsOneWidget);
      // set up an own server, come back
      await t.runAsync(() => s.saveSettings(s.settings.copyWith(aiOn: true, ai: local)));
      await t.tap(find.byKey(const Key('photoOpenAiSettings')));
      await settle(t);
      expect(opened, 2);
      expect(find.byKey(const Key('wordsText')), findsOneWidget);
      expect(find.text('This is exactly what will be sent'), findsOneWidget);
      expect(sent, 0, reason: 'only the Analyze tap sends');
      await clear(t);
    });

    testWidgets('photo not set up: after Settings, the photo is taken from here and goes to the send preview with its whole-send cost', (t) async {
      phone(t);
      final s = await make(t);
      final jpeg = Uint8List.fromList(img.encodeJpg(img.Image(width: 40, height: 30)..clear(img.ColorRgb8(200, 160, 90))));
      var sent = 0;
      openAskAiSettings = (c, st) async {};
      prepareMealPhotoForSend = (b) async => b;
      pickMealPhoto = () async => PickedMealPhoto(jpeg, null);
      analyseMealPhoto = (c, j, {note, required key, required client, slot, modelChoice = ''}) async {
        sent++;
        return MealPhotoResult.failed('x');
      };
      final why = await photoBlocker(s);
      expect(why, contains('need Ask AI'));
      await t.pumpWidget(host(MealPhotoScreen(day: today, slot: 'lunch', blocked: why)));
      await settle(t);
      await t.runAsync(() => s.saveSettings(s.settings.copyWith(aiOn: true, ai: local)));
      await t.tap(find.byKey(const Key('photoOpenAiSettings')));
      await settle(t);
      expect(find.text('Ask AI is ready.'), findsOneWidget);
      await t.tap(find.byKey(const Key('photoPickNow')));
      await settle(t);
      expect(find.text('This is exactly what will be sent'), findsOneWidget);
      expect(find.text('This send (1 photo): free, your own server'), findsOneWidget);
      expect(sent, 0);
      await clear(t);
    });
  });

  group('large text (200 %)', () {
    Future<void> big(WidgetTester t, Widget w, {bool scaffold = false}) async {
      await t.pumpWidget(host(w, scale: 2, scaffold: scaffold));
      await settle(t);
      expect(t.takeException(), isNull, reason: '$w');
      await clear(t);
    }

    testWidgets('every Meal Plan screen lays out with no overflow', (t) async {
      phone(t);
      final s = await make(t, ai: const AiConfig(kind: AiKind.claude, model: 'claude-opus-5-5'));
      await log(t, s, [chicken(today), chicken(today, slot: 'breakfast', grams: 2000), chicken(yesterday)]);
      await big(t, const FoodTodayCard(), scaffold: true);
      await big(t, const MealPlanScreen());
      await big(t, MealDayScreen(day: today));
      for (var tab = 0; tab < 4; tab++) {
        await big(t, MealAddScreen(day: today, tab: tab));
      }
      await big(t, const MealSetupScreen());
      await big(t, MealPhotoScreen(day: today, slot: 'lunch', blocked: 'Meal photos need Ask AI.'));
      prepareMealPhotoForSend = (b) async => b;
      analyseMealPhoto = (c, j, {note, required key, required client, slot, modelChoice = ''}) async => MealPhotoResult(status: MealPhotoStatus.ok, items: const [
            MealPhotoItem(name: 'chicken breast with a long name of several words', grams: 150, kcal100: 170, p100: 30, c100: 0, f100: 4, kcal: 255, p: 45, c: 0, f: 6, confidence: .3, measure: '1 breast'),
          ], questions: const [
            MealQuestion('Was it cooked in oil or butter?', ['Yes, oil', 'Yes, butter', 'No'], '', 80),
          ]);
      final jpeg = Uint8List.fromList(img.encodeJpg(img.Image(width: 40, height: 30)));
      await t.pumpWidget(host(MealPhotoScreen(day: today, slot: 'lunch', original: jpeg), scale: 2));
      await settle(t);
      expect(t.takeException(), isNull);
      await t.scrollUntilVisible(find.byKey(const Key('photoAnalyze')), 300, scrollable: down());
      await t.tap(find.byKey(const Key('photoAnalyze')));
      await settle(t);
      expect(find.text('Check the items'), findsOneWidget);
      expect(t.takeException(), isNull);
      await clear(t);
    });
  });

  group('M4 home', () {
    testWidgets('Again row: hidden with nothing yet; a recent food and a usual meal are one tap to the meal for now, with Undo', (t) async {
      phone(t);
      final s = await make(t);
      await t.pumpWidget(host(const MealPlanScreen()));
      await settle(t);
      expect(find.byKey(const Key('againRow')), findsNothing);
      await clear(t);
      await log(t, s, [chicken(yesterday)]);
      late SavedMeal m;
      await t.runAsync(() async => m = await s.repo.meals.saveMealFrom('Lunch box', yesterday));
      s.foodChanged();
      await t.pumpWidget(host(const MealPlanScreen()));
      await settle(t);
      await t.scrollUntilVisible(find.byKey(const Key('againRow')), 300, scrollable: down());
      expect(find.byKey(const Key('againRow')), findsOneWidget);
      // a recent food
      await t.ensureVisible(find.byKey(const Key('again_recent_0')));
      await t.tap(find.byKey(const Key('again_recent_0')));
      await settle(t);
      var l = await logged(t, s, today);
      expect(l.length, 1);
      expect(l.single.source, 'recent');
      expect(l.single.slot, slotNow());
      await t.tap(find.text('Undo'));
      await settle(t);
      expect(await logged(t, s, today), isEmpty);
      // a usual (saved) meal
      await t.ensureVisible(find.byKey(Key('again_meal_${m.id}')));
      await t.tap(find.byKey(Key('again_meal_${m.id}')));
      await settle(t);
      l = await logged(t, s, today);
      expect(l.length, 1);
      expect(l.single.source, 'saved');
      await t.tap(find.text('Undo'));
      await settle(t);
      expect(await logged(t, s, today), isEmpty);
      await clear(t);
    });

    testWidgets('search: nothing found offers "Say it" with the words searched for', (t) async {
      phone(t);
      await make(t, ai: const AiConfig(kind: AiKind.claude, model: 'claude-opus-5-5'));
      await t.pumpWidget(host(MealAddScreen(day: today, slot: 'dinner')));
      await settle(t);
      await t.enterText(find.byKey(const Key('foodSearch')), 'zzqx pie');
      await settle(t);
      expect(find.text('Say it: "zzqx pie"'), findsOneWidget);
      await t.tap(find.byKey(const Key('searchSayIt')));
      await settle(t);
      final w = t.widget<MealPhotoScreen>(find.byType(MealPhotoScreen));
      expect(w.words, isTrue);
      expect(w.said, 'zzqx pie');
      expect(w.slot, 'dinner');
      await clear(t);
    });

    testWidgets('type it in: a name with no numbers asks the AI instead of logging 0 kcal; a number brings Add back', (t) async {
      phone(t);
      final s = await make(t, ai: const AiConfig(kind: AiKind.claude, model: 'claude-opus-5-5'));
      await t.pumpWidget(host(MealAddScreen(day: today, slot: 'lunch', tab: 3)));
      await settle(t);
      await t.enterText(find.byKey(const Key('typeName')), 'Soup');
      await t.enterText(find.byKey(const Key('typeGrams')), '300');
      await t.pump();
      expect(find.byKey(const Key('typeAdd')), findsNothing);
      expect(find.byKey(const Key('typeAskAi')), findsOneWidget);
      // protein alone is a number: plain Add is back
      await t.enterText(find.byKey(const Key('typeP')), '10');
      await t.pump();
      expect(find.byKey(const Key('typeAdd')), findsOneWidget);
      expect(find.byKey(const Key('typeAskAi')), findsNothing);
      await t.enterText(find.byKey(const Key('typeP')), '');
      await t.pump();
      await t.tap(find.byKey(const Key('typeAskAi')));
      await settle(t);
      final w = t.widget<MealPhotoScreen>(find.byType(MealPhotoScreen));
      expect(w.words, isTrue);
      expect(w.said, 'Soup, 300 g');
      expect(w.slot, 'lunch');
      expect(await logged(t, s, today), isEmpty); // nothing logged at 0 kcal
      await clear(t);
    });

    testWidgets('edit sheet: Again today logs a copy today; a day chip moves the entry; both with Undo', (t) async {
      phone(t);
      final s = await make(t);
      await log(t, s, [chicken(yesterday)]);
      await t.pumpWidget(host(MealDayScreen(day: yesterday)));
      await settle(t);
      await t.tap(find.text('Chicken breast, roasted'));
      await settle(t);
      await t.ensureVisible(find.byKey(const Key('entryAgain')));
      await t.tap(find.byKey(const Key('entryAgain')));
      await settle(t);
      var l = await logged(t, s, today);
      expect(l.length, 1);
      expect(l.single.slot, 'lunch');
      expect(l.single.source, 'copy');
      expect((await logged(t, s, yesterday)).length, 1);
      await t.tap(find.text('Undo'));
      await settle(t);
      expect(await logged(t, s, today), isEmpty);
      // move it to today
      await t.tap(find.text('Chicken breast, roasted'));
      await settle(t);
      await t.ensureVisible(find.byKey(Key('entryDay_$today')));
      await t.tap(find.byKey(Key('entryDay_$today')));
      await t.pump();
      await t.ensureVisible(find.byKey(const Key('entrySave')));
      await t.tap(find.byKey(const Key('entrySave')));
      await settle(t);
      expect(await logged(t, s, yesterday), isEmpty);
      l = await logged(t, s, today);
      expect(l.length, 1);
      expect(l.single.grams, 150);
      expect(find.text('Moved Chicken breast, roasted to today'), findsOneWidget);
      await t.tap(find.text('Undo'));
      await settle(t);
      expect((await logged(t, s, yesterday)).length, 1);
      expect(await logged(t, s, today), isEmpty);
      await clear(t);
    });

    testWidgets('each meal shows its protein next to its calories; hidden numbers hide both', (t) async {
      phone(t);
      final s = await make(t);
      await log(t, s, [chicken(today)]);
      await t.pumpWidget(host(MealDayScreen(day: today)));
      await settle(t);
      expect(t.widget<Text>(find.byKey(const Key('slotProtein_lunch'))).data, '47 g protein');
      expect(find.byKey(const Key('slotProtein_dinner')), findsNothing); // nothing eaten there
      await clear(t);
      await t.runAsync(() => s.saveSettings(s.settings.copyWith(mealHide: true)));
      await t.pumpWidget(host(MealDayScreen(day: today)));
      await settle(t);
      expect(find.byKey(const Key('slotProtein_lunch')), findsNothing);
      expect(find.textContaining('protein'), findsNothing);
      await clear(t);
    });

    testWidgets('large text: the protein / carbs / fat boxes take the full width (type tab and edit sheet)', (t) async {
      phone(t);
      final s = await make(t);
      await t.pumpWidget(host(MealAddScreen(day: today, slot: 'lunch', tab: 3), scale: 2));
      await settle(t);
      expect(t.takeException(), isNull);
      expect(t.getSize(find.byKey(const Key('typeP'))).width, t.getSize(find.byKey(const Key('typeKcal'))).width);
      await clear(t);
      await t.pumpWidget(host(MealAddScreen(day: today, slot: 'lunch', tab: 3)));
      await settle(t);
      expect(t.getSize(find.byKey(const Key('typeP'))).width, 110);
      await clear(t);
      await log(t, s, [chicken(today)]);
      await t.pumpWidget(host(MealDayScreen(day: today), scale: 2));
      await settle(t);
      await t.scrollUntilVisible(find.text('Chicken breast, roasted'), 300, scrollable: down());
      await settle(t);
      await t.tap(find.text('Chicken breast, roasted'));
      await settle(t);
      expect(t.takeException(), isNull);
      expect(find.byKey(const Key('entryAgain')), findsOneWidget);
      await clear(t);
    });
  });

  testWidgets('tablet rail: the Meal Plan item opens the home', (t) async {
    phone(t);
    final s = await make(t);
    await t.pumpWidget(host(WideHome(tab: 0, beside: 1, twoPanes: false, page: (i) => Text('page $i'), onTab: (_) {}, onBeside: (_) {}, railTrailing: MealRailItem(s: s))));
    await settle(t);
    await t.tap(find.byKey(const Key('railMealPlan')));
    await settle(t);
    expect(find.text('Meal Plan'), findsOneWidget);
    await clear(t);
  });
}
