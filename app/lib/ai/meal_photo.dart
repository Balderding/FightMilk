// Meal photos: one strict JSON shape for every service, the prompt, reply checks and repair,
// the photo clean-up (upright, 1280 px, no metadata) and the per-feature model choice.
// No Flutter imports: the screens (M2) call these functions.
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

import 'ai.dart';

// ---------------------------------------------------------------------------------------------
// The JSON shape. Every field required, nothing nullable, no unions, no range keywords
// (Claude answers 400 to minimum/maximum): ranges are checked in the app (MealPhotoResult.parse).
// Keep it byte-identical between calls so the services can cache the compiled grammar.

Map<String, dynamic> _macros() => {
      'type': 'object',
      'additionalProperties': false,
      'required': ['kcal', 'protein_g', 'carbs_g', 'fat_g'],
      'properties': {
        'kcal': {'type': 'number'},
        'protein_g': {'type': 'number'},
        'carbs_g': {'type': 'number'},
        'fat_g': {'type': 'number'},
      },
    };

/// Picture problems the model may name (compared without case; unknown ones are dropped).
const mealImageIssues = [
  'blurry',
  'too_dark',
  'too_far',
  'food_hidden',
  'no_size_reference',
  'partly_eaten',
  'several_plates',
  'packaging_only',
  'not_food',
];

final Map<String, dynamic> mealSchema = {
  'type': 'object',
  'additionalProperties': false,
  'required': ['is_food', 'items', 'totals', 'questions', 'image_quality'],
  'properties': {
    'is_food': {'type': 'boolean'},
    'items': {
      'type': 'array',
      'items': {
        'type': 'object',
        'additionalProperties': false,
        'required': ['name', 'portion_g', 'household_measure', 'per_100g', 'kcal', 'protein_g', 'carbs_g', 'fat_g', 'fiber_g', 'alcohol_g', 'confidence', 'basis', 'notes'],
        'properties': {
          'name': {'type': 'string', 'description': "Plain food name, e.g. 'white rice, boiled'"},
          'portion_g': {'type': 'number', 'description': 'Estimated edible grams on the plate'},
          'household_measure': {'type': 'string', 'description': "e.g. '1 cup', '2 slices', 'palm-sized piece'"},
          'per_100g': _macros(),
          'kcal': {'type': 'number'},
          'protein_g': {'type': 'number'},
          'carbs_g': {'type': 'number'},
          'fat_g': {'type': 'number'},
          'fiber_g': {'type': 'number', 'description': 'Fibre in grams for the portion; 0 if not known'},
          'alcohol_g': {'type': 'number', 'description': 'Alcohol in grams for the portion (7 kcal per gram); 0 if none'},
          'confidence': {'type': 'number', 'description': '0 to 1: how sure the food AND the amount are right'},
          'basis': {'type': 'string', 'description': "One short phrase: what the per-100g values assume, e.g. 'cooked, skin off'"},
          'notes': {'type': 'string', 'description': 'Short; empty string if nothing to add'},
        },
      },
    },
    'totals': _macros(),
    'questions': {
      'type': 'array',
      'description': 'At most 3 questions whose answers would change the numbers the most',
      'items': {
        'type': 'object',
        'additionalProperties': false,
        'required': ['text', 'options', 'item_name', 'kcal_swing'],
        'properties': {
          'text': {'type': 'string', 'description': "e.g. 'Was it cooked in oil or butter?'"},
          'options': {
            'type': 'array',
            'items': {'type': 'string'},
            'description': '2-4 one-tap answers'
          },
          'item_name': {'type': 'string', 'description': 'Which item it affects; empty if the whole meal'},
          'kcal_swing': {'type': 'number', 'description': 'Rough kcal difference between the answers'},
        },
      },
    },
    'image_quality': {
      'type': 'object',
      'additionalProperties': false,
      'required': ['usable', 'issues', 'note'],
      'properties': {
        'usable': {'type': 'boolean'},
        'issues': {
          'type': 'array',
          'items': {'type': 'string', 'enum': mealImageIssues},
        },
        'note': {'type': 'string'},
      },
    },
  },
};

/// The same for every person and every photo (so prompt caching can work later). No
/// "reasoning" / "step by step" field: that can trigger a reasoning_extraction refusal.
const mealSystemPrompt = '''You estimate what is in a meal photo for a fitness app. The person will check and correct your answer, so honest uncertainty is more useful than confident guesses.

For each separate food you can see:
- Name it plainly, including how it looks cooked (fried, boiled, grilled, raw) when you can tell.
- Estimate the edible weight in grams. Use size cues in the picture (plate ~26 cm, fork ~19 cm, hand, can, packaging) and say in household_measure what you based it on.
- Large servings are often underestimated: check how much of the plate the food covers and how deep it is piled before you settle on the grams.
- Give typical values per 100 g for that food as prepared (standard food-table values, e.g. USDA-style), then the amounts for the portion = per_100g x portion_g / 100.
- If a brand or restaurant chain is shown or named, use its published values and say so in basis.
- confidence: 0.9+ only if both the food and the amount are clear; 0.5 when the amount is a rough guess; under 0.3 when you are guessing what the food is.
- Count what you cannot see but is very likely there (cooking oil, butter, dressing, sauce, sugar in a drink) as its own item with low confidence, or ask about it.
- For a drink with alcohol give its alcohol in alcohol_g (7 kcal per gram, counted in kcal); 0 for everything else.

Ask at most 3 questions, only ones whose answer changes the total by a meaningful amount (cooking oil, portion eaten, sauce, drink contents). Give 2-4 short answer options for each.

If the picture is blurry, dark, far away or the food is hidden, say so in image_quality and lower the confidence; do not invent items you cannot see. If there is no food, set is_food false and return no items. Never describe or comment on people in the picture.
totals = the sum of the items. Use metric units.''';

