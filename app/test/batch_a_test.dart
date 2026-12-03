import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/explain.dart';
import 'package:workout/domain/progression.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/main.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/services/notify.dart';
import 'package:workout/services/sounds.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/log_screen.dart';
import 'package:workout/ui/settings_screen.dart';
import 'package:workout/ui/theme.dart';

/// Batch A of "do them all" (user 2026-12-03, work/BRIEF-ALL-2026-12-03.md): held bugs 9 and 14,
/// the old rest_timer channel, and improvements #2, #12, #13 and the #17 leftovers.
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());

  /// A one-day plan of [items], one finished workout (every set at 50 kg × 8), then today's
  /// workout started with no sets yet. The weight card is off.
  Future<AppState> make(WidgetTester t, List<PlanItem> items, {bool start = true}) async {
    final dir = Directory.systemTemp.createTempSync('batch_a');
    late AppState s;
    await t.runAsync(() async {
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg));
      await s.saveSettings(s.settings.copyWith(askWeight: false));
      await s.usePlan(Plan(name: 'Test', source: 'mine', days: [PlanDay(name: 'A', items: items)]));
      await s.startWorkout();
      for (final it in s.session!.day.items) {
        for (var i = 0; i < it.sets; i++) {
          await s.repo.logSet(s.session!.id, it.exerciseId, 50, 8, slot: liftKey(it));
        }
      }
      await s.finishWorkout();
      if (start) await s.startWorkout();
    });
    return s;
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
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: LogScreen(s: s)));
    await settle(t);
  }

  Future<void> close(WidgetTester t, AppState s) async {
    s.stopRest();
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  }

  const bench = PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 8, repHigh: 10, restSec: 90);

  test('bug 9: the dark rest screen is on by default (the screen is kept on by default too); a stored off stays off', () {
    const d = Settings();
    expect(d.keepAwake, isTrue);
    expect(d.dimRest, isTrue);
    expect(Settings.fromJson(const {}).dimRest, isTrue, reason: 'an old settings file without the key gets the new default');
    expect(Settings.fromJson(const {'dimRest': false}).dimRest, isFalse, reason: 'a stored choice is kept');
  });

  testWidgets('bug 14: Simple mode shows the warm-up card, like the warm-up switch says', (t) async {
    final s = await make(t, [bench]);
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(simple: true, warmups: true)));
    await open(t, s);
    expect(find.text('Warm-up first (about 5 min)'), findsOneWidget);
    await close(t, s);
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(warmups: false)));
    await open(t, s);
    expect(find.text('Warm-up first (about 5 min)'), findsNothing, reason: 'the switch still turns it off');
    await close(t, s);
  });

  testWidgets('the old rest_timer notification channel is removed at start (user yes, 12-03)', (t) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    const ch = MethodChannel('dexterous.com/flutter/local_notifications');
    final calls = <MethodCall>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(ch, (c) async {
      calls.add(c);
      return c.method == 'initialize' ? true : null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(ch, null));
    await Notifier().init();
    final del = [for (final c in calls) if (c.method == 'deleteNotificationChannel') c.arguments];
    expect(del, ['rest_timer']);
    expect(Notifier.oldChannels, isNot(contains(const RestAlert().channel)), reason: 'never the channel in use');
  });

  test('#2: reward and timer sounds duck the music for a moment instead of pausing it', () {
    final a = Sounds.duck.android;
    expect(a.audioFocus, AndroidAudioFocus.gainTransientMayDuck);
    expect(a.usageType, AndroidUsageType.assistanceSonification);
    expect(a.contentType, AndroidContentType.sonification);
    // every sound goes through Sounds.play, and that plays with the ducking context
    final src = File('lib/services/sounds.dart').readAsStringSync();
    expect(RegExp(r'\.play\(').allMatches(src).length, 1);
    expect(src, contains('ctx: duck'));
    for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
      expect(f.readAsStringSync().contains('AudioPlayer('), f.path.endsWith('sounds.dart'), reason: '${f.path}: one player, in Sounds');
    }
  });

  /// Settings on a phone-sized screen; [section] opened when given.
  Future<void> settings(WidgetTester t, AppState s, [String? section]) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    await t.pumpWidget(const SizedBox()); // a fresh navigator each time
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: SettingsScreen(s: s))));
    await settle(t);
    if (section == null) return;
    await t.tap(find.text(section));
    await settle(t);
  }

  testWidgets('#12: Settings "Progress" is now "Progression"; tips, charts and badges sit in Display', (t) async {
    final s = await make(t, [bench], start: false);
    await settings(t, s);
    expect(find.text('Progression'), findsOneWidget);
    expect(find.text('Display'), findsOneWidget);
    expect(find.text('Progress'), findsNothing);
    await settings(t, s, 'Display');
    for (final row in ['Tip of the day on Today', 'Smooth chart lines', 'A dot on every workout', 'Badges and levels']) {
      expect(find.text(row), findsOneWidget, reason: row);
    }
    await t.tap(find.text('Badges and levels'));
    await settle(t);
    expect(s.settings.badges, isFalse);
    await settings(t, s, 'Progression');
    expect(find.text('How the weight goes up'), findsOneWidget);
    expect(find.text('Tip of the day on Today'), findsNothing);
    expect(find.text('Smooth chart lines'), findsNothing);
    // the old name still finds it
    await settings(t, s);
    await t.enterText(find.byType(TextField).first, 'progress');
    await settle(t, 3);
    expect(find.text('Progression'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('#13: one switch puts the reminders on the training weekdays, and they follow those days', (t) async {
    final s = await make(t, [bench], start: false);
    await settings(t, s, 'Reminders');
    final sw = find.byKey(const Key('remindTrainingDays'));
    expect(t.widget<SwitchListTile>(sw).onChanged, isNull, reason: 'no set weekdays yet: nothing to follow');
    await t.runAsync(() => s.saveProfile(s.profile!.copyWith(weekdays: [5, 1, 3], days: 3)));
    await settings(t, s, 'Reminders');
    expect(t.widget<SwitchListTile>(sw).value, isFalse);
    await t.tap(sw);
    await settle(t);
    expect(s.settings.remindDays, [1, 3, 5]);
    expect(s.remindOnTrainingDays, isTrue);
    // new training days: the reminders move with them
    await t.runAsync(() => s.saveProfile(s.profile!.copyWith(weekdays: [2, 4], days: 2)));
    expect(s.settings.remindDays, [2, 4]);
    // days picked by hand stay as picked
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(remindDays: [6])));
    await t.runAsync(() => s.saveProfile(s.profile!.copyWith(weekdays: [1, 2], days: 2)));
    expect(s.settings.remindDays, [6]);
    expect(s.remindOnTrainingDays, isFalse);
    await settings(t, s, 'Reminders');
    await t.tap(sw);
    await settle(t);
    expect(s.settings.remindDays, [1, 2]);
    await t.tap(sw);
    await settle(t);
    expect(s.settings.remindDays, isEmpty, reason: 'off = no reminders');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('#17: the morning weigh-in reminder is also in Settings → Reminders, and search finds it there', (t) async {
    final s = await make(t, [bench], start: false);
    await settings(t, s);
    await t.enterText(find.byType(TextField).first, 'weigh-in');
    await settle(t, 3);
    expect(find.text('Reminders'), findsOneWidget);
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(weighAt: 7 * 60 + 30)));
    await settings(t, s, 'Reminders');
    final sw = find.byKey(const Key('weighInReminder'));
    await t.scrollUntilVisible(sw, 150, scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).last);
    expect(t.widget<SwitchListTile>(sw).value, isTrue);
    expect(find.textContaining('Every day at 7:30'), findsOneWidget);
    await t.tap(sw);
    await settle(t);
    expect(s.settings.weighAt, -1);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  Future<void> home(WidgetTester t, AppState s) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    await t.pumpWidget(const SizedBox());
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Home(s: s)));
    await settle(t);
  }

  testWidgets('#17: a running workout opens straight away when the app starts (its own switch, on by default)', (t) async {
    final s = await make(t, [bench]);
    expect(s.settings.openWorkout, isTrue);
    await home(t, s);
    expect(find.byType(LogScreen), findsOneWidget);
    await close(t, s);
    // switched off: the app starts on Today
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(openWorkout: false)));
    await home(t, s);
    expect(find.byType(LogScreen), findsNothing);
    await close(t, s);
    // no workout running: Today as always
    await t.runAsync(() async {
      await s.saveSettings(s.settings.copyWith(openWorkout: true));
      await s.finishWorkout();
    });
    await home(t, s);
    expect(find.byType(LogScreen), findsNothing);
    await close(t, s);
  });

  test('#17: in Simple mode a Why? text that names a hidden setting says it is shown when Simple mode is off', () {
    final e = lib.byId('bench_press')!;
    String rest(bool simple) => restWhy(e, bench, smart: true, planRest: 90, simple: simple);
    expect(rest(true), contains('Ask "how was that set?" in Settings → Workout, shown when Simple mode is off'));
    expect(rest(false), isNot(contains('Simple mode')));
    const r = ProgressRules(effort: true, scheme: {'bench_press': 'waves'});
    List<(String, String)> rules(bool simple) => rulesText(r, deloadEvery: 0, climb: false, u: Unit.kg, simple: simple);
    String body(bool simple, String head) => rules(simple).firstWhere((x) => x.$1 == head || x.$1.startsWith(head)).$2;
    expect(body(true, 'When you miss'), contains('Drop the weight after, shown when Simple mode is off'));
    expect(body(false, 'When you miss'), contains('(Settings → Progression → Drop the weight after)'));
    expect(body(true, 'When the weight goes up'), contains('Effort taps change the jump, shown when Simple mode is off'));
    // Batch C shows the per-lift picker in Simple mode too, so it is no longer marked hidden.
    expect(body(true, 'Your way'), allOf(contains('How the weight goes up'), isNot(contains('How the weight goes up, shown when'))));
    expect(hiddenInSimple, ', shown when Simple mode is off');
    for (final (h, b) in rules(false)) {
      expect(b, isNot(contains('Simple mode')), reason: h);
    }
  });

  testWidgets('#17: done rows carry a check and the set up next an arrow, not only green and gold', (t) async {
    final s = await make(t, [bench]);
    await t.runAsync(() => s.repo.logSet(s.session!.id, 'bench_press', 50, 9, slot: liftKey(s.session!.day.items.first)));
    await open(t, s);
    final down = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
    final mark = find.byKey(const Key('currentSetMark'));
    await t.scrollUntilVisible(mark, 150, scrollable: down);
    expect(mark, findsOneWidget, reason: 'one set is up next');
    expect((t.widget<Text>(mark).textSpan! as TextSpan).toPlainText(includePlaceholders: false), 'Set 2');
    expect(find.descendant(of: mark, matching: find.byIcon(Icons.play_arrow)), findsOneWidget);
    expect(find.text('✓'), findsWidgets, reason: 'the logged set has its check');
    await close(t, s);
  });
}
