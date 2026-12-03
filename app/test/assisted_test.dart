import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:workout/domain/exercise.dart';
import 'package:workout/domain/library.dart';
import 'package:workout/domain/methods.dart';
import 'package:workout/domain/progression.dart';
import 'package:workout/domain/reports.dart';
import 'package:workout/domain/stats.dart';
import 'package:workout/domain/units.dart';

/// Assisted machines: the logged weight is the ASSISTANCE, so progress means less of it.
/// Stored sets are not changed or reread: a set of 40 kg is still 40 kg of assistance.
void main() {
  final lib = Library.fromJsonString(File('assets/exercises.json').readAsStringSync());
  final ap = lib.byId('assisted_pull_up')!;
  const lo = 6, hi = 10;

  tearDown(() => progressRules = const ProgressRules());

  List<SetLog> sets(List<int> reps, double kg, {List<int?>? effort}) =>
      [for (var i = 0; i < reps.length; i++) SetLog(exerciseId: ap.id, kg: kg, reps: reps[i], effort: effort?[i])];
  LiftState st(double kg, {int misses = 0, int tops = 0}) => LiftState(exerciseId: ap.id, workKg: kg, misses: misses, tops: tops);
  LiftState go(String m, LiftState s, List<SetLog> x) {
    progressRules = ProgressRules(method: m);
    return nextLiftBy(s, ap, x, Unit.kg, repLow: lo, repHigh: hi);
  }

  test('the library marks only the assisted machine as assisted', () {
    expect(ap.assisted, isTrue);
    expect(lib.byId('band_assisted_pull_up')!.assisted, isFalse); // bodyweight: weight = added weight
    expect(lib.byId('lat_pulldown')!.assisted, isFalse);
    expect(lib.byId('machine_dip')!.assisted, isFalse);
    expect(lib.all.where((e) => e.assisted).map((e) => e.id), ['assisted_pull_up']);
  });

  test('every set at the top of the range takes assistance AWAY', () {
    final n = go('double', st(40), sets([10, 10, 10], 40));
    expect(n.workKg, lessThan(40));
    expect(n.why, contains('less assistance'));
  });

  test('no method ever adds assistance after a good workout', () {
    for (final m in methods) {
      final n = go(m.id, st(40), sets([10, 10, 10], 40, effort: [1, 1, 1]));
      expect(n.workKg, lessThanOrEqualTo(40), reason: '${m.id} added assistance');
    }
  });

  test('a stall adds assistance back (the drop goes the other way)', () {
    final n = go('double', st(40, misses: 1), sets([4, 4, 3], 40));
    expect(n.workKg, greaterThan(40));
    expect(n.why, contains('more assistance'));
  });

  test('assistance never goes below zero', () {
    final n = go('fast', st(2.5), sets([10, 10, 10], 2.5, effort: [1, 1, 1]));
    expect(n.workKg, 0);
  });

  test('the max-based methods give no % targets for an assisted lift', () {
    progressRules = const ProgressRules(method: 'pct_max');
    expect(methodTarget('pct_max', st(40), ap, 3, lo, hi, 100, 1, Unit.kg), isNull);
  });

  test('old sets read the same: the stored weight is still the assistance', () {
    final x = sets([10], 40).single;
    expect(x.kg, 40);
    expect(SetLog.fromJson(x.toJson()).kg, 40);
  });

  // ---- the display: records and charts read the stored assistance the right way round ----
  // four workouts, stored as logged: 40, then 35, then 45 (a bad day), then 30 kg of help
  final hist = [
    for (final (i, kg, reps) in [(0, 40.0, 8), (1, 35.0, 8), (2, 45.0, 10), (3, 30.0, 6)])
      SetLog(id: 's$i', sessionId: 'w$i', exerciseId: ap.id, kg: kg, reps: reps, at: DateTime(2026, 11, 1 + i * 7)),
  ];

  test('an assisted lift has a least-assistance record, not heaviest or e1RM', () {
    expect(recordKinds(ap, hist), [RecordKind.leastAssist, RecordKind.mostReps]);
    expect(recordLabel[RecordKind.leastAssist], 'Least assistance');
  });

  test('old history reads the corrected way: less help is the record, more help never is', () {
    final h = recordHistory(hist, ap).where((r) => r.kind == RecordKind.leastAssist).toList();
    expect([for (final r in h) r.value], [40, 35, 30]); // 45 (more help) set no record
    expect([for (final r in h) r.before], [null, 40, 35]);
    expect(currentRecords(recordHistory(hist, ap))[RecordKind.leastAssist]!.value, 30);
    expect(medalSets(recordHistory(hist, ap)), containsAll(['s1', 's3']));
    expect(bestSince(hist, ap, DateTime(2026))[RecordKind.leastAssist]!.value, 30);
  });

  test('no help at all is the best record and reads "No help"', () {
    final h = [...hist, SetLog(id: 's9', sessionId: 'w9', exerciseId: ap.id, kg: 0, reps: 6, at: DateTime(2026, 12, 20))];
    final r = currentRecords(recordHistory(h, ap))[RecordKind.leastAssist]!;
    expect(r.value, 0);
    expect(r.before, 30);
    expect(recordText(r, Unit.kg), startsWith('No help'));
    expect(recordText(currentRecords(recordHistory(hist, ap))[RecordKind.leastAssist]!, Unit.kg), contains('help'));
  });

  test('stored rows are unchanged by reading them', () {
    final before = [for (final x in hist) x.toJson().toString()];
    recordHistory(hist, ap);
    seriesOf(hist, ChartKind.heaviest, assisted: true);
    expect([for (final x in hist) x.toJson().toString()], before);
  });

  test('charts: assistance per workout is the least used; no e1RM or volume for assistance', () {
    final two = [...hist, SetLog(id: 's8', sessionId: 'w3', exerciseId: ap.id, kg: 50, reps: 3, at: DateTime(2026, 11, 22))];
    expect([for (final p in seriesOf(two, ChartKind.heaviest, assisted: true)) p.v], [40, 35, 45, 30]);
    expect(seriesOf(hist, ChartKind.e1rm, assisted: true), isEmpty);
    expect(seriesOf(hist, ChartKind.bestSetVolume, assisted: true), isEmpty);
    expect(seriesOf(hist, ChartKind.workoutVolume, assisted: true), isEmpty);
    expect(chartLabelFor(ChartKind.heaviest, ap), 'Assistance (lower is better)');
    expect(chartLabelFor(ChartKind.heaviest, lib.byId('bench_press')!), chartLabel[ChartKind.heaviest]);
    expect(chartKindsFor(ap), isNot(contains(ChartKind.e1rm)));
    expect(chartKindsFor(ap).first, ChartKind.heaviest);
    expect(chartKindsFor(lib.byId('bench_press')!).first, ChartKind.e1rm);
  });

  test('the first-record badge still comes from an assisted history', () {
    expect(anyRecord({ap.id: hist}, lib), isTrue);
    expect(anyRecord({ap.id: [hist.first]}, lib), isFalse);
  });

  test('0.9.9 bug 18: bodyweight lifts follow "Drop the weight after" (default 2 unchanged)', () {
    final pull = lib.byId('pull_up')!;
    final short = [for (final r in [4, 4, 3]) SetLog(exerciseId: pull.id, kg: 0, reps: r)];
    const st0 = LiftState(exerciseId: 'pull_up', workKg: 0, workReps: 8);
    progressRules = const ProgressRules();
    expect(nextLift(st0, pull, short, Unit.kg, repLow: 6, repHigh: 10).workReps, 8, reason: 'default: one miss holds');
    progressRules = const ProgressRules(missesToDrop: 1);
    expect(nextLift(st0, pull, short, Unit.kg, repLow: 6, repHigh: 10).workReps, 6, reason: 'after 1 miss: back to the bottom');
    progressRules = const ProgressRules(missesToDrop: 3);
    expect(nextLift(st0.copyWith(misses: 1), pull, short, Unit.kg, repLow: 6, repHigh: 10).workReps, 8, reason: '2 of 3: still holds');
  });
}