/// Own servers get no enforced shape, so they read it.
const mealShapeHint = '''

Answer with JSON only, no other text, in exactly this shape:
{"is_food":true,"items":[{"name":"","portion_g":0,"household_measure":"","per_100g":{"kcal":0,"protein_g":0,"carbs_g":0,"fat_g":0},"kcal":0,"protein_g":0,"carbs_g":0,"fat_g":0,"fiber_g":0,"alcohol_g":0,"confidence":0.5,"basis":"","notes":""}],"totals":{"kcal":0,"protein_g":0,"carbs_g":0,"fat_g":0},"questions":[{"text":"","options":["",""],"item_name":"","kcal_swing":0}],"image_quality":{"usable":true,"issues":[],"note":""}}''';

/// The most photos in one send (plate + label, or before and after).
const mealPhotosMax = 3;

/// The text that goes with the photo: what changes per photo stays here, not in the system prompt.
/// [photos] > 1: several photos of ONE meal (the words say how to count them).
String mealUserText({String? note, String? slot, int photos = 1}) {
  final b = StringBuffer(photos > 1
      ? 'Meal photos ($photos): all of one meal, e.g. the plate and its label, or before and after. '
          'Count each food once; if a photo shows what was left over, count only what was eaten.'
      : 'Meal photo.');
  if (slot != null && slot.trim().isNotEmpty) b.write(' Meal: ${slot.trim()}.');
  final n = (note ?? '').replaceAll(RegExp(r'\s+'), ' ').replaceAll('"', "'").trim();
  if (n.isNotEmpty) b.write(' Note from the person: "${n.length > 300 ? n.substring(0, 300) : n}".');
  b.write(' Units: metric.');
  return b.toString();
}

/// The system prompt a service gets (own servers also get the shape in words).
String mealSystemFor(AiConfig c) => c.kind == AiKind.local ? '$mealSystemPrompt$mealShapeHint' : mealSystemPrompt;

// ---------------------------------------------------------------------------------------------
// "What did I eat?": the meal in the person's own words, no photo. Same JSON shape, so the
// reply is read and checked by the same code as a photo's.

/// The longest description sent (characters).
const mealWordsMax = 1000;

/// The same for every person (prompt caching): the words version of [mealSystemPrompt].
const mealWordsSystemPrompt = '''You estimate what is in a meal the person describes in their own words, for a fitness app. The person will check and correct your answer, so honest uncertainty is more useful than confident guesses.

For each separate food or drink they mention:
- Name it plainly, including how it was cooked when they say or it is usual (fried, boiled, grilled, raw).
- Estimate the edible weight in grams. Use the amounts they give (2 eggs, a large bowl, 330 ml can, a slice); with no amount, assume one ordinary portion and say so in household_measure.
- Large servings are often underestimated: take the amounts they state at full size and do not shrink them.
- Give typical values per 100 g for that food as prepared (standard food-table values, e.g. USDA-style), then the amounts for the portion = per_100g x portion_g / 100.
- If a brand or restaurant chain is named, use its published values and say so in basis.
- confidence: 0.9+ only if both the food and the amount are clear; 0.5 when the amount is a rough guess; under 0.3 when you are guessing what the food is.
- Count what is very likely there but not said (cooking oil, butter on toast, milk and sugar in coffee, dressing) as its own item with low confidence, or ask about it.
- For a drink with alcohol give its alcohol in alcohol_g (7 kcal per gram, counted in kcal); 0 for everything else.

Ask at most 3 questions, only ones whose answer changes the total by a meaningful amount (portion size, cooking oil, sauce, drink contents). Give 2-4 short answer options for each.

There is no picture: set image_quality usable true, issues empty, note empty. If the words describe no food or drink, set is_food false and return no items.
totals = the sum of the items. Use metric units.''';

/// The text sent for a described meal: the person's words (cleaned, cut to [mealWordsMax]),
/// the meal slot and the answers to the AI's questions.
String mealWordsText(String words, {String? note, String? slot}) {
  final b = StringBuffer('Meal described in words.');
  if (slot != null && slot.trim().isNotEmpty) b.write(' Meal: ${slot.trim()}.');
  final w = words.replaceAll(RegExp(r'\s+'), ' ').replaceAll('"', "'").trim();
  b.write(' What the person ate: "${w.length > mealWordsMax ? w.substring(0, mealWordsMax) : w}".');
  final n = (note ?? '').replaceAll(RegExp(r'\s+'), ' ').replaceAll('"', "'").trim();
  if (n.isNotEmpty) b.write(' More from the person: "${n.length > 300 ? n.substring(0, 300) : n}".');
  b.write(' Units: metric.');
  return b.toString();
}

/// The system prompt for a described meal (own servers also get the shape in words).
String mealWordsSystemFor(AiConfig c) => c.kind == AiKind.local ? '$mealWordsSystemPrompt$mealShapeHint' : mealWordsSystemPrompt;

// ---------------------------------------------------------------------------------------------
// The result

enum MealPhotoStatus {
  /// items to check and save
  ok,

  /// no food found or the photo could not be read: retake or type
  notFood,

  /// this AI can't see pictures (on-phone model, chat app, own server without vision): type the meal
  cantSeePhotos,

  /// the request or the answer failed; [MealPhotoResult.message] says why
  failed,
}

/// What an item's numbers went through. Any flag = show it as "check me".
abstract final class MealFlag {
  static const missing = 'missing'; // fields were missing; defaults filled in
  static const negative = 'negative'; // a negative number became 0
  static const portion = 'portion'; // grams outside 1..2000: "Is this right?"
  static const per100 = 'per100'; // impossible per-100 g values (kcal > 900 or P+C+F > 100 g)
  static const math = 'math'; // the model's own item numbers were off by more than 10 %
  static const energy = 'energy'; // kcal did not fit 4P + 4C + 9F; set from the macros
  static const confidence = 'confidence'; // confidence was outside 0..1
}

