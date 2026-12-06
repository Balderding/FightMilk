import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:workout/meals/food.dart';

/// The bundled food list (USDA FNDDS 2021-2023, tools/gen_foods.py) and its search.
void main() {
  final bytes = File('assets/foods.json.gz').readAsBytesSync();
  final list = FoodList.fromGzipBytes(bytes);
  String? first(String q) {
    final r = list.search(q, limit: 1);
    return r.isEmpty ? null : r.first.id;
  }

  test('asset is small, complete and records its source', () {
    expect(bytes.length, lessThan(400 * 1024), reason: 'asset ${bytes.length} B');
    expect(list.length, greaterThan(5000));
    expect(list.source, contains('FNDDS 2021-2023'));
    expect(list.release, '2024-10-31');
    expect(list.downloaded, matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
    expect(FoodList.attribution, contains('public domain'));
    expect({for (final f in list.all) f.id}.length, list.length, reason: 'ids are unique');
    expect(list.all.every((f) => f.source == 'fndds' && f.name.isNotEmpty), isTrue);
  });

  test('load() reads the asset through the bundle, once', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    FoodList.resetCache();
    final a = await FoodList.load();
    final b = await FoodList.load();
    expect(identical(a, b), isTrue);
    expect(a.length, list.length);
    expect(a.byId('63107010')!.name, 'Banana, raw');
  });

  test('every food has sane numbers', () {
    final off = <String>[];
    for (final f in list.all) {
      for (final v in [f.kcal100, f.p100, f.c100, f.f100, f.a100]) {
        expect(v, greaterThanOrEqualTo(0), reason: f.name);
      }
      expect(f.kcal100, lessThanOrEqualTo(902), reason: '${f.name}: more than pure fat');
      expect(f.p100 + f.c100 + f.f100 + f.a100, lessThanOrEqualTo(100.5), reason: '${f.name}: macros over 100 g');
      if (!f.kcalAgrees) off.add(f.id);
    }
    // the few USDA keeps with food-specific factors are listed in the file, nothing else is off
    expect(off.toSet().difference(list.kcalFlagged), isEmpty);
    expect(list.kcalFlagged.difference(off.toSet()), isEmpty);
    expect(off.length, lessThan(list.length ~/ 100));
    final beer = list.byId('93101000')!;
    expect(beer.a100, greaterThan(0));
    expect(beer.kcalAgrees, isTrue, reason: 'alcohol counts 7 kcal/g');
  });

  test('portions: grams positive, typical first, labels unique', () {
    var withPortions = 0;
    for (final f in list.all) {
      if (f.portions.isNotEmpty) withPortions++;
      expect(f.portions.length, lessThanOrEqualTo(8));
      expect(f.portions.map((p) => p.label).toSet().length, f.portions.length, reason: f.name);
      for (final p in f.portions) {
        expect(p.grams, greaterThan(0), reason: '${f.name} ${p.label}');
        expect(p.grams, lessThan(5000), reason: '${f.name} ${p.label}');
        expect(p.label.toLowerCase(), isNot(startsWith('guideline')));
      }
      final t = f.portions.indexWhere((p) => p.label == 'typical portion');
      expect(t <= 0, isTrue, reason: '${f.name}: typical portion comes first');
    }
    expect(withPortions, greaterThan(list.length * 0.98));
    final banana = list.byId('63107010')!;
    expect(banana.portions.any((p) => p.label == '1 banana' && p.grams > 100 && p.grams < 150), isTrue);
    expect(banana.defaultPortion.label, 'typical portion');
    final egg = list.byId('31103010')!;
    expect(egg.portions.firstWhere((p) => p.label == '1 egg').grams, closeTo(50, 1));
    // scaling
    expect(egg.kcalFor(100), egg.kcal100);
    expect(egg.proteinFor(50), closeTo(egg.p100 / 2, 1e-9));
    expect(Food(id: 'x', name: 'x', kcal100: 100, p100: 0, c100: 25, f100: 0).defaultPortion.grams, 100);
  });

  test('everyday words find the everyday food first', () {
    const want = {
      'chicken breast': '24122131', // baked/roasted, skin not eaten
      'rice': '56205008', // white, cooked, no added fat
      'banana': '63107010',
      'oats': '57602100',
      'eggs': '31103010', // boiled or poached
      'pizza': '58106225', // cheese, restaurant, medium crust
      'protein shake': '95120010',
      'milk': '11112110', // 2%
      'bread': '51101000',
      'apple': '63101000',
      'salmon': '26137120',
      'tuna': '26155110',
      'greek yogurt': '11411420',
      'cottage cheese': '14204010',
      'pasta': '56130000',
      'potato': '71508001',
      'broccoli': '72201211',
      'steak': '21102170',
      'peanut butter': '42202000',
      'coffee': '92101000',
      'avocado': '63105010',
      'beer': '93101000',
      'orange': '61119010',
      'whey': '95230000',
      'ground beef': '21500100',
    };
    final wrong = <String>[];
    want.forEach((q, id) {
      final got = first(q);
      if (got != id) wrong.add('$q -> $got ${list.byId(got ?? '')?.name} (want $id ${list.byId(id)?.name})');
    });
    expect(wrong, isEmpty);
  });

  test('search: any order, case, plurals, UK words, prefixes, nothing', () {
    expect(first('breast chicken'), '24122131');
    expect(first('  Chicken   BREAST! '), '24122131');
    expect(first('egg'), first('eggs'));
    expect(first('potatoes'), '71508001');
    expect(first('yoghurt greek'), '11411420');
    expect(list.search('prawns').first.name.toLowerCase(), contains('shrimp'));
    expect(list.search('porridge').first.name.toLowerCase(), contains('oatmeal'));
    expect(list.search('chick').first.name.toLowerCase(), startsWith('chicken'));
    expect(list.search('pizza', limit: 5), hasLength(5));
    expect(list.search('pizza', limit: 50).every((f) => f.name.toLowerCase().contains('pizza') || f.alt.any((a) => a.contains('pizza'))), isTrue);
    expect(list.search('qqqzzz'), isEmpty);
    final staples = list.search('', limit: 10);
    expect(staples, hasLength(10));
    expect(staples.every((f) => f.rank > 0), isTrue);
  });

  test('search is fast enough to run on every key press', () {
    final sw = Stopwatch()..start();
    for (final q in ['c', 'ch', 'chi', 'chic', 'chick', 'chicke', 'chicken', 'chicken b', 'chicken br', 'chicken breast']) {
      list.search(q);
    }
    expect(sw.elapsedMilliseconds, lessThan(1500)); // 10 queries; typically far less on a desktop
  });

  test('custom foods merge, win ties, replace by id, round-trip as JSON', () {
    final mine = Food(
      id: 'c1',
      name: 'My protein oats',
      alt: const ['oats'],
      kcal100: 380,
      p100: 30,
      c100: 50,
      f100: 6,
      portions: const [Portion('1 bowl', 90)],
      source: 'custom',
    );
    final merged = list.withCustom([mine]);
    expect(merged.length, list.length + 1);
    expect(merged.byId('c1'), same(mine));
    expect(merged.search('protein oats').first.id, 'c1');
    expect(merged.search('oats', limit: 10).map((f) => f.id), contains('c1'));
    expect(merged.search('', limit: 1).single.id, 'c1', reason: 'own foods lead the empty-query list');
    expect(list.byId('c1'), isNull, reason: 'the bundled list is not changed');
    final over = Food(id: '63107010', name: 'Banana (my scale)', kcal100: 90, p100: 1, c100: 22, f100: 0, source: 'custom');
    final m2 = list.withCustom([over]);
    expect(m2.length, list.length);
    expect(m2.byId('63107010')!.name, 'Banana (my scale)');
    expect(identical(list.withCustom(const []), list), isTrue);
    final back = Food.fromJson(mine.toJson());
    expect(back.toJson(), mine.toJson());
    expect(back.portions.single.grams, 90);
    expect(FoodList.of([mine]).search('protein').single.id, 'c1');
  });
}
