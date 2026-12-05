import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/backup.dart';
import 'package:workout/data/past_workouts.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/plates.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/ex_photos.dart';
import 'package:workout/ui/history_screen.dart';
import 'package:workout/ui/log_screen.dart';
import 'package:workout/ui/theme.dart';
import 'package:workout/ui/today_screen.dart';

/// Wave 3 B (work/BRIEF-WAVE3-2026-12-04.md): speed with years of data, the same numbers on screen.
/// The 5-year timings and number checks are in perf_history_test.dart.
void main() {
  sqfliteFfiInit();
  TestWidgetsFlutterBinding.ensureInitialized();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'), (c) async => null);
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  const bench = PlanItem(exerciseId: 'bench_press', sets: 3, repLow: 5, repHigh: 5, restSec: 90);
  const squat = PlanItem(exerciseId: 'back_squat', sets: 3, repLow: 5, repHigh: 5, restSec: 90);
  final prof = Profile(goal: Goal.both, days: 3, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg);

  // ---------- 1-bugs 15: the plate search ----------

  /// The plate search as it was (a copy), with no step guard: the answer the fast one must give.
  List<double> slowBestOf(double perSide, List<double> sorted, Map<double, int> pairs) {
    int? owned(double p) {
      for (final e in pairs.entries) {
        if ((e.key - p).abs() < 1e-6) return e.value;
      }
      return null;
    }

    final caps = [for (final p in sorted) owned(p) ?? (perSide / p + 1e-6).floor()];
    var best = <double>[];
    var bestSum = 0.0;
    final cur = <double>[];
    void go(int i, double sum) {
      if (sum > bestSum + 1e-6 || ((sum - bestSum).abs() < 1e-6 && cur.length < best.length)) {
        bestSum = sum;
        best = [...cur];
      }
      if (i >= sorted.length) return;
      final p = sorted[i];
      final most = math.min(caps[i], ((perSide - sum) / p + 1e-6).floor());
      for (var n = most; n >= 0; n--) {
        for (var k = 0; k < n; k++) {
          cur.add(p);
        }
        go(i + 1, sum + n * p);
        cur.removeRange(cur.length - n, cur.length);
      }
    }

    if (perSide > 0) go(0, 0);
    return best;
  }

  group('plates (1-bugs 15)', () {
    test('the same plates as the full search, for many gyms and weights', () {
      final rnd = math.Random(15);
      var n = 0;
      for (final u in Unit.values) {
        final std = u == Unit.lb ? defaultPlatesLb : defaultPlatesKg;
        for (var g = 0; g < 40; g++) {
          // some sizes counted (0-4 pairs), the rest plenty; sometimes a gym with odd plates
          final plates = g % 5 == 4 ? [...std, if (u == Unit.kg) 0.5 else 1.0] : std;
          final pairs = {for (final p in plates) if (rnd.nextDouble() < 0.5) p: rnd.nextInt(5)};
          if (pairs.isEmpty) pairs[plates.first] = 1;
          final bar = u == Unit.lb ? lbToKg(45) : 20.0;
          for (var i = 0; i < 12; i++) {
            final total = bar + rnd.nextDouble() * (u == Unit.lb ? 180 : 160);
            final kg = (total / 0.5).round() * 0.5;
            final got = platesFor(kg, bar, plates, u, pairs: pairs);
            final perSide = (toUnit(kg, u) - toUnit(bar, u)) / 2;
            final want = slowBestOf(perSide, [...plates]..sort((a, b) => b.compareTo(a)), pairs);
            expect(got.$1, want, reason: '$u $kg kg, plates $plates, pairs $pairs');
            n++;
          }
        }
      }
      expect(n, 960);
    });

    test('300 kg with two pairs of 25s and plenty of the rest: the capped best, at once', () {
      final sw = Stopwatch()..start();
      for (var i = 0; i < 20; i++) {
        final r = platesFor(300, 20, defaultPlatesKg, Unit.kg, pairs: {25.0: 2});
        expect(r.$1, [25.0, 25.0, 20.0, 20.0, 20.0, 20.0, 10.0]);
        expect(r.$2, 300);
      }
      expect(sw.elapsedMilliseconds, lessThan(200), reason: '20 searches; the old one could run 200,000 steps each');
      // below the bar, and lb plates on a kg bar, still as before
      expect(platesFor(15, 20, defaultPlatesKg, Unit.kg, pairs: {25.0: 2}).$1, isEmpty);
      final lb = platesFor(lbToKg(225), lbToKg(45), defaultPlatesLb, Unit.lb, pairs: {45.0: 1});
      expect(lb.$1, slowBestOf(90, defaultPlatesLb, {45.0: 1}));
    });
  });

  // ---------- the app, for the screens ----------

  Future<AppState> appW(WidgetTester t, [List<PlanItem> items = const [bench]]) async {
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    late AppState s;
    await t.runAsync(() async {
      final dir = Directory.systemTemp.createTempSync('w3b');
      s = await AppState.forTest(await Repo.open('${dir.path}/s.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      s.sounds.muted = true;
      await s.saveProfile(prof);
      await s.usePlan(Plan(name: 'T', source: 'mine', days: [PlanDay(name: 'A', items: items)]));
    });
    return s;
  }

  Future<void> settle(WidgetTester t, [int n = 8]) async {
    for (var i = 0; i < n; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  /// A finished workout of bench sets, moved to [day].
  Future<void> workout(AppState s, DateTime day, List<(double, int)> sets, {String exercise = 'bench_press'}) async {
    final ses = await s.startWorkout();
    for (final (kg, reps) in sets) {
      await s.repo.logSet(ses.id, exercise, kg, reps);
    }
    await s.finishWorkout();
    await s.repo.setSessionTimes(ses.id, day, day.add(const Duration(minutes: 50)));
  }

  testWidgets('UX 19: a History search filters what is loaded, it does not read every workout again', (t) async {
    final s = await appW(t);
    await t.runAsync(() async {
      await workout(s, DateTime(2026, 10, 5, 18), [(60, 5), (62.5, 5)]);
      await workout(s, DateTime(2026, 11, 2, 18), [(20, 10)], exercise: 'db_bench_press');
      await workout(s, DateTime(2026, 11, 9, 18), [(65, 5)]);
    });
    final before = historyLoads;
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: HistoryScreen(s: s))));
    await settle(t);
    expect(historyLoads, before + 1);
    expect(find.text('November 2026 · 2 workouts'), findsOneWidget);
    expect(find.text('October 2026 · 1 workout'), findsOneWidget);
    // the cards say what they said before: sets, kg (a dumbbell lift counts both hands), length
    expect(find.text('2 sets · 612.5 kg lifted · 50 min'), findsOneWidget);
    expect(find.text('1 sets · 400 kg lifted · 50 min'), findsOneWidget);
    for (final q in ['d', 'db', 'dumb', 'dumbbell']) {
      await t.enterText(find.byType(TextField), q);
      await t.pump();
      await settle(t, 2);
    }
    expect(historyLoads, before + 1, reason: 'four letters, no reads');
    expect(find.text('November 2026 · 1 workout'), findsOneWidget);
    expect(find.text('October 2026 · 1 workout'), findsNothing);
    await t.enterText(find.byType(TextField), 'zzz');
    await t.pump();
    expect(find.text('Nothing matches.'), findsOneWidget);
    // a change to the history reads it again
    await t.runAsync(() => s.historyChanged(const ['bench_press']));
    await t.enterText(find.byType(TextField), '');
    await settle(t);
    expect(historyLoads, before + 2);
    expect(find.text('November 2026 · 2 workouts'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('quality 8: Today does not look its targets up again under the workout screen', (t) async {
    final s = await appW(t, const [bench, squat]);
    await t.runAsync(() async {
      await workout(s, DateTime.now().subtract(const Duration(days: 3)), [(60, 5), (60, 5), (60, 5)]);
      await s.startWorkout();
    });
    t.view.physicalSize = const Size(1080, 8000); // both items built
    final nav = GlobalKey<NavigatorState>();
    await t.pumpWidget(ListenableBuilder(
        listenable: s, builder: (c, _) => MaterialApp(navigatorKey: nav, theme: buildTheme(), home: Scaffold(body: TodayScreen(s: s)))));
    await settle(t);
    final shown = find.textContaining('3 × 5');
    expect(shown, findsNWidgets(2));
    final text = [for (final e in shown.evaluate()) (e.widget as Text).textSpan!.toPlainText()];
    // the workout screen goes on top (a plain page here); every set logged there tells the app
    nav.currentState!.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('workout'))));
    await settle(t);
    final n0 = AppState.targetForCalls;
    for (var i = 0; i < 5; i++) {
      s.notifyListeners();
      await settle(t, 2);
    }
    expect(AppState.targetForCalls, n0, reason: 'nothing under the workout screen');
    // back on Today: each item looks its target up once, and says the same
    nav.currentState!.pop();
    await settle(t);
    expect(AppState.targetForCalls, n0 + 2);
    expect([for (final e in shown.evaluate()) (e.widget as Text).textSpan!.toPlainText()], text);
    // on Today, a change is still shown at once
    final n1 = AppState.targetForCalls;
    s.notifyListeners();
    await settle(t, 3);
    expect(AppState.targetForCalls, n1 + 2);
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets("quality 12: the workout screen reads the lift's history once, not after every set", (t) async {
    final s = await appW(t);
    await t.runAsync(() async {
      await workout(s, DateTime.now().subtract(const Duration(days: 3)), [(60, 5), (60, 5), (60, 5)]);
      await s.startWorkout();
    });
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: LogScreen(s: s)));
    await settle(t);
    final n0 = Repo.setsOfCalls;
    for (var i = 0; i < 2; i++) {
      await t.tap(find.byKey(const Key('doneSet')));
      await settle(t);
    }
    final logged = await t.runAsync(() => s.repo.setsFor(s.session!.id));
    expect(logged!.where((x) => x.counts), hasLength(2));
    expect(Repo.setsOfCalls - n0, 0, reason: 'two sets, no whole-history reads');
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  testWidgets('quality 5: photo thumbnails are decoded at their own size', (t) async {
    final s = await appW(t);
    await t.runAsync(() => s.exPhotos.set('bench_press', base64.decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==')));
    await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: ExPhotoThumb(s: s, e: lib.byId('bench_press')!, size: 64))));
    await settle(t, 2);
    final img = t.widget<Image>(find.byType(Image));
    expect(img.image, isA<ResizeImage>());
    expect((img.image as ResizeImage).width, (2 * 64 * 2.75).round());
    await t.pumpWidget(const SizedBox());
    await settle(t, 2);
  });

  test('quality 7: a large backup is made on a worker isolate, the same file, and restores', () async {
    final dir = Directory.systemTemp.createTempSync('w3bb');
    final s = await AppState.forTest(await Repo.open('${dir.path}/b.db', factory: databaseFactoryFfi), PackStore(dir.path), lib);
    await s.saveProfile(prof);
    await s.usePlan(Plan(name: 'T', source: 'mine', days: [const PlanDay(name: 'A', items: [bench])]));
    final b = s.repo.db.batch();
    final day = jsonEncode(s.plan!.days.first.toJson());
    final t0 = DateTime(2025, 1, 6, 18);
    for (var w = 0; w < 120; w++) {
      final st = t0.add(Duration(days: 2 * w));
      b.insert('session', {'id': 'w$w', 'plan_id': s.plan!.id, 'day_index': 0, 'day': day, 'started': st.millisecondsSinceEpoch, 'finished': st.add(const Duration(minutes: 60)).millisecondsSinceEpoch, 'note': ''});
      for (var i = 0; i < 20; i++) {
        b.insert('set_log', {'id': 'x$w-$i', 'session_id': 'w$w', 'exercise_id': 'bench_press', 'kg': 60.0 + i, 'reps': 5, 'ord': i, 'at': st.add(Duration(minutes: i)).millisecondsSinceEpoch, 'type': 'work', 'note': ''});
      }
    }
    await b.commit(noResult: true);
    expect(2400, greaterThan(backupIsolateRows));
    final text = await exportBackup(s.repo);
    expect(text.startsWith('{\n "format": 2,'), isTrue, reason: 'the same indented file as before');
    final j = jsonDecode(text) as Map<String, dynamic>;
    expect((j['set_log'] as List).length, 2400);
    expect(j.keys.last, 'sha256');
    // restores into an empty phone, every set back
    final dir2 = Directory.systemTemp.createTempSync('w3bb2');
    final r2 = await Repo.open('${dir2.path}/b2.db', factory: databaseFactoryFfi);
    await importBackup(r2, text, replace: true);
    expect((await r2.db.rawQuery('SELECT COUNT(*) n FROM set_log')).first['n'], 2400);
    expect((await r2.db.rawQuery('SELECT COUNT(*) n FROM session')).first['n'], 120);
    // a damaged copy is still refused (the hash made on the worker is the real one)
    await expectLater(importBackup(r2, text.replaceFirst('"kg": 61.0', '"kg": 62.0'), replace: true), throwsA(isA<BackupError>()));
    await r2.close();
    await s.repo.close();
  });
}