class MealPhotoItem {
  final String name;
  final double grams;
  final String measure; // household measure, e.g. '1 cup'
  final double kcal100, p100, c100, f100;
  final double kcal, p, c, f; // for [grams], worked out by the app from the per-100 g values
  final double? fiber100, fiber; // fibre per 100 g and for [grams]; null when the AI gave none
  final double confidence; // 0..1
  final String basis;
  final String notes;
  final Set<String> flags;

  const MealPhotoItem({
    required this.name,
    required this.grams,
    this.measure = '',
    required this.kcal100,
    required this.p100,
    required this.c100,
    required this.f100,
    required this.kcal,
    required this.p,
    required this.c,
    required this.f,
    this.fiber100,
    this.fiber,
    required this.confidence,
    this.basis = '',
    this.notes = '',
    this.flags = const {},
  });

  /// Shown highlighted, unticked by default.
  bool get lowConfidence => confidence < 0.4;
  bool get checkMe => flags.isNotEmpty;

  /// The AI gave numbers for the item but no grams and no per-100 g values: its numbers are for
  /// the whole portion and stay as they are whatever amount is typed (never a silent 0 kcal).
  bool get portionLess => kcal100 == 0 && p100 == 0 && c100 == 0 && f100 == 0 && (kcal > 0 || p > 0 || c > 0 || f > 0);

  /// The numbers for [g] grams: from the per-100 g values, or the item's own for [portionLess].
  double kcalAt(double g) => portionLess ? kcal : kcal100 * g / 100;
  double pAt(double g) => portionLess ? p : p100 * g / 100;
  double cAt(double g) => portionLess ? c : c100 * g / 100;
  double fAt(double g) => portionLess ? f : f100 * g / 100;
  double? fiberAt(double g) => portionLess ? fiber : (fiber100 == null ? null : fiber100! * g / 100);

  /// The same food, another portion: every number follows from the per-100 g values. A
  /// [portionLess] item keeps its own numbers, and the first amount given sets its per-100 g values.
  MealPhotoItem withGrams(double g) {
    final x = g < 0 ? 0.0 : g;
    if (portionLess) {
      if (x <= 0) return this;
      final k = 100 / x;
      return MealPhotoItem(
        name: name,
        grams: x,
        measure: measure,
        kcal100: kcal * k,
        p100: p * k,
        c100: c * k,
        f100: f * k,
        kcal: kcal,
        p: p,
        c: c,
        f: f,
        fiber100: fiber == null ? null : fiber! * k,
        fiber: fiber,
        confidence: confidence,
        basis: basis,
        notes: notes,
        flags: flags.difference({MealFlag.portion}),
      );
    }
    return MealPhotoItem(
      name: name,
      grams: x,
      measure: measure,
      kcal100: kcal100,
      p100: p100,
      c100: c100,
      f100: f100,
      kcal: kcal100 * x / 100,
      p: p100 * x / 100,
      c: c100 * x / 100,
      f: f100 * x / 100,
      fiber100: fiber100,
      fiber: fiber100 == null ? null : fiber100! * x / 100,
      confidence: confidence,
      basis: basis,
      notes: notes,
      flags: flags.difference({MealFlag.portion}),
    );
  }

  /// Rough spread for this item, from its confidence (est.: 10 % when sure, up to 60 %).
  double get spread => (0.1 + 0.5 * (1 - confidence)).clamp(0.1, 0.6).toDouble();
}

class MealQuestion {
  final String text;
  final List<String> options; // 2-4 one-tap answers
  final String itemName; // '' = the whole meal
  final double kcalSwing;
  const MealQuestion(this.text, this.options, this.itemName, this.kcalSwing);
}

class MealPhotoResult {
  final MealPhotoStatus status;
  final String message; // plain words for notFood / cantSeePhotos / failed
  final List<MealPhotoItem> items;
  final List<MealQuestion> questions; // at most 3, the biggest kcal swing first
  final bool usable;
  final List<String> imageIssues;
  final String imageNote;

  /// What the model said the totals were (ignored; the app sums the items). Null if not given.
  final double? modelKcal;

  /// What was repaired, for testing logs (never shown as an error).
  final List<String> repairs;

  const MealPhotoResult({
    required this.status,
    this.message = '',
    this.items = const [],
    this.questions = const [],
    this.usable = true,
    this.imageIssues = const [],
    this.imageNote = '',
    this.modelKcal,
    this.repairs = const [],
  });

  factory MealPhotoResult.cantSee(String message) => MealPhotoResult(status: MealPhotoStatus.cantSeePhotos, message: message);
  factory MealPhotoResult.failed(String message) => MealPhotoResult(status: MealPhotoStatus.failed, message: message);

  bool get ok => status == MealPhotoStatus.ok;

  double get kcal => items.fold(0.0, (a, x) => a + x.kcal);
  double get protein => items.fold(0.0, (a, x) => a + x.p);
  double get carbs => items.fold(0.0, (a, x) => a + x.c);
  double get fat => items.fold(0.0, (a, x) => a + x.f);

  /// Totals shown as a range ("photo portions are rough"), rounded to 10 kcal.
  (int, int) get kcalRange {
    var lo = 0.0, hi = 0.0;
    for (final x in items) {
      lo += x.kcal * (1 - x.spread);
      hi += x.kcal * (1 + x.spread);
    }
    return ((lo / 10).floor() * 10, (hi / 10).ceil() * 10);
  }

  /// The model's own total was more than 10 % off the sum of its items (a quality signal).
  bool get totalsMismatch => modelKcal != null && (modelKcal! - kcal).abs() > math.max(0.1 * kcal, 10);

