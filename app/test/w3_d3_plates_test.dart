import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/plate_ladder.dart';
import 'package:workout/domain/plates.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/plate_picture.dart';
import 'package:workout/ui/theme.dart';

/// Wave 3 D3: the plate loader picture and warm-ups with the fewest plate changes.
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  final squat = lib.byId('back_squat')!, bench = lib.byId('bench_press')!;

  test('plate moves and the change line', () {
    expect(plateMoves([20, 10], [20, 10, 5]), (0, 1));
    expect(plateMoves([15, 2.5], [25, 5, 2.5]), (2, 3));
    expect(plateMoves([25, 20], [25, 20]), (0, 0));
    expect(plateChange([], [20]), '+20 each side');
    expect(plateChange([20, 2.5], [20, 15]), 'take off 2.5, then +15 each side');
    expect(plateChange([20], [20]), 'no change');
    expect(plateChange([20], [20, 1.25]), '+1.25 each side');
  });

  test('140 kg squat: the usual warm-ups take 6 plates off on the way up, the fewest-change ones none', () {
    final usual = usualLadder(140, squat, Unit.kg, barKg: 20, plates: defaultPlatesKg);
    final f = fewestChangeLadder(140, squat, Unit.kg, barKg: 20, plates: defaultPlatesKg);
    expect(platesTakenOff(usual), 6);
    expect(platesTakenOff(f), 0);
    expect(f.length, usual.length);
    expect(f.last.warmup, isFalse);
    expect(f.last.kg, 140);
    expect(f.last.stack.fold<double>(0, (a, b) => a + b), 60, reason: 'the same 140 kg, maybe another mix of plates');
    expect(f.first.stack, isEmpty, reason: 'the bar first, as before');
    final rungs = warmupsFor(140, squat, Unit.kg, barKg: 20);
    for (var i = 0; i < rungs.length; i++) {
      expect((f[i].kg - rungs[i].$1).abs(), lessThanOrEqualTo(14.0), reason: 'a rung moves at most a tenth of the work weight');
      expect(f[i].reps, rungs[i].$2);
      if (i > 0) expect(f[i].kg, greaterThan(f[i - 1].kg));
      // the weight is what the plates make
      expect(f[i].kg, closeTo(20 + 2 * f[i].stack.fold<double>(0, (a, b) => a + b), 1e-9));
      for (var k = 1; k < f[i].stack.length; k++) {
        expect(f[i].stack[k], lessThanOrEqualTo(f[i].stack[k - 1]), reason: 'heaviest inside');
      }
    }
  });

  test('never more plates off than the usual warm-ups (kg and lb, light to heavy)', () {
    for (final (u, plates, bar) in [(Unit.kg, defaultPlatesKg, 20.0), (Unit.lb, defaultPlatesLb, lbToKg(45))]) {
      for (var w = 40.0; w <= 260; w += 7.5) {
        final work = u == Unit.kg ? w : lbToKg((w * 2.2 / 5).round() * 5.0);
        for (final e in [squat, bench]) {
          final f = fewestChangeLadder(work, e, u, barKg: bar, plates: plates);
          final usual = usualLadder(work, e, u, barKg: bar, plates: plates);
          expect(platesTakenOff(f), lessThanOrEqualTo(platesTakenOff(usual)), reason: '${e.id} $w ${u.name}');
          for (var i = 1; i < f.length; i++) {
            expect(f[i].kg, greaterThan(f[i - 1].kg - 1e-9), reason: '${e.id} $w ${u.name}');
          }
        }
      }
    }
  });

  test('the plates you own are a limit', () {
    final own = {25.0: 1, 20.0: 1, 15.0: 1, 10.0: 2, 5.0: 1, 2.5: 1, 1.25: 1};
    final f = fewestChangeLadder(120, squat, Unit.kg, barKg: 20, plates: defaultPlatesKg, pairs: own);
    for (final st in f) {
      for (final p in own.keys) {
        expect(st.stack.where((x) => x == p).length, lessThanOrEqualTo(own[p]!), reason: '$p in ${st.stack}');
      }
    }
    expect(f.last.kg, platesFor(120, 20, defaultPlatesKg, Unit.kg, pairs: own).$2);
  });

  test('no bar, no ladder change: dumbbells get the usual warm-ups', () {
    final db = lib.byId('db_bench_press')!;
    final f = fewestChangeLadder(40, db, Unit.kg, barKg: null, plates: defaultPlatesKg);
    expect([for (final x in f) if (x.warmup) (x.kg, x.reps)], warmupsFor(40, db, Unit.kg));
  });

  testWidgets('the picture sheet: steps, changes, the count of plates taken off, tap for totals', (t) async {
    final dir = Directory.systemTemp.createTempSync('w3d3');
    late AppState s;
    await t.runAsync(() async {
      s = await AppState.forTest(await Repo.open('${dir.path}/p.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      await s.saveProfile(Profile(goal: Goal.strength, days: 3, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg));
      await s.saveSettings(s.settings.copyWith(fewestPlates: true));
    });
    t.view.physicalSize = const Size(1080, 2340);
    t.view.devicePixelRatio = 2.75;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: Scaffold(body: Builder(builder: (c) => TextButton(onPressed: () => plateLadderSheet(c, s, squat, 140), child: const Text('open')))),
    ));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.textContaining('Plates taken off on the way up: 0 (the usual warm-ups: 6)'), findsOneWidget);
    expect(find.text('Work sets: 140 kg'), findsOneWidget);
    expect(find.byType(PlateBar), findsNWidgets(5));
    expect(find.text('Warm-up 1: 20 kg × 10'), findsOneWidget);
    expect(find.textContaining('take off'), findsNothing);
    await t.tap(find.byKey(const Key('ladder-0')));
    await t.pump();
    expect(find.text('20 kg in all'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() => s.repo.close());
  });
}
