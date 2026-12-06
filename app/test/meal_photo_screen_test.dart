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