  /// Reads a model's answer, repairs what it can and works out every number again.
  static MealPhotoResult parse(String text) {
    final root = _decode(text);
    if (root == null) return MealPhotoResult.failed('The AI answer could not be read. Try again.');
    final repairs = <String>[];
    for (final k in const ['is_food', 'items', 'totals', 'questions', 'image_quality']) {
      if (!root.containsKey(k)) repairs.add('missing $k');
    }
    final items = <MealPhotoItem>[];
    final rawItems = root['items'];
    if (rawItems is List) {
      for (final m in rawItems) {
        if (m is! Map) {
          repairs.add('item not an object');
          continue;
        }
        final it = _item(m.cast<String, dynamic>(), repairs);
        if (it != null) items.add(it);
      }
    } else if (rawItems != null) {
      repairs.add('items not a list');
    }
    final qs = <MealQuestion>[];
    final rawQ = root['questions'];
    if (rawQ is List) {
      for (final q in rawQ) {
        if (q is! Map) continue;
        final t = _str(q['text']).trim();
        if (t.isEmpty) continue;
        final opts = <String>[];
        final ro = q['options'];
        if (ro is List) {
          for (final o in ro) {
            final s = _str(o).trim();
            if (s.isNotEmpty && !opts.contains(s)) opts.add(s);
          }
        }
        qs.add(MealQuestion(t, opts.length >= 2 ? opts.take(4).toList() : const ['Yes', 'No'], _str(q['item_name']).trim(), (_num(q['kcal_swing']) ?? 0).abs()));
      }
    }
    qs.sort((a, b) => b.kcalSwing.compareTo(a.kcalSwing));
    final iq = root['image_quality'];
    final usable = iq is Map && iq['usable'] is bool ? iq['usable'] as bool : true;
    final issues = <String>[];
    if (iq is Map && iq['issues'] is List) {
      for (final s in iq['issues'] as List) {
        final v = _str(s).trim().toLowerCase();
        if (mealImageIssues.contains(v) && !issues.contains(v)) issues.add(v);
      }
    }
    final note = iq is Map ? _str(iq['note']).trim() : '';
    final totals = root['totals'];
    final modelKcal = totals is Map ? _num(totals['kcal']) : null;
    final isFood = root['is_food'] is bool ? root['is_food'] as bool : items.isNotEmpty;
    final MealPhotoStatus status;
    String message = '';
    if (!isFood) {
      status = MealPhotoStatus.notFood;
      message = 'No food found in this photo. Take it again or type the meal.';
      items.clear();
    } else if (items.isEmpty) {
      status = MealPhotoStatus.notFood;
      final why = [for (final i in issues) i.replaceAll('_', ' ')].join(', ');
      message = "Couldn't read this photo${why.isEmpty ? '' : ' ($why)'}. Take it again or type the meal.";
    } else {
      status = MealPhotoStatus.ok;
    }
    return MealPhotoResult(
      status: status,
      message: message,
      items: items,
      questions: qs.take(3).toList(),
      usable: usable,
      imageIssues: issues,
      imageNote: note,
      modelKcal: modelKcal,
      repairs: repairs,
    );
  }
}

Map<String, dynamic>? _decode(String text) {
  Object? d;
  try {
    d = jsonDecode(text);
  } catch (_) {
    var t = text.replaceAll(RegExp(r'```[a-zA-Z]*'), '');
    final a = t.indexOf('{'), b = t.lastIndexOf('}');
    if (a < 0 || b <= a) return null;
    t = t.substring(a, b + 1);
    try {
      d = jsonDecode(t);
    } catch (_) {
      return null;
    }
  }
  return d is Map ? d.cast<String, dynamic>() : null;
}

String _str(Object? v) => v is String ? v : (v == null ? '' : '$v');

double? _num(Object? v) {
  if (v is num) return v.isFinite ? v.toDouble() : null;
  if (v is String) {
    final x = double.tryParse(v.trim());
    return x != null && x.isFinite ? x : null;
  }
  return null;
}

double _atwater(double p, double c, double f) => 4 * p + 4 * c + 9 * f;

