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
import 'package:workout/meals/ui/meal_photo_screen.dart';
import 'package:workout/meals/ui/meal_ui.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/theme.dart';
import 'package:workout/ui/widgets.dart' show Dim;

/// Meal Plan M3 privacy fixes on the photo screen: "Ask again" and "Try again" go back through the
/// send preview, any error ends on the problem stage, Save logs once on a double tap; and the
/// camera's own cache copy is deleted after it is read.
void main() {
  sqfliteFfiInit();
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (c) async => null);
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  final foods = FoodList.of([
    Food(id: '1', name: 'Chicken breast, roasted', alt: const ['chicken'], kcal100: 165, p100: 31, c100: 0, f100: 3.6, portions: const [Portion('typical portion', 120)], source: 'fndds', rank: 50),
  ]);
  loadFoodList = () async => foods;
  final man = Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg, age: 35, bodyKg: 80, heightCm: 180, sex: 'm');
  final today = dayKey(DateTime.now());
  final jpeg = Uint8List.fromList(img.encodeJpg(img.Image(width: 40, height: 30)..clear(img.ColorRgb8(200, 160, 90))));
  const claude = AiConfig(kind: AiKind.claude, model: 'claude-opus-5-5');
  MealPhotoResult answer() => MealPhotoResult(status: MealPhotoStatus.ok, items: const [
        MealPhotoItem(name: 'chicken breast', grams: 150, kcal100: 170, p100: 30, c100: 0, f100: 4, kcal: 255, p: 45, c: 0, f: 6, confidence: .8, measure: '1 breast'),
      ], questions: const [
        MealQuestion('Was it cooked in oil?', ['Yes', 'No'], 'chicken breast', 80),
      ]);

  Future<AppState> make(WidgetTester t) async {
    final dir = Directory.systemTemp.createTempSync('m3p');
    late AppState s;
    await t.runAsync(() async {
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(man);
      await s.makeBuiltInPlan();
      await s.saveSettings(s.settings.copyWith(mealsOn: true, mealsOffered: true, aiOn: true, ai: claude));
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

  Widget host(Widget child) => MaterialApp(theme: buildTheme(), home: child);

  Future<List<MealEntry>> logged(WidgetTester t, AppState s, String day) async {
    late List<MealEntry> l;
    await t.runAsync(() async => l = await s.repo.meals.day(day));
    return l;
  }

  Future<void> clear(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await settle(t, 3);
  }

  Future<void> analyze(WidgetTester t) async {
    await t.scrollUntilVisible(find.byKey(const Key('photoAnalyze')), 300, scrollable: down());
    await t.tap(find.byKey(const Key('photoAnalyze')));
    await settle(t);
  }

  setUp(() {
    prepareMealPhotoForSend = (b) async => jpeg;
  });

  testWidgets('"Ask again with my answers" goes back to the send preview; only Analyze sends', (t) async {
    phone(t);
    await make(t);
    var sent = 0;
    String? noteSent;
    analyseMealPhoto = (c, j, {note, required key, required client, slot, modelChoice = ''}) async {
      sent++;
      noteSent = note;
      return answer();
    };
    await t.pumpWidget(host(MealPhotoScreen(day: today, slot: 'dinner', original: jpeg)));
    await settle(t);
    await analyze(t);
    expect(sent, 1);
    expect(find.text('Check the items'), findsOneWidget);
    await t.tap(find.text('Yes'));
    await t.pump();
    await t.scrollUntilVisible(find.byKey(const Key('photoAskAgain')), 300, scrollable: down());
    await t.tap(find.byKey(const Key('photoAskAgain')));
    await settle(t);
    expect(sent, 1, reason: 'nothing is sent from the review');
    expect(find.text('This is exactly what will be sent'), findsOneWidget);
    await t.scrollUntilVisible(find.textContaining('Was it cooked in oil? Yes'), 300, scrollable: down()); // below the photo rows
    expect(find.textContaining('Was it cooked in oil? Yes'), findsWidgets, reason: 'the preview shows the answers that will be sent');
    // back to the items without sending
    await t.scrollUntilVisible(find.byKey(const Key('photoBackToItems')), 300, scrollable: down());
    await t.tap(find.byKey(const Key('photoBackToItems')));
    await settle(t);
    expect(find.text('Check the items'), findsOneWidget);
    expect(sent, 1);
    await t.scrollUntilVisible(find.byKey(const Key('photoAskAgain')), 300, scrollable: down());
    await t.tap(find.byKey(const Key('photoAskAgain')));
    await settle(t);
    await analyze(t);
    expect(sent, 2);
    expect(noteSent, contains('Was it cooked in oil? Yes'));
    await clear(t);
  });

  testWidgets('a thrown non-AI error (bad server address) ends on the problem stage; Try again goes to the preview', (t) async {
    phone(t);
    await make(t);
    var sent = 0;
    analyseMealPhoto = (c, j, {note, required key, required client, slot, modelChoice = ''}) async {
      sent++;
      throw const FormatException('Invalid port');
    };
    await t.pumpWidget(host(MealPhotoScreen(day: today, slot: 'lunch', original: jpeg)));
    await settle(t);
    await analyze(t);
    expect(sent, 1);
    expect(find.byType(CircularProgressIndicator), findsNothing, reason: 'no endless spinner');
    expect(find.textContaining('could not be sent'), findsOneWidget);
    await t.tap(find.byKey(const Key('photoTryAgain')));
    await settle(t);
    expect(find.text('This is exactly what will be sent'), findsOneWidget);
    expect(sent, 1, reason: 'Try again does not send by itself');
    await clear(t);
  });

  testWidgets('an unreadable answer shows the problem; Try again goes through the preview', (t) async {
    phone(t);
    await make(t);
    var sent = 0;
    analyseMealPhoto = (c, j, {note, required key, required client, slot, modelChoice = ''}) async {
      sent++;
      return MealPhotoResult.failed('The AI answer could not be read. Try again.');
    };
    await t.pumpWidget(host(MealPhotoScreen(day: today, slot: 'lunch', original: jpeg)));
    await settle(t);
    await analyze(t);
    expect(find.textContaining('could not be read'), findsOneWidget);
    await t.tap(find.byKey(const Key('photoTryAgain')));
    await settle(t);
    await t.scrollUntilVisible(find.byKey(const Key('photoAnalyze')), 300, scrollable: down()); // the preview is a lazy list
    expect(find.byKey(const Key('photoAnalyze')), findsOneWidget);
    expect(sent, 1);
    await clear(t);
  });

  testWidgets('a double tap on Save logs the meal once', (t) async {
    phone(t);
    final s = await make(t);
    analyseMealPhoto = (c, j, {note, required key, required client, slot, modelChoice = ''}) async => answer();
    await t.pumpWidget(host(MealPhotoScreen(day: today, slot: 'dinner', original: jpeg)));
    await settle(t);
    await analyze(t);
    await t.scrollUntilVisible(find.byKey(const Key('photoSave')), 300, scrollable: down());
    await t.tap(find.byKey(const Key('photoSave')));
    await t.tap(find.byKey(const Key('photoSave')), warnIfMissed: false);
    await settle(t);
    expect(await logged(t, s, today), hasLength(1));
    await clear(t);
  });

  group('M5 check', () {
    Finder inBar(String key) => find.descendant(of: find.byKey(const Key('photoBar')), matching: find.byKey(Key(key)));

    testWidgets('up to 3 photos in one send: every photo shown, each with its cost, the whole send costed; one Analyze sends them all', (t) async {
      phone(t);
      await make(t);
      var sent = 0;
      List<Uint8List>? got;
      analyseMealPhoto = (c, j, {note, required key, required client, slot, modelChoice = ''}) async {
        sent++;
        got = j;
        return answer();
      };
      var picked = 0;
      pickMealPhoto = () async {
        picked++;
        return PickedMealPhoto(jpeg, null);
      };
      takeMealPhoto = () async => PickedMealPhoto(jpeg, null);
      await t.pumpWidget(host(MealPhotoScreen(day: today, slot: 'lunch', original: jpeg)));
      await settle(t);
      expect(t.widget<Dim>(find.byKey(const Key('photoSendCost'))).text, 'This send (1 photo): about 3.4 US cents in all');
      await t.scrollUntilVisible(find.byKey(const Key('photoAddGallery')), 300, scrollable: down());
      await t.tap(find.byKey(const Key('photoAddGallery')));
      await settle(t);
      expect(picked, 1);
      expect(sent, 0, reason: 'adding a photo sends nothing');
      expect(find.byKey(const Key('photoShown1')), findsOneWidget);
      expect(find.textContaining('about 3.4 US cents per photo'), findsWidgets); // the cost line per photo
      expect(t.widget<Dim>(find.byKey(const Key('photoSendCost'))).text, 'This send (2 photos): about 4.4 US cents in all');
      expect(find.textContaining('Meal photos (2): all of one meal'), findsOneWidget); // the text sent says so
      await t.scrollUntilVisible(find.byKey(const Key('photoAddCamera')), 300, scrollable: down());
      await t.tap(find.byKey(const Key('photoAddCamera')));
      await settle(t);
      expect(find.byKey(const Key('photoShown2')), findsOneWidget);
      expect(find.byKey(const Key('photoAddCamera')), findsNothing, reason: 'at most 3 photos');
      expect(t.widget<Dim>(find.byKey(const Key('photoSendCost'))).text, 'This send (3 photos): about 5.5 US cents in all');
      // one taken out again
      await t.scrollUntilVisible(find.byKey(const Key('photoRemove2')), -300, scrollable: down());
      await t.tap(find.byKey(const Key('photoRemove2')));
      await t.pump();
      expect(find.byKey(const Key('photoShown2')), findsNothing);
      expect(t.widget<Dim>(find.byKey(const Key('photoSendCost'))).text, 'This send (2 photos): about 4.4 US cents in all');
      // Analyze is in the fixed bar: no scrolling needed
      expect(inBar('photoAnalyze').hitTestable(), findsOneWidget);
      await t.tap(find.byKey(const Key('photoAnalyze')));
      await settle(t);
      expect(sent, 1);
      expect(got, hasLength(2));
      await clear(t);
    });

    testWidgets('Save stays fixed at the bottom of the check screen; "Asking" is read out; basis and notes shown and kept', (t) async {
      phone(t);
      final s = await make(t);
      final heard = <String>[];
      final bm = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      bm.setMockDecodedMessageHandler<dynamic>(SystemChannels.accessibility, (m) async {
        heard.add('$m');
        return null;
      });
      addTearDown(() => bm.setMockDecodedMessageHandler<dynamic>(SystemChannels.accessibility, null));
      analyseMealPhoto = (c, j, {note, required key, required client, slot, modelChoice = ''}) async => MealPhotoResult(status: MealPhotoStatus.ok, items: const [
            MealPhotoItem(name: 'protein bar', grams: 60, kcal100: 350, p100: 33, c100: 35, f100: 8, kcal: 210, p: 19.8, c: 21, f: 4.8, confidence: .9, basis: 'Brand label values', notes: 'Label seen in the photo'),
            MealPhotoItem(name: 'apple', grams: 150, kcal100: 52, p100: .3, c100: 14, f100: .2, kcal: 78, p: .45, c: 21, f: .3, confidence: .8),
            MealPhotoItem(name: 'yoghurt', grams: 150, kcal100: 60, p100: 10, c100: 4, f100: .2, kcal: 90, p: 15, c: 6, f: .3, confidence: .8),
            MealPhotoItem(name: 'granola', grams: 50, kcal100: 450, p100: 10, c100: 60, f100: 18, kcal: 225, p: 5, c: 30, f: 9, confidence: .8),
          ]);
      await t.pumpWidget(host(MealPhotoScreen(day: today, slot: 'breakfast', original: jpeg)));
      await settle(t);
      await t.tap(find.byKey(const Key('photoAnalyze')));
      await settle(t);
      expect(heard.where((m) => m.contains('Asking api.anthropic.com')), isNotEmpty);
      expect(find.text('Check the items'), findsOneWidget);
      expect(find.text('The AI assumed: Brand label values'), findsOneWidget);
      expect(find.text('AI note: Label seen in the photo'), findsOneWidget);
      expect(find.byKey(const Key('photoItemBasis1')), findsNothing); // nothing to show for the apple
      // four items: Save is still on screen without a scroll
      expect(inBar('photoSave').hitTestable(), findsOneWidget);
      await t.tap(find.byKey(const Key('photoSave')));
      await settle(t);
      final l = await logged(t, s, today);
      expect(l, hasLength(4));
      final bar = l.firstWhere((e) => e.name == 'protein bar');
      expect(bar.extra['ai_basis'], 'Brand label values');
      expect(bar.extra['ai_notes'], 'Label seen in the photo');
      expect(l.firstWhere((e) => e.name == 'apple').extra.containsKey('ai_basis'), isFalse);
      await clear(t);
    });

    testWidgets('an item with calories but no grams keeps its calories once an amount is typed (never 0 kcal)', (t) async {
      phone(t);
      final s = await make(t);
      analyseMealPhoto = (c, j, {note, required key, required client, slot, modelChoice = ''}) async => MealPhotoResult(status: MealPhotoStatus.ok, items: const [
            MealPhotoItem(name: 'cafe muffin', grams: 0, kcal100: 0, p100: 0, c100: 0, f100: 0, kcal: 420, p: 6, c: 55, f: 20, confidence: .6, flags: {MealFlag.portion}),
          ]);
      await t.pumpWidget(host(MealPhotoScreen(day: today, slot: 'snack', original: jpeg)));
      await settle(t);
      await t.tap(find.byKey(const Key('photoAnalyze')));
      await settle(t);
      expect(find.textContaining('numbers for the whole portion'), findsOneWidget);
      await t.enterText(find.byKey(const Key('photoItemGrams0')), '110');
      await t.pump();
      await t.tap(find.byKey(const Key('photoSave')));
      await settle(t);
      final l = await logged(t, s, today);
      expect(l.single.kcal, 420);
      expect(l.single.grams, 110);
      expect(l.single.p, 6);
      await clear(t);
    });
  });

  group('camera copy', () {
    test('the camera\'s cache file is deleted once its bytes are read', () async {
      final dir = Directory.systemTemp.createTempSync('m3cam');
      final f = File('${dir.path}/image_picker_123.jpg')..writeAsBytesSync(jpeg);
      final got = await readCameraCopy(f.readAsBytes, f.path);
      expect(got.bytes, jpeg);
      expect(got.path, isNull);
      expect(f.existsSync(), isFalse);
    });

    test('it is deleted even when reading fails, and a missing file is no error', () async {
      final dir = Directory.systemTemp.createTempSync('m3cam2');
      final f = File('${dir.path}/image_picker_456.jpg')..writeAsBytesSync(jpeg);
      await expectLater(readCameraCopy(() async => throw const FileSystemException('gone'), f.path), throwsA(isA<FileSystemException>()));
      expect(f.existsSync(), isFalse);
      final again = await readCameraCopy(() async => Uint8List.fromList([1, 2, 3]), f.path);
      expect(again.bytes, [1, 2, 3]);
    });
  });
}
