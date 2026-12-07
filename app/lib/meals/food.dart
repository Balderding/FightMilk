import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart' show AssetBundle, rootBundle;

import 'entry.dart' show MyFood;

/// The bundled food list (USDA FoodData Central, FNDDS 2021-2023, public domain), built by
/// tools/gen_foods.py into assets/foods.json.gz, plus the user's own foods merged in.

/// A household measure of a food: "1 cup, cooked" = 158 g.
class Portion {
  final String label;
  final double grams;
  const Portion(this.label, this.grams);

  Map<String, dynamic> toJson() => {'label': label, 'grams': grams};
  factory Portion.fromJson(Map<String, dynamic> j) => Portion(j['label'] as String? ?? '', (j['grams'] as num? ?? 0).toDouble());

  @override
  String toString() => '$label ($grams g)';
}

/// One food with its numbers per 100 g. [source] is 'fndds' (bundled list), 'custom' (made by the
/// user), 'recipe' (a dish the user built from ingredients) or 'ai' (an AI estimate the user kept).
class Food {
  final String id;
  final String name;
  final List<String> alt; // other search names, lower case
  final double kcal100, p100, c100, f100;
  final double a100; // alcohol g per 100 g (7 kcal/g); 0 for most foods
  final double? fiber100; // g per 100 g when known (the person's own foods); null = not known
  final List<Portion> portions; // the first is the typical portion when the list has one
  final String source;
  final int rank; // bigger = everyday staple, wins search ties

  Food({
    required this.id,
    required this.name,
    this.alt = const [],
    required this.kcal100,
    required this.p100,
    required this.c100,
    required this.f100,
    this.a100 = 0,
    this.fiber100,
    this.portions = const [],
    this.source = 'custom',
    this.rank = 0,
  });

  /// One of the person's own foods (search gives these a small boost).
  bool get isMine => source == 'custom' || source == 'recipe';

  /// The portion to offer first: the typical one, else 100 g.
  Portion get defaultPortion => portions.isNotEmpty ? portions.first : const Portion('100 g', 100);

  double kcalFor(double grams) => kcal100 * grams / 100;
  double proteinFor(double grams) => p100 * grams / 100;
  double carbsFor(double grams) => c100 * grams / 100;
  double fatFor(double grams) => f100 * grams / 100;
  double? fiberFor(double grams) => fiber100 == null ? null : fiber100! * grams / 100;

  /// kcal from the macros (4/4/9, alcohol 7).
  double get kcalFromMacros => 4 * p100 + 4 * c100 + 9 * f100 + 7 * a100;

  /// True when kcal and 4P+4C+9F+7A agree within 15 % (or 15 kcal for very light foods).
  bool get kcalAgrees => (kcalFromMacros - kcal100).abs() <= (0.15 * kcal100 > 15 ? 0.15 * kcal100 : 15);

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        if (alt.isNotEmpty) 'alt': alt,
        'kcal100': kcal100,
        'p100': p100,
        'c100': c100,
        'f100': f100,
        if (a100 > 0) 'a100': a100,
        if (fiber100 != null) 'fiber100': fiber100,
        'portions': [for (final p in portions) p.toJson()],
        'source': source,
        if (rank != 0) 'rank': rank,
      };

  factory Food.fromJson(Map<String, dynamic> j) => Food(
        id: j['id'].toString(),
        name: j['name'] as String? ?? '',
        alt: [for (final a in (j['alt'] as List? ?? const [])) a.toString()],
        kcal100: (j['kcal100'] as num? ?? 0).toDouble(),
        p100: (j['p100'] as num? ?? 0).toDouble(),
        c100: (j['c100'] as num? ?? 0).toDouble(),
        f100: (j['f100'] as num? ?? 0).toDouble(),
        a100: (j['a100'] as num? ?? 0).toDouble(),
        fiber100: (j['fiber100'] as num?)?.toDouble(),
        portions: [for (final p in (j['portions'] as List? ?? const [])) Portion.fromJson((p as Map).cast<String, dynamic>())],
        source: j['source'] as String? ?? 'custom',
        rank: (j['rank'] as num? ?? 0).toInt(),
      );

  @override
  String toString() => 'Food($id, $name)';
}