MealPhotoItem? _item(Map<String, dynamic> m, List<String> repairs) {
  final name = _str(m['name']).trim();
  if (name.isEmpty) {
    repairs.add('item without a name dropped');
    return null;
  }
  final flags = <String>{};
  const req = ['name', 'portion_g', 'household_measure', 'per_100g', 'kcal', 'protein_g', 'carbs_g', 'fat_g', 'confidence', 'basis', 'notes'];
  if (req.any((k) => !m.containsKey(k))) flags.add(MealFlag.missing);

  double nonNeg(double? v) {
    if (v == null) return 0;
    if (v < 0) {
      flags.add(MealFlag.negative);
      return 0;
    }
    return v;
  }

  var grams = nonNeg(_num(m['portion_g']));
  if (grams < 1 || grams > 2000) flags.add(MealFlag.portion);

  // fibre for the portion: optional (older replies and own servers may not give it), never more
  // than the portion weighs
  final fibRaw = _num(m['fiber_g']);
  final fib = fibRaw == null ? null : (grams > 0 ? math.min(nonNeg(fibRaw), grams) : nonNeg(fibRaw));
  final fib100 = fib == null || grams <= 0 ? null : fib * 100 / grams;

  // alcohol for the portion (7 kcal/g): optional too (older replies, own servers). A beer's kcal
  // is mostly alcohol, so the energy check counts it; with no alcohol_g at all, an alcoholic
  // drink's kcal above its macros is left as the AI said (never cut to the macros alone).
  final alcRaw = _num(m['alcohol_g']);
  final alc = alcRaw == null ? null : (grams > 0 ? math.min(nonNeg(alcRaw), grams) : nonNeg(alcRaw));
  var a100 = alc == null || grams <= 0 ? 0.0 : alc * 100 / grams;
  final drinkGuess = alcRaw == null && alcoholicDrink.hasMatch(name) && !_noAlcohol.hasMatch(name);

  // the model's own item numbers (only used when the per-100 g values are missing)
  final ownRaw = [_num(m['kcal']), _num(m['protein_g']), _num(m['carbs_g']), _num(m['fat_g'])];
  final own = [for (final v in ownRaw) nonNeg(v)];

  final per = m['per_100g'];
  final perRaw = per is Map ? [_num(per['kcal']), _num(per['protein_g']), _num(per['carbs_g']), _num(per['fat_g'])] : <double?>[null, null, null, null];
  var p100 = [for (final v in perRaw) nonNeg(v)];
  final perMissing = perRaw.every((v) => v == null) || (p100.every((v) => v == 0) && own.any((v) => v > 0));
  if (perMissing) {
    flags.add(MealFlag.missing);
    if (grams > 0) {
      p100 = [for (final v in own) v * 100 / grams];
    } else {
      // no portion and no per-100 g values: keep the item's own numbers, ask for the portion
      return MealPhotoItem(
        name: name,
        grams: 0,
        measure: _str(m['household_measure']).trim(),
        kcal100: 0,
        p100: 0,
        c100: 0,
        f100: 0,
        kcal: own[0],
        p: own[1],
        c: own[2],
        f: own[3],
        fiber: fib,
        confidence: _conf(m['confidence'], flags),
        basis: _str(m['basis']).trim(),
        notes: _str(m['notes']).trim(),
        flags: flags..add(MealFlag.portion),
      );
    }
  }
  var k100 = p100[0], pr100 = p100[1], c100 = p100[2], f100 = p100[3];

  // impossible per-100 g values
  final sum = pr100 + c100 + f100 + a100;
  if (sum > 100) {
    flags.add(MealFlag.per100);
    final s = 100 / sum;
    pr100 *= s;
    c100 *= s;
    f100 *= s;
    a100 *= s;
    k100 = math.min(_atwater(pr100, c100, f100) + 7 * a100, 900);
  }
  if (k100 > 900) {
    flags.add(MealFlag.per100);
    k100 = math.min(_atwater(pr100, c100, f100) + 7 * a100, 900);
  }

  // energy check (Atwater, alcohol at 7 kcal/g) at the portion; fibre and label factors move
  // real kcal ~10 %
  final atw100 = _atwater(pr100, c100, f100) + 7 * a100;
  if (atw100 > 0) {
    final k = k100 * grams / 100, a = atw100 * grams / 100;
    // an alcoholic drink with no alcohol_g: more kcal than its macros is the alcohol, not a mistake
    if ((k - a).abs() > math.max(0.15 * k, 25) && !(drinkGuess && k > a)) {
      flags.add(MealFlag.energy);
      k100 = math.min(atw100, 900);
    }
  } else if (k100 * grams / 100 > 25 && !drinkGuess) {
    flags.add(MealFlag.energy); // kcal with no macros at all: left as it is, but marked
  }

  // the app works out the item from per-100 g x grams; the model's sums are not trusted
  final kcal = k100 * grams / 100, p = pr100 * grams / 100, c = c100 * grams / 100, f = f100 * grams / 100;
  if (!perMissing) {
    final calc = [kcal, p, c, f];
    for (var i = 0; i < 4; i++) {
      final o = ownRaw[i];
      if (o != null && (o - calc[i]).abs() > math.max(0.1 * calc[i], 1)) {
        flags.add(MealFlag.math);
        break;
      }
    }
  }
  return MealPhotoItem(
    name: name,
    grams: grams,
    measure: _str(m['household_measure']).trim(),
    kcal100: k100,
    p100: pr100,
    c100: c100,
    f100: f100,
    kcal: kcal,
    p: p,
    c: c,
    f: f,
    fiber100: fib100,
    fiber: fib100 == null ? null : fib100 * grams / 100,
    confidence: _conf(m['confidence'], flags),
    basis: _str(m['basis']).trim(),
    notes: _str(m['notes']).trim(),
    flags: flags,
  );
}

/// Names of drinks with alcohol (for replies without alcohol_g).
final alcoholicDrink = RegExp(
    r'\b(beers?|lagers?|ales?|stouts?|porters?|ipa|pilsners?|ciders?|wines?|prosecco|champagne|cava|vodka|gin|rum|whiske?y|bourbon|scotch|tequila|brandy|cognac|liqueurs?|sake|cocktails?|margaritas?|mojitos?|spritz|sangria|sherry|mead|martinis?|alcohol|alcoholic)\b',
    caseSensitive: false);
final _noAlcohol = RegExp(r'ginger ale|root beer|alcohol[- ]free|non[- ]?alcoholic|zero alcohol|0[.,]0', caseSensitive: false);

double _conf(Object? v, Set<String> flags) {
  var c = _num(v);
  if (c == null) {
    flags.add(MealFlag.missing);
    return 0.3;
  }
  if (c > 1 && c < 2) {
    c = 1.0; // a small overshoot (1.2) means "sure", not 1.2 % (it was read as 0.012)
    flags.add(MealFlag.confidence);
  } else if (c >= 2) {
    c = c / 100; // a 0-100 scale
    flags.add(MealFlag.confidence);
  }
  if (c < 0 || c > 1) flags.add(MealFlag.confidence);
  return c.clamp(0.0, 1.0).toDouble();
}

// ---------------------------------------------------------------------------------------------
// The photo: upright, 1280 px long edge, JPEG q85, no metadata at all

class MealPhotoError implements Exception {
  final String message;
  MealPhotoError(this.message);
  @override
  String toString() => message;
}

