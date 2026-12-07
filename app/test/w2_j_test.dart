import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/main.dart' show WorkoutApp;
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/a11y.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/history_screen.dart';
import 'package:workout/ui/log_screen.dart';
import 'package:workout/ui/muscles_screen.dart';
import 'package:workout/ui/plan_screen.dart';
import 'package:workout/ui/progress_screen.dart';
import 'package:workout/ui/reports_screen.dart';
import 'package:workout/ui/settings_screen.dart';
import 'package:workout/ui/timers_screen.dart';
import 'package:workout/ui/today_screen.dart';
import 'package:workout/ui/wide_layout.dart';
import 'package:workout/ui/theme.dart';

import 'no_red_test.dart' show isRed;

/// Wave 2, group J: themes (C15), TalkBack beyond the workout screen (C14), tablet layout (C19).
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  const bench = 'bench_press';

  double lum(Color c) {
    double ch(double v) => v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble(); // WCAG relative luminance
    return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
  }

  double ratio(Color a, Color b) {
    final x = lum(a), y = lum(b);
    return (x > y ? x + 0.05 : y + 0.05) / (x > y ? y + 0.05 : x + 0.05);
  }

  double hue(Color c) {
    final r = c.r, g = c.g, b = c.b;
    final mx = math.max(r, math.max(g, b)), mn = math.min(r, math.min(g, b)), d = mx - mn;
    if (d == 0) return -1;
    double h;
    if (mx == r) {
      h = 60 * (((g - b) / d) % 6);
    } else if (mx == g) {
      h = 60 * ((b - r) / d + 2);
    } else {
      h = 60 * ((r - g) / d + 4);
    }
    return h < 0 ? h + 360 : h;
  }

  List<Color> all(Palette p) => [p.bg, p.card, p.card2, p.line, p.grid, p.text, p.dim, p.teal, p.onTeal, p.gold, p.onGold, p.green, p.navy, p.navyText, p.goldBox, p.sky, p.fig, p.prop];

  tearDown(() => useTheme('dark'));

  group('C15 themes', () {
    test('the dark theme keeps its colours (accent green since 0.14.4)', () {
      const d = darkPalette;
      expect([d.bg, d.card, d.card2, d.line, d.grid, d.text, d.dim, d.teal, d.onTeal, d.gold, d.green, d.navy, d.sky].map((c) => c.toARGB32()).toList(),
          [0xFF0F1418, 0xFF182129, 0xFF202C36, 0xFF667C8E, 0xFF2C3A46, 0xFFE8EEF2, 0xFF93A4B1, 0xFF3FB950, 0xFF06240F, 0xFFF2C14E, 0xFF7BD389, 0xFF1D3557, 0xFF8ECAE6]);
      expect(const Settings().theme, 'dark');
      expect(C.p, same(darkPalette));
    });

    for (final p in [darkPalette, lightPalette, contrastPalette]) {
      test('${p.id}: text, outlines and accents can be read, and nothing is red', () {
        final need = p.id == 'contrast' ? 7.0 : 4.5;
        for (final (name, bg) in [('bg', p.bg), ('card', p.card), ('card2', p.card2)]) {
          expect(ratio(p.text, bg), greaterThanOrEqualTo(need), reason: 'text on $name');
          expect(ratio(p.line, bg), greaterThanOrEqualTo(3.0), reason: 'line on $name');
          if (p.id != 'dark') {
            // the dark theme is left as it was; the new themes hold every colour used as text to 4.5:1
            for (final (cn, c) in [('dim', p.dim), ('gold', p.gold), ('green', p.green), ('sky', p.sky), ('accent', p.teal)]) {
              expect(ratio(c, bg), greaterThanOrEqualTo(4.5), reason: '$cn on $name');
            }
          }
        }
        expect(ratio(p.onTeal, p.teal), greaterThanOrEqualTo(4.5), reason: 'text on the accent');
        expect(ratio(p.navyText, p.navy), greaterThanOrEqualTo(4.5), reason: 'text on info boxes');
        expect(ratio(p.gold, p.goldBox), greaterThanOrEqualTo(4.5), reason: 'problem text on its box');
        for (final c in all(p)) {
          expect(isRed(c.toARGB32()), isFalse, reason: c.toARGB32().toRadixString(16));
        }
      });
    }

    test('no theme has a teal accent (owner: no teal in FightMilk; dark is green since 0.14.4)', () {
      for (final p in [darkPalette, lightPalette, contrastPalette]) {
        for (final c in [p.teal, p.green, p.sky]) {
          final h = hue(c);
          expect(h >= 160 && h <= 190, isFalse, reason: '${p.id}: ${c.toARGB32().toRadixString(16)} is teal ($h)');
        }
      }
    });

    test('numbers on plates: the dark theme as before, the new themes pick the colour that reads', () {
      expect(onFill(darkPalette.gold), darkPalette.text);
      for (final id in ['light', 'contrast']) {
        useTheme(id);
        for (final f in [C.navy, C.teal, C.gold, C.green, C.sky, C.dim]) {
          expect(ratio(onFill(f), f), greaterThanOrEqualTo(3.0), reason: '$id ${f.toARGB32().toRadixString(16)}');
        }
      }
    });

    test('the theme is a setting: saved, read back, an unknown one gives dark', () async {
      final s = Settings.fromJson({'theme': 'light'});
      expect(s.theme, 'light');
      expect(Settings.fromJson({'theme': 'pink'}).theme, 'dark');
      expect(Settings.fromJson({}).theme, 'dark');
      expect(paletteFor('nope'), same(darkPalette));
      expect(buildTheme().brightness, Brightness.dark);
      useTheme('light');
      expect(C.bg, lightPalette.bg);
      expect(buildTheme().brightness, Brightness.light);
      expect(buildTheme().scaffoldBackgroundColor, lightPalette.bg);
      useTheme('contrast');
      expect(buildTheme().colorScheme.primary, contrastPalette.teal);
    });
  });

  Future<AppState> make(WidgetTester t, {int logged = 0}) async {
    final dir = Directory.systemTemp.createTempSync('w2j');
    late AppState s;
    await t.runAsync(() async {
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(Profile(goal: Goal.both, days: 4, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg));
      await s.usePlan(Plan(name: 'Test', source: 'mine', days: const [
        PlanDay(name: 'A', items: [PlanItem(exerciseId: bench, sets: 3, repLow: 8, repHigh: 10, restSec: 90)]),
      ]));
      await s.startWorkout();
      final it = s.session!.day.items.first;
      for (var i = 0; i < it.sets; i++) {
        await s.repo.logSet(s.session!.id, bench, 60, 8, slot: liftKey(it));
      }
      await s.finishWorkout();
      await s.startWorkout();
      for (var i = 0; i < logged; i++) {
        await s.repo.logSet(s.session!.id, bench, 60, 9, slot: liftKey(s.session!.day.items.first));
      }
    });
    return s;
  }

  Future<void> settle(WidgetTester t, [int n = 8]) async {
    for (var i = 0; i < n; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  void phone(WidgetTester t) {
    t.view.physicalSize = const Size(1080, 2340); // 393 × 851 dp
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
  }

  Finder down() => find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;

  group('C14 spoken summaries', () {
    final now = DateTime(2026, 12, 3);
    test('a line chart: points, first, last, highest and the way it went', () {
      final t = seriesSummary('Body weight', [(DateTime(2026, 1, 3), 80.0), (DateTime(2026, 2, 20), 81.0), (DateTime(2026, 3, 1), 78.5)], 'kg', now: now);
      expect(t, 'Body weight chart, kg: 3 points from 3 January to 1 March. First 80, last 78.5, highest 81 on 20 February. Down 1.5 since the first.');
      expect(seriesSummary('Squat', [], 'kg', now: now), 'Squat chart, kg: nothing to show yet.');
      expect(seriesSummary('Squat', [(DateTime(2025, 5, 2), 100.0)], 'kg', now: now), 'Squat chart, kg: one point, 100 kg on 2 May 2025.');
      expect(seriesSummary('X', [(DateTime(2026, 1, 1), 5.0), (DateTime(2026, 1, 2), 5.0)], '', now: now), endsWith('Level since the first.'));
    });

    test('weeks, hours, the year, the running total and the muscles', () {
      final pw = [(DateTime(2026, 11, 16), 2, 50), (DateTime(2026, 11, 23), 4, 55), (DateTime(2026, 11, 30), 3, 60)];
      expect(weeksSummary(pw, 3), 'Workouts per week chart, last 3 weeks: about 3 a week, most 4 in the week of 23 November 2026. This week 3 of your 3. Your goal was reached in 2 of the 3 weeks.');
      final g = [for (var d = 0; d < 7; d++) List<int>.filled(24, 0)];
      g[0][18] = 5;
      g[2][18] = 3;
      g[5][9] = 1;
      expect(whenSummary(g), 'When you train chart: most often around 18:00. Busiest days: Monday 5, Wednesday 3, Saturday 1.');
      expect(yearSummary(2026, {DateTime(2026, 3, 1): 1, DateTime(2026, 3, 4): 1, DateTime(2026, 5, 1): 1, DateTime(2025, 3, 1): 1}), 'Year chart for 2026: 3 training days; the busiest month was March with 2.');
      expect(runningSummary([(DateTime(2026, 1, 1), 1000), (DateTime(2026, 2, 1), 2500)], 'kg'), startsWith('Running total lifted chart: 2500 kg in all'));
      expect(balanceSummary([('Chest', 8, 10, 20), ('Back', 12, 10, 20), ('Biceps', 25, 8, 20)]),
          'Balance chart, average sets a week: Chest 8, under its range; Back 12, in range; Biceps 25, over its range.');
      expect(weekSetsSummary('Chest', [8, 10.5], 10, 20), 'Chest sets each week, oldest first: 8, 10.5. Good range 10 to 20.');
    });

    test('every icon button in the app has a spoken name', () {
      final bad = <String>[];
      for (final f in Directory('lib').listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.dart'))) {
        final src = f.readAsStringSync();
        for (final m in RegExp(r'IconButton(\.filled|\.outlined|\.filledTonal)?\(').allMatches(src)) {
          var d = 0, j = m.end - 1;
          for (; j < src.length; j++) {
            if (src[j] == '(') d++;
            if (src[j] == ')' && --d == 0) break;
          }
          final body = src.substring(m.end - 1, j);
          if (!body.contains('tooltip') && !body.contains('semanticLabel')) bad.add('${f.path}:${'\n'.allMatches(src.substring(0, m.start)).length + 1}');
        }
      }
      expect(bad, isEmpty, reason: bad.join('\n'));
    });
  });

  Future<AppState> withHistory(WidgetTester t) async {
    final s = await make(t);
    await t.runAsync(() => s.finishWorkout());
    return s;
  }

  for (final (name, screen) in <(String, Widget Function(AppState))>[
    ('Reports', (s) => ReportsScreen(s: s)),
    ('Progress', (s) => ProgressScreen(s: s)),
    ('History', (s) => HistoryScreen(s: s)),
    ('Muscles', (s) => MusclesScreen(s: s)),
    ('Plan', (s) => PlanScreen(s: s)),
    ('Settings', (s) => SettingsScreen(s: s)),
    ('Timers', (s) => TimersScreen(s: s)),
  ]) {
    testWidgets('C14: every button on $name has a spoken name', (t) async {
      phone(t);
      final h = t.ensureSemantics();
      final s = await withHistory(t);
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: screen(s))));
      await settle(t);
      await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
      h.dispose();
    });
  }

  testWidgets('C14: the Reports charts are read as summaries, the calendar days by date', (t) async {
    phone(t);
    final h = t.ensureSemantics();
    final s = await withHistory(t);
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: ReportsScreen(s: s))));
    await settle(t);
    expect(find.bySemanticsLabel(RegExp(r'^Workouts per week chart, last \d+ weeks')), findsOneWidget);
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: CalendarScreen(s: s))));
    await settle(t);
    final today = DateTime.now();
    expect(find.bySemanticsLabel(RegExp('^${spokenDate(DateTime(today.year, today.month, today.day))}, trained')), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'^Year chart for \d{4}: 1 training day;')), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
    h.dispose();
  });

  group('C19 tablet layout', () {
    test('the page beside each tab', () {
      expect([for (var t = 0; t < 5; t++) besideOf(t)], [1, 0, 3, 2, 0]);
      expect(besideFor(2, null), 3);
      expect(besideFor(2, 4), 4);
      expect(besideFor(4, 4), 0, reason: 'never the tab itself');
      expect(const Settings().twoPane, isTrue);
    });

    Future<AppState> home(WidgetTester t, Size dp) async {
      t.view.physicalSize = dp * 2;
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.reset);
      final s = await withHistory(t);
      await t.pumpWidget(WorkoutApp(loader: () async => s));
      await settle(t);
      return s;
    }

    testWidgets('a phone keeps the bottom bar', (t) async {
      await home(t, const Size(393, 851));
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byKey(const Key('homeRail')), findsNothing);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('a tablet held upright: the rail, one page', (t) async {
      await home(t, const Size(800, 1280));
      expect(find.byKey(const Key('homeRail')), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byKey(const Key('besidePicker')), findsNothing);
      expect(find.byType(TodayScreen), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });

    testWidgets('a tablet on its side: two pages, the second one picked in one tap, every tab lays out', (t) async {
      final s = await home(t, const Size(1280, 800));
      expect(find.byType(TodayScreen), findsOneWidget);
      expect(find.byType(PlanScreen), findsOneWidget, reason: 'Plan beside Today');
      await t.tap(find.byKey(const Key('besidePicker')));
      await settle(t);
      await t.tap(find.widgetWithText(PopupMenuItem<int>, 'Progress'));
      await settle(t);
      expect(find.byType(ProgressScreen), findsOneWidget);
      expect(find.byType(PlanScreen), findsNothing);
      for (final (i, name) in [(1, 'Plan'), (2, 'History'), (3, 'Progress'), (4, 'Settings'), (0, 'Today')]) {
        await t.tap(find.descendant(of: find.byKey(const Key('homeRail')), matching: find.text(name)));
        await settle(t);
        expect(t.takeException(), isNull, reason: name);
        expect(find.byType(ProgressScreen), findsOneWidget, reason: i == 3 ? 'Progress, with History beside it' : 'Progress stays beside $name');
      }
      // the switch in Settings → Display turns the second page off
      await t.runAsync(() => s.saveSettings(s.settings.copyWith(twoPane: false)));
      await settle(t);
      expect(find.byKey(const Key('besidePicker')), findsNothing);
      expect(find.byKey(const Key('homeRail')), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  });

  // the new themes get their own goldens (the dark ones in goldens_test.dart stay as they are)
  for (final id in ['light', 'contrast']) {
    testWidgets('C15 goldens: the workout bottom bar and weight card in the $id theme', (t) async {
      final s = await make(t);
      await t.runAsync(() => s.saveSettings(s.settings.copyWith(theme: id)));
      expect(C.p.id, id);
      phone(t);
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: LogScreen(s: s)));
      await settle(t);
      expect(t.takeException(), isNull);
      await expectLater(find.byKey(const Key('bottomBar')), matchesGoldenFile('goldens/bottom_bar_${id}_100.png'));
      await t.scrollUntilVisible(find.byKey(const Key('weightCard')), 150, scrollable: down());
      await t.pump();
      await expectLater(find.byKey(const Key('weightCard')), matchesGoldenFile('goldens/weight_card_${id}_100.png'));
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
      await settle(t, 2);
    });
  }

  testWidgets('C15: Settings → Display → Theme switches the whole app at once', (t) async {
    final s = await make(t);
    await t.runAsync(() => s.finishWorkout());
    phone(t);
    await t.pumpWidget(WorkoutApp(loader: () async => s));
    await settle(t);
    await t.tap(find.text('Settings').last);
    await settle(t);
    await t.enterText(find.byType(TextField).first, 'high contrast');
    await settle(t, 2);
    await t.tap(find.text('Display'));
    await settle(t);
    expect(find.byKey(const Key('themePills')), findsOneWidget);
    expect(Theme.of(t.element(find.byKey(const Key('themePills')))).scaffoldBackgroundColor, darkPalette.bg);
    await t.tap(find.text('Light'));
    await settle(t);
    expect(s.settings.theme, 'light');
    expect(C.p, same(lightPalette));
    // the screen you are on follows straight away
    expect(Theme.of(t.element(find.byKey(const Key('themePills')))).scaffoldBackgroundColor, lightPalette.bg);
    final chip = t.widget<ChoiceChip>(find.ancestor(of: find.text('Light'), matching: find.byType(ChoiceChip)));
    expect(chip.selected, isTrue);
    await t.tap(find.text('High contrast'));
    await settle(t);
    expect(C.p, same(contrastPalette));
    await t.tap(find.text('Dark'));
    await settle(t);
    expect(C.p, same(darkPalette));
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });
}