/// The person's own food as the food list knows it (one helper for the screens and the AI).
/// Own foods get no staple rank: search gives them a small boost of its own (see
/// [_Indexed.score]), so "chicken" still finds the everyday list food first unless the own food's
/// name matches the words closely; with no words typed, own foods lead the list. A recipe (src
/// 'recipe') keeps that source, so screens can say "one of my recipes"; it searches as an own food.
Food foodOfMine(MyFood m) => Food(
      id: m.id,
      name: m.name,
      kcal100: m.kcal100,
      p100: m.p100,
      c100: m.c100,
      f100: m.f100,
      fiber100: m.fiber100,
      portions: [for (final p in m.portions) Portion(p.name, p.grams)],
      source: m.src == 'recipe' ? 'recipe' : 'custom',
    );

/// The id a diary entry keeps for [f]: 'b:<id>' for the bundled list, the own food's id else.
String entryFoodId(Food f) => f.source == 'fndds' ? 'b:${f.id}' : f.id;

/// Words people use that the US list spells differently (query side only).
const Map<String, String> _synonyms = {
  'yoghurt': 'yogurt',
  'yoghurts': 'yogurt',
  'aubergine': 'eggplant',
  'courgette': 'zucchini',
  'prawn': 'shrimp',
  'prawns': 'shrimp',
  'mince': 'ground',
  'minced': 'ground',
  'coriander': 'cilantro',
  'rocket': 'arugula',
  'crisps': 'potato chips',
  'omelette': 'omelet',
  'porridge': 'oatmeal',
  'wholemeal': 'whole wheat',
  'icecream': 'ice cream',
};

String _singular(String w) {
  if (w.length > 4 && w.endsWith('ies')) return '${w.substring(0, w.length - 3)}y';
  if (w.length > 4 && w.endsWith('oes')) return w.substring(0, w.length - 2);
  if (w.length > 3 && w.endsWith('s') && !w.endsWith('ss') && !w.endsWith('us')) return w.substring(0, w.length - 1);
  return w;
}

final RegExp _split = RegExp(r'[^a-z0-9%]+');

/// Lower case, split on anything that is not a letter, digit or %, and make plurals singular
/// ("Eggs, scrambled" -> [egg, scrambled]).
List<String> foodTokens(String s) => [for (final w in s.toLowerCase().split(_split)) if (w.isNotEmpty) _singular(w)];

List<String> _queryTokens(String q) {
  final out = <String>[];
  for (final w in q.toLowerCase().split(_split)) {
    if (w.isEmpty) continue;
    final syn = _synonyms[w];
    if (syn != null) {
      out.addAll(foodTokens(syn));
    } else {
      out.add(_singular(w));
    }
  }
  return out;
}

/// Search index of one food (built once at load).
class _Indexed {
  final Food food;
  final List<String> nameTokens;
  final String nameJoined;
  final List<String> firstSegment; // tokens before the first comma: "Chicken breast"
  final String firstJoined;
  final List<String> alts; // each alt as joined tokens
  final Set<String> allTokens;
  final int penalty; // baby food / formula / brand names sink

  _Indexed._(this.food, this.nameTokens, this.nameJoined, this.firstSegment, this.firstJoined, this.alts, this.allTokens, this.penalty);

  factory _Indexed(Food f) {
    final nt = foodTokens(f.name);
    final comma = f.name.indexOf(',');
    final fs = foodTokens(comma < 0 ? f.name : f.name.substring(0, comma));
    final alts = [for (final a in f.alt) foodTokens(a).join(' ')];
    final all = {...nt, for (final a in alts) ...a.split(' ')}..remove('');
    final ln = f.name.toLowerCase();
    var pen = 0;
    if (ln.contains('baby food') || ln.contains('infant formula')) pen += 300;
    if (ln.contains('(')) pen += 30; // brand names in brackets
    return _Indexed._(f, nt, nt.join(' '), fs, fs.join(' '), alts, all, pen);
  }

  bool _has(String t) {
    for (final w in allTokens) {
      if (w.startsWith(t)) return true;
    }
    return false;
  }

  /// null when a query word is missing; else a score (bigger = better).
  int? score(List<String> q, String qp) {
    for (final t in q) {
      if (!_has(t)) return null;
    }
    var s = food.rank * 4;
    if (food.isMine) {
      s += 150; // a small boost for the person's own foods
      // the own food's name is what was typed ("chicken" for an own food called "Chicken"): it
      // wins over the everyday list food of that name
      if (nameJoined == qp || firstJoined == qp) s += 800; // beats a staple's alias match (rice: rank 60 + alias)
    }
    if (alts.contains(qp)) {
      s += 600;
    } else if (alts.any((a) => a.startsWith(qp))) {
      s += 200;
    }
    if (firstJoined == qp) s += 400;
    if (nameJoined.startsWith(qp)) s += 250;
    if (q.every((t) => firstSegment.any((w) => w.startsWith(t)))) s += 150;
    for (final t in q) {
      if (allTokens.contains(t)) s += 40;
    }
    if (nameTokens.isNotEmpty && nameTokens.first == q.first) s += 100;
    s -= 4 * nameTokens.length;
    return s - penalty;
  }
}