/// Turns the photo upright (EXIF orientation), shrinks it to [longEdge] px on the long side,
/// and encodes a fresh JPEG with NO metadata (no EXIF, XMP, GPS, ICC, comments).
/// Slow on a big photo in pure Dart: call [prepareMealPhotoInBackground] from the UI.
Uint8List prepareMealPhoto(Uint8List original, {int longEdge = 1280, int quality = 85}) {
  final img.Image? src;
  try {
    src = img.decodeImage(original);
  } catch (_) {
    throw MealPhotoError('This photo could not be read. Try a JPEG or PNG photo.');
  }
  if (src == null) throw MealPhotoError('This photo could not be read. Try a JPEG or PNG photo.');
  // the JPEG decoder already turns the pixels; this covers other formats that carry EXIF
  var im = img.bakeOrientation(src);
  final w = im.width, h = im.height;
  if (math.max(w, h) > longEdge) {
    im = w >= h
        ? img.copyResize(im, width: longEdge, interpolation: img.Interpolation.average)
        : img.copyResize(im, height: longEdge, interpolation: img.Interpolation.average);
  }
  // the image package writes image.exif back into the JPEG: clear it, and the rest
  im.exif = img.ExifData();
  im.iccProfile = null;
  im.textData = null;
  return stripJpegMetadata(img.encodeJpg(im, quality: quality));
}

/// [prepareMealPhoto] off the UI thread.
Future<Uint8List> prepareMealPhotoInBackground(Uint8List original) => Isolate.run(() => prepareMealPhoto(original));

/// Removes every APP1-APP15 segment (EXIF, XMP, ICC, ...) and comment from a JPEG, and an
/// APP0 that carries a thumbnail. Only the header is touched; the picture data is copied as is.
/// Throws [MealPhotoError] for something that is not a well-formed JPEG.
Uint8List stripJpegMetadata(Uint8List b) {
  if (b.length < 4 || b[0] != 0xFF || b[1] != 0xD8) throw MealPhotoError('Not a JPEG photo.');
  final out = BytesBuilder(copy: false)..add(const [0xFF, 0xD8]);
  var i = 2;
  while (i < b.length) {
    if (b[i] != 0xFF) throw MealPhotoError('This photo is damaged.');
    var j = i;
    while (j < b.length && b[j] == 0xFF) {
      j++; // fill bytes
    }
    if (j >= b.length) break;
    final mk = b[j];
    if (mk == 0xD9) {
      out.add(const [0xFF, 0xD9]);
      return out.toBytes();
    }
    if ((mk >= 0xD0 && mk <= 0xD7) || mk == 0x01) {
      out.add([0xFF, mk]);
      i = j + 1;
      continue;
    }
    if (j + 2 >= b.length) throw MealPhotoError('This photo is damaged.');
    final len = (b[j + 1] << 8) | b[j + 2];
    final end = j + 1 + len;
    if (len < 2 || end > b.length) throw MealPhotoError('This photo is damaged.');
    if (mk == 0xDA) {
      out.add(Uint8List.sublistView(b, j - 1)); // start of scan: the rest is picture data
      return out.toBytes();
    }
    final drop = (mk >= 0xE1 && mk <= 0xEF) || mk == 0xFE || (mk == 0xE0 && len != 16);
    if (!drop) out.add(Uint8List.sublistView(b, j - 1, end));
    i = end;
  }
  return out.toBytes();
}

/// True when the JPEG header still has an EXIF/XMP/ICC/comment segment (or is not a JPEG).
bool hasJpegMetadata(Uint8List b) {
  try {
    return stripJpegMetadata(b).length != b.length;
  } on MealPhotoError {
    return true;
  }
}

/// Width and height from a JPEG header, or null.
(int, int)? jpegSize(Uint8List b) {
  if (b.length < 4 || b[0] != 0xFF || b[1] != 0xD8) return null;
  var i = 2;
  while (i + 9 < b.length) {
    if (b[i] != 0xFF) return null;
    final mk = b[i + 1];
    if (mk == 0xFF) {
      i++;
      continue;
    }
    final len = (b[i + 2] << 8) | b[i + 3];
    if (mk >= 0xC0 && mk <= 0xCF && mk != 0xC4 && mk != 0xC8 && mk != 0xCC) {
      return ((b[i + 7] << 8) | b[i + 8], (b[i + 5] << 8) | b[i + 6]);
    }
    i += 2 + len;
  }
  return null;
}

/// Claude's image tokens: 28 x 28 px patches, capped at 4784.
int claudeImageTokens(int w, int h) => math.min((w / 28).ceil() * (h / 28).ceil(), 4784);

// ---------------------------------------------------------------------------------------------
// Model and cost per photo

/// Meal photos think little: the doubt is in the picture, not in the sums.
const mealPhotoEffort = 'low';

/// USD per million tokens (input, output), read 2026-12-05 from the providers' pricing pages.
const _prices = <String, (double, double)>{
  'claude-opus-5-5': (4.0, 20.0),
  'claude-sonnet-5-5': (2.0, 10.0),
  'claude-haiku-5-5': (0.10, 0.50),
  'gpt-5.6-luna': (0.20, 1.20),
  'gpt-5-mini': (0.25, 2.00),
  'gpt-5.4-mini': (0.75, 4.50),
  'gpt-5.6-terra': (2.0, 12.0),
  'gpt-5.5': (5.0, 30.0),
  'gemini-3.5-flash-lite': (0.30, 2.50),
  'gemini-3.8-flash': (0.75, 3.75),
  'gemini-2.5-flash-lite': (0.10, 0.40),
};

/// Rough cost of one 1280 x 960 photo (est.: ~900 prompt tokens, ~600 JSON tokens plus thinking).
/// [photos] > 1: the whole send of that many photos (each photo's image tokens, the prompt once,
/// est. ~200 more answer tokens per extra photo). Null when the model's price is not known to the app.
double? mealPhotoCostUsd(AiKind kind, String model, {String effort = mealPhotoEffort, int photos = 1}) {
  final pr = _prices[model];
  if (pr == null) return null;
  final n = photos.clamp(1, mealPhotosMax).toInt();
  final (int image, int out) = switch (kind) {
    AiKind.claude => (claudeImageTokens(1280, 960), switch (effort) { 'low' => 1200, 'medium' => 2400, _ => 4600 }),
    AiKind.openai => (1440, 1600), // 40 x 30 patches x 1.2; ~1000 reasoning tokens at low
    AiKind.gemini => model.startsWith('gemini-2') ? (1032, 600) : (1120, 1400),
    _ => (0, 0),
  };
  return ((image * n + 900) * pr.$1 + (out + 200 * (n - 1)) * pr.$2) / 1e6;
}

