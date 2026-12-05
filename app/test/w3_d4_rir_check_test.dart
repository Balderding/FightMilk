import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:workout/data/backup.dart';
import 'package:workout/data/repo.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/plan.dart';
import 'package:workout/domain/rir_check.dart';
import 'package:workout/domain/units.dart';
import 'package:workout/packs/pack.dart';
import 'package:workout/ui/app_state.dart';
import 'package:workout/ui/rir_check_ui.dart';
import 'package:workout/ui/theme.dart';

/// Wave 3 D4: "How honest is your RIR?" (off by default).
void main() {
  sqfliteFfiInit();
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  final legExt = lib.byId('leg_extension')!, squat = lib.byId('back_squat')!, curl = lib.byId('db_curl')!, cable = lib.byId('cable_curl')!;
  final now = DateTime(2026, 12, 4);

  test('only machine, cable and dumbbell lifts; legs and upper body apart', () {
    expect(rirCheckSafe(legExt), isTrue);
    expect(rirCheckSafe(curl), isTrue);
    expect(rirCheckSafe(cable), isTrue);
    expect(rirCheckSafe(squat), isFalse, reason: 'never a barbell');
    expect(rirCheckSafe(lib.byId('pull_up')!), isFalse, reason: 'never bodyweight');
    expect(rirKind(legExt), 'lower');
    expect(rirKind(curl), 'upper');
  });

  test('due every 4 weeks; the bias is the average gap of the last 3 of the kind', () {
    expect(rirCheckDue([], now), isTrue);
    final a = RirCheck(now.subtract(const Duration(days: 27)), 'leg_extension', 'lower', 2, 5);
    expect(rirCheckDue([a], now), isFalse);
    expect(rirCheckDue([a], now.add(const Duration(days: 1))), isTrue);
    final l = [
      RirCheck(DateTime(2026, 1, 1), 'leg_extension', 'lower', 2, 10), // the oldest drops out
      RirCheck(DateTime(2026, 6, 1), 'leg_extension', 'lower', 2, 4),
      RirCheck(DateTime(2026, 7, 1), 'leg_extension', 'lower', 1, 4),
      RirCheck(DateTime(2026, 8, 1), 'leg_extension', 'lower', 3, 5),
      RirCheck(DateTime(2026, 8, 2), 'db_curl', 'upper', 2, 2),
    ];
    expect(rirBias(l, 'lower'), (2 + 3 + 2) / 3);
    expect(rirBias(l, 'upper'), 0);
    expect(rirBias(l.where((x) => x.kind == 'lower').toList(), 'upper'), closeTo(7 / 3, 1e-9), reason: 'no upper checks yet: all of them');
    expect(rirBias([], 'upper'), isNull);
    expect(decodeRirChecks(encodeRirChecks(l)).map((x) => x.toJson()).toList(), l.map((x) => x.toJson()).toList());
    expect(decodeRirChecks('[{"at":1},"x"]'), isEmpty);
    expect(decodeRirChecks('nope'), isEmpty);
  });

  test('plain words for a result and for the aim', () {
    expect(rirResultText(2, 5), startsWith('You said 2 reps left and did 5 more: you stop about 3 reps earlier'));
    expect(rirResultText(1, 2), contains('spot on'));
    expect(rirResultText(3, 0), contains('about 3 fewer left'));
    expect(rirAimHint(3, 2), 'Your checks: you stop about 3 reps early, so go until it feels like 0 left.');
    expect(rirAimHint(1, 2), isNull, reason: 'within a rep or so: nothing to say');
    expect(rirAimHint(-2, 1), 'Your checks: you have about 2 fewer left than you think, so stop when it feels like 3 left.');
  });

  testWidgets('off: nothing. On: the card on a safe last set, the check saved (backup too), then the aim hint', (t) async {
    final dir = Directory.systemTemp.createTempSync('w3d4');
    late AppState s;
    await t.runAsync(() async {
      s = await AppState.forTest(await Repo.open('${dir.path}/r.db', factory: databaseFactoryFfiNoIsolate), PackStore(dir.path), lib);
      await s.saveProfile(Profile(goal: Goal.strength, days: 3, minutes: 60, have: Equipment.values.toSet(), avoid: {}, unit: Unit.kg));
    });
    expect(const Settings().rirCheck, isFalse);
    Future<void> show(Exercise e, {bool last = true, double? aim}) async {
      await t.pumpWidget(MaterialApp(theme: buildTheme(), home: Scaffold(body: ListView(children: [RirCheckCard(key: UniqueKey(), s: s, e: e, lastSet: last, aim: aim)]))));
      for (var i = 0; i < 5; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump();
      }
    }

    await show(legExt);
    expect(find.byKey(const Key('rirCheckCard')), findsNothing, reason: 'off by default');
    await t.runAsync(() => s.saveSettings(s.settings.copyWith(rirCheck: true)));
    await show(squat);
    expect(find.byKey(const Key('rirCheckCard')), findsNothing, reason: 'never on a barbell');
    await show(legExt, last: false);
    expect(find.byKey(const Key('rirCheckCard')), findsNothing, reason: 'only on the last set');
    await show(legExt);
    expect(find.byKey(const Key('rirCheckCard')), findsOneWidget);
    await t.tap(find.byKey(const Key('rirCheckStart')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('rirGuess2')));
    await t.pump();
    for (var i = 0; i < 5; i++) {
      await t.tap(find.byKey(const Key('rirExtraPlus')));
      await t.pump();
    }
    await t.tap(find.byKey(const Key('rirCheckSave')));
    await t.pumpAndSettle();
    for (var i = 0; i < 5; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
    expect(find.textContaining('you stop about 3 reps earlier'), findsOneWidget);
    late List<RirCheck> saved;
    late String file;
    await t.runAsync(() async {
      saved = await loadRirChecks(s);
      file = await exportBackup(s.repo);
    });
    expect(saved.single.guess, 2);
    expect(saved.single.extra, 5);
    expect(saved.single.kind, 'lower');
    expect(file, contains('"rir_check"'));
    // not due again for 4 weeks; a reps-left target now gets the hint
    await show(legExt, aim: 2);
    expect(find.byKey(const Key('rirCheckCard')), findsNothing);
    expect(find.text('Your checks: you stop about 3 reps early, so go until it feels like 0 left.'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.runAsync(() => s.repo.close());
  });
}