class FoodList {
  static const assetPath = 'assets/foods.json.gz';

  /// Shown in the licences screen and README.
  static const attribution = 'Food data: USDA FoodData Central, FNDDS 2021-2023, public domain.';

  final List<Food> all;
  final String source; // e.g. "USDA FoodData Central, FNDDS 2021-2023 (...)"
  final String release; // FDC release date of the data
  final String downloaded; // when tools/gen_foods.py fetched it
  final Set<String> kcalFlagged; // ids USDA lists with kcal off 4P+4C+9F (kept as is)
  final Map<String, Food> _byId;
  final List<_Indexed> _index;

  FoodList._(this.all, this.source, this.release, this.downloaded, this.kcalFlagged)
      : _byId = {for (final f in all) f.id: f},
        _index = [for (final f in all) _Indexed(f)];

  int get length => all.length;

  static Future<FoodList>? _loading;

  /// The bundled list, read once and cached. Unzipping and parsing (~1 MB JSON) run on a
  /// background isolate so the UI does not stutter.
  static Future<FoodList> load({AssetBundle? bundle}) => _loading ??= () async {
        final data = await (bundle ?? rootBundle).load(assetPath);
        final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
        try {
          return await compute(fromGzipBytes, bytes);
        } catch (_) {
          return fromGzipBytes(bytes); // e.g. where isolates are not available
        }
      }();

  /// Forget the cached list (tests).
  static void resetCache() => _loading = null;

  static FoodList fromGzipBytes(Uint8List bytes) => fromJsonString(utf8.decode(gzip.decode(bytes)));

  static FoodList fromJsonString(String s) {
    final j = jsonDecode(s) as Map<String, dynamic>;
    final foods = <Food>[];
    for (final r in (j['foods'] as List)) {
      final row = r as List;
      foods.add(Food(
        id: row[0] as String,
        name: row[1] as String,
        alt: [for (final a in row[2] as List) a as String],
        kcal100: (row[3] as num).toDouble(),
        p100: (row[4] as num).toDouble(),
        c100: (row[5] as num).toDouble(),
        f100: (row[6] as num).toDouble(),
        portions: [for (final p in row[7] as List) Portion((p as List)[0] as String, (p[1] as num).toDouble())],
        rank: (row[8] as num).toInt(),
        a100: row.length > 9 ? (row[9] as num).toDouble() : 0,
        source: 'fndds',
      ));
    }
    return FoodList._(foods, j['source'] as String? ?? '', j['release'] as String? ?? '', j['downloaded'] as String? ?? '',
        {for (final x in (j['kcalFlagged'] as List? ?? const [])) x as String});
  }

  /// A list from foods in memory (tests, or custom foods alone).
  factory FoodList.of(List<Food> foods) => FoodList._(List.unmodifiable(foods), '', '', '', const {});

  /// The bundled foods plus the user's own (from the database). A custom food with the same id
  /// as a bundled one replaces it.
  FoodList withCustom(List<Food> custom) {
    if (custom.isEmpty) return this;
    final ids = {for (final c in custom) c.id};
    return FoodList._([...custom, for (final f in all) if (!ids.contains(f.id)) f], source, release, downloaded, kcalFlagged);
  }

  Food? byId(String id) => _byId[id];

  /// Foods matching every word of [q] (any order, word starts, plurals and a few UK words
  /// understood), best first: the user's own and everyday staples before rare dishes.
  /// An empty query gives the staples.
  List<Food> search(String q, {int limit = 30}) {
    final qt = _queryTokens(q);
    final scored = <(int, _Indexed)>[];
    if (qt.isEmpty) {
      for (final x in _index) {
        if (x.food.rank > 0 || x.food.isMine) scored.add((x.food.rank + (x.food.isMine ? 1000 : 0), x));
      }
    } else {
      final qp = qt.join(' ');
      for (final x in _index) {
        final s = x.score(qt, qp);
        if (s != null) scored.add((s, x));
      }
    }
    scored.sort((a, b) {
      final c = b.$1.compareTo(a.$1);
      if (c != 0) return c;
      final l = a.$2.food.name.length.compareTo(b.$2.food.name.length);
      return l != 0 ? l : a.$2.food.id.compareTo(b.$2.food.id);
    });
    return [for (final x in scored.take(limit)) x.$2.food];
  }
}