/// Rough cost of one described meal (~800 prompt tokens, JSON + low thinking out). Null when unknown.
double? mealWordsCostUsd(AiKind kind, String model) {
  final pr = _prices[model];
  if (pr == null) return null;
  final out = switch (kind) { AiKind.claude => 1200, AiKind.openai => 1600, AiKind.gemini => model.startsWith('gemini-2') ? 600 : 1400, _ => 0 };
  return (800 * pr.$1 + out * pr.$2) / 1e6;
}

/// "about 2.5 US cents per meal"
String mealWordsCostText(AiKind kind, String model) {
  if (kind == AiKind.local) return 'free: your own server';
  final usd = mealWordsCostUsd(kind, model);
  if (usd == null) return 'cost depends on the model';
  final cents = usd * 100;
  if (cents < 0.1) return 'under 0.1 US cents per meal';
  return 'about ${cents < 10 ? cents.toStringAsFixed(1) : cents.round()} US cents per meal';
}

/// "about 3.4 US cents per photo"
String mealPhotoCostText(AiKind kind, String model, {String effort = mealPhotoEffort}) {
  if (kind == AiKind.local) return 'free: your own server';
  final usd = mealPhotoCostUsd(kind, model, effort: effort);
  if (usd == null) return 'cost depends on the model';
  final cents = usd * 100;
  if (cents < 0.1) return 'under 0.1 US cents per photo';
  return 'about ${cents < 10 ? cents.toStringAsFixed(1) : cents.round()} US cents per photo';
}

/// The cost of the WHOLE send of [photos] photos, shown on the send preview before anything
/// goes: "This send (2 photos): about 6.9 US cents in all".
String mealSendCostText(AiKind kind, String model, int photos, {String effort = mealPhotoEffort}) {
  final n = photos.clamp(1, mealPhotosMax).toInt();
  final what = n == 1 ? '1 photo' : '$n photos';
  if (kind == AiKind.local) return 'This send ($what): free, your own server';
  final usd = mealPhotoCostUsd(kind, model, effort: effort, photos: n);
  if (usd == null) return 'This send ($what): cost depends on the model';
  final cents = usd * 100;
  if (cents < 0.1) return 'This send ($what): under 0.1 US cents in all';
  return 'This send ($what): about ${cents < 10 ? cents.toStringAsFixed(1) : cents.round()} US cents in all';
}

class MealModelChoice {
  final String id; // what Settings stores: '' = the same model as Ask AI
  final String model;
  final String label;
  final String cost;
  const MealModelChoice(this.id, this.model, this.label, this.cost);
}

/// The models a person can pick for meal photos, with the rough cost of each.
/// Empty when the AI can't see photos at all.
List<MealModelChoice> mealModelChoices(AiConfig main) {
  if (main.isOnDevice || main.isHandoff) return const [];
  final out = [MealModelChoice('', main.model, 'Same as Ask AI (${main.model.isEmpty ? 'not set' : main.model})', mealPhotoCostText(main.kind, main.model))];
  if (main.kind == AiKind.claude) {
    for (final (m, l) in const [('claude-sonnet-5-5', 'Sonnet 5.5: cheaper'), ('claude-haiku-5-5', 'Haiku 5.5: cheapest')]) {
      if (m != main.model) out.add(MealModelChoice(m, m, l, mealPhotoCostText(AiKind.claude, m)));
    }
  }
  return out;
}

/// The AI setup a meal photo goes to: [choice] is the stored id ('' = the main model).
AiConfig mealPhotoConfig(AiConfig main, String choice) {
  if (choice.isEmpty || main.kind != AiKind.claude) return main;
  if (!const {'claude-sonnet-5-5', 'claude-haiku-5-5', 'claude-opus-5-5'}.contains(choice)) return main;
  return main.copyWith(model: choice);
}

// ---------------------------------------------------------------------------------------------
// Own server: can its model see pictures? Asked once per (address, model).

const serverCantSeeText =
    "Your server's model can't see pictures. Load a vision model (for example one with an mmproj file in llama.cpp) or type the meal instead.";
const cantSeeText = "This AI can't see photos: type the meal instead.";
const cantReadWordsText =
    'The on-phone model and "Claude app (no key)" can\'t work out a meal. Pick Claude, OpenAI, Gemini or your own server in Settings, Ask AI, or type the meal in.';

final Map<String, bool> _vision = {};

/// Forget what was learned about servers (tests; or after the user changes the server).
void forgetServerVision() => _vision.clear();

String _serverBase(String base) {
  var b = base.trim();
  while (b.endsWith('/')) {
    b = b.substring(0, b.length - 1);
  }
  for (final s in const ['/v1/chat/completions', '/v1']) {
    if (b.endsWith(s)) b = b.substring(0, b.length - s.length);
  }
  return b;
}

/// True when the own server's model can read images. Tries llama-server's /props, then
/// /v1/models, then one tiny red-square picture ("what colour?"). A failed connection throws
/// [AiError] and is not remembered.
Future<bool> serverSeesImages(AiConfig c, http.Client client, {String key = ''}) async {
  final base = _serverBase(c.baseUrl ?? '');
  final id = '$base|${c.model}';
  final known = _vision[id];
  if (known != null) return known;
  final h = {if (key.isNotEmpty) 'authorization': 'Bearer $key'};
  bool? v;
  try {
    final r = await client.get(Uri.parse('$base/props'), headers: h).timeout(const Duration(seconds: 10));
    if (r.statusCode == 200) {
      final j = jsonDecode(r.body);
      final mo = j is Map ? j['modalities'] : null;
      if (mo is Map && mo['vision'] is bool) v = mo['vision'] as bool;
    }
  } catch (_) {}
  if (v == null) {
    try {
      final r = await client.get(Uri.parse('$base/v1/models'), headers: h).timeout(const Duration(seconds: 10));
      if (r.statusCode == 200) {
        final j = jsonDecode(r.body);
        final data = j is Map ? j['data'] : null;
        if (data is List) {
          final mine = [for (final d in data) if (d is Map && (d['id'] == c.model || data.length == 1)) d];
          for (final d in mine) {
            final arch = d['architecture'];
            final ins = arch is Map ? arch['input_modalities'] : null;
            if (ins is List) v = ins.contains('image');
          }
        }
      }
    } catch (_) {}
  }
  if (v == null) {
    try {
      final red = img.Image(width: 64, height: 64)..clear(img.ColorRgb8(220, 20, 20));
      final reply = await providerFor(c, key, client).complete(
        'Answer with one word.',
        'What colour is this square?',
        images: [AiImage(stripJpegMetadata(img.encodeJpg(red, quality: 85)))],
        maxTokens: 400,
      );
      v = reply.toLowerCase().contains('red');
    } on AiError catch (e) {
      if (e.status == null) rethrow; // no answer at all: don't remember anything
      v = false; // the server refused the picture
    }
  }
  _vision[id] = v;
  return v;
}

// ---------------------------------------------------------------------------------------------
// The request

/// Sends one cleaned photo (and up to [mealPhotosMax] - 1 [more] of the same meal, all in ONE
/// request) to the person's AI and reads the answer. Only call this from the person's own
/// Analyze tap (after the send preview, which shows every photo and the cost of the whole send).
/// [jpeg] should come from [prepareMealPhoto]; any metadata left is stripped again here.
/// [modelChoice] is the stored per-feature choice ('' = the Ask AI model). Never throws:
/// problems come back as a result.
Future<MealPhotoResult> analyseMeal(
  AiConfig c,
  Uint8List jpeg, {
  String? note,
  required String key,
  required http.Client client,
  String? slot,
  String modelChoice = '',
  List<Uint8List> more = const [],
}) async {
  if (c.isOnDevice || c.isHandoff) return MealPhotoResult.cantSee(cantSeeText);
  final cfg = mealPhotoConfig(c, modelChoice);
  try {
    final clean = [stripJpegMetadata(jpeg), for (final m in more.take(mealPhotosMax - 1)) stripJpegMetadata(m)];
    if (cfg.kind == AiKind.local && !await serverSeesImages(cfg, client, key: key)) {
      return MealPhotoResult.cantSee(serverCantSeeText);
    }
    final p = providerFor(cfg, key, client);
    var maxTokens = 8000;
    // an answer that can't be read is NOT sent again on its own (M3 fix): the person sees the
    // problem and "Try again" goes back through the send preview. Only an answer cut off at the
    // token limit is asked once more, with double the room.
    for (var attempt = 0; attempt < 2; attempt++) {
      final String text;
      try {
        text = await p.complete(
          mealSystemFor(cfg),
          mealUserText(note: note, slot: slot, photos: clean.length),
          schema: mealSchema,
          images: [for (final b in clean) AiImage(b)],
          effort: mealPhotoEffort,
          maxTokens: maxTokens,
          schemaName: 'meal',
        );
      } on AiTooLong catch (e) {
        if (attempt == 1) return MealPhotoResult.failed(e.message);
        maxTokens *= 2;
        continue;
      }
      return MealPhotoResult.parse(text);
    }
    return MealPhotoResult.failed('The AI answer could not be read. Try again.');
  } on MealPhotoError catch (e) {
    return MealPhotoResult.failed(e.message);
  } on AiError catch (e) {
    return MealPhotoResult.failed(e.message);
  }
}

/// Sends the person's own words about a meal (no photo) to their AI and reads the answer.
/// Only call this from the person's own Analyze tap (after the send preview). Works with any
/// service that answers text (also an own server without vision); not the on-phone model or
/// the chat-app hand-off. Never throws: problems come back as a result.
Future<MealPhotoResult> analyseMealWords(
  AiConfig c,
  String words, {
  String? note,
  required String key,
  required http.Client client,
  String? slot,
  String modelChoice = '',
}) async {
  if (c.isOnDevice || c.isHandoff) return MealPhotoResult.cantSee(cantReadWordsText);
  if (words.trim().isEmpty) return MealPhotoResult.failed('Say what you ate first.');
  final cfg = mealPhotoConfig(c, modelChoice);
  try {
    final p = providerFor(cfg, key, client);
    var maxTokens = 8000;
    // as for photos: an unreadable answer is not sent again on its own; only a cut-off answer
    // is asked once more with double the room
    for (var attempt = 0; attempt < 2; attempt++) {
      final String text;
      try {
        text = await p.complete(
          mealWordsSystemFor(cfg),
          mealWordsText(words, note: note, slot: slot),
          schema: mealSchema,
          effort: mealPhotoEffort,
          maxTokens: maxTokens,
          schemaName: 'meal',
        );
      } on AiTooLong catch (e) {
        if (attempt == 1) return MealPhotoResult.failed(e.message);
        maxTokens *= 2;
        continue;
      }
      return MealPhotoResult.parse(text);
    }
    return MealPhotoResult.failed('The AI answer could not be read. Try again.');
  } on MealPhotoError catch (e) {
    return MealPhotoResult.failed(e.message);
  } on AiError catch (e) {
    return MealPhotoResult.failed(e.message);
  }
}
