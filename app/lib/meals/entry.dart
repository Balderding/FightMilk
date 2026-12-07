import 'dart:convert';

/// Meal Plan data (database v5, research 4 section 1). Pure Dart: no Flutter, no database.
///
/// Conventions, as the rest of the app: ids are uuid v4 text, times are ms since epoch, energy in
/// kcal, macros and amounts in grams. The day of an entry is a local 'YYYY-MM-DD' key written
/// once when it is logged (never worked out from [MealEntry.at] again), so a meal stays on the day
/// it was put on after midnight or a time-zone change.

/// The four meal slots, in the order they are shown. The names shown are a setting; these ids are
/// what the database holds.
const mealSlots = ['breakfast', 'lunch', 'dinner', 'snack'];

/// Where an entry came from. A value the app does not know (a newer version's) reads as 'manual'.
const mealSources = ['photo', 'search', 'saved', 'recent', 'copy', 'manual', 'quick', 'ai'];

/// Limits every entry, food and target must keep (the backup check uses the same, so every file
/// the app writes restores): an entry at most 20,000 kcal, 2,000 g of a macro, 20,000 g of food and
/// 1,000 portions; a target 500-10,000 kcal and at most 1,000 g of a macro.
const mealMaxKcal = 20000, mealMaxGrams = 2000, mealMaxAmount = 20000, mealMaxQty = 1000;
const targetMinKcal = 500, targetMaxKcal = 10000, targetMaxGrams = 1000;

/// The local day key of [d]: 'YYYY-MM-DD' (the same as AppState.dateKey).
String dayKey(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

final _dayRe = RegExp(r'^\d{4}-\d{2}-\d{2}$');

/// The date of a day key, or null when [k] is not a real 'YYYY-MM-DD' day ('2026-13-40' is not).
DateTime? parseDay(String k) {
  if (!_dayRe.hasMatch(k)) return null;
  final d = DateTime.tryParse(k);
  if (d == null || dayKey(d) != k) return null; // DateTime.parse rolls 2026-02-30 over to March
  return d;
}

/// Whether [k] is a day the diary takes: a real day from 1990 to a year from [now] (a meal or a
/// target may be planned ahead). The backup check takes the same.
bool diaryDay(String k, {DateTime? now}) {
  final n = now ?? DateTime.now();
  return parseDay(k) != null && k.compareTo('1990-01-01') >= 0 && k.compareTo(dayKey(DateTime(n.year + 1, n.month, n.day + 1))) <= 0;
}

/// The day key [n] days after [k] (negative = before).
String addDays(String k, int n) {
  final d = parseDay(k)!;
  return dayKey(DateTime(d.year, d.month, d.day + n));
}

double _d(Object? v) => (v as num?)?.toDouble() ?? 0;
double? _dn(Object? v) => (v as num?)?.toDouble();

Map<String, dynamic> _json(Object? v) {
  if (v is! String || v.isEmpty) return const {};
  try {
    final x = jsonDecode(v);
    return x is Map ? x.cast<String, dynamic>() : const {};
  } catch (_) {
    return const {};
  }
}

/// One thing eaten (a `meal_entry` row). The numbers are a SNAPSHOT for this entry, already
/// scaled to the amount: editing or hiding a food never changes an old day.
class MealEntry {
  final String? id; // null until saved
  final String day; // 'YYYY-MM-DD', local
  final String slot; // one of [mealSlots]
  final int ord; // order inside the slot (the repo sets it when logging)
  final DateTime at; // when it was logged / eaten
  final String? foodId; // 'b:<id>' bundled, a custom food's id, or null (typed, quick, AI unmatched)
  final String name;
  final double? grams; // null for a quick add (calories only)
  final String portion; // '1 slice' (display); '' = grams
  final double? qty; // how many portions
  final double kcal, p, c, f; // kcal, protein g, carbs g, fat g
  final double? fiber;
  final String source; // one of [mealSources]
  final double? confidence; // 0..1 for photo entries
  final String? batch; // one id for all rows of one photo / copy / saved meal (Undo takes them together)
  final String note;
  final Map<String, dynamic> extra; // the row's `json` overflow column

  MealEntry({
    this.id,
    required this.day,
    required this.slot,
    this.ord = 0,
    required this.at,
    this.foodId,
    required this.name,
    this.grams,
    this.portion = '',
    this.qty,
    required this.kcal,
    this.p = 0,
    this.c = 0,
    this.f = 0,
    this.fiber,
    this.source = 'manual',
    this.confidence,
    this.batch,
    this.note = '',
    this.extra = const {},
  });

  MealEntry copyWith({
    String? id,
    String? day,
    String? slot,
    int? ord,
    DateTime? at,
    String? foodId,
    String? name,
    double? grams,
    String? portion,
    double? qty,
    double? kcal,
    double? p,
    double? c,
    double? f,
    double? fiber,
    String? source,
    double? confidence,
    String? batch,
    String? note,
    Map<String, dynamic>? extra,
    bool clearId = false,
    bool clearBatch = false,
  }) =>
      MealEntry(
        id: clearId ? null : (id ?? this.id),
        day: day ?? this.day,
        slot: slot ?? this.slot,
        ord: ord ?? this.ord,
        at: at ?? this.at,
        foodId: foodId ?? this.foodId,
        name: name ?? this.name,
        grams: grams ?? this.grams,
        portion: portion ?? this.portion,
        qty: qty ?? this.qty,
        kcal: kcal ?? this.kcal,
        p: p ?? this.p,
        c: c ?? this.c,
        f: f ?? this.f,
        fiber: fiber ?? this.fiber,
        source: source ?? this.source,
        confidence: confidence ?? this.confidence,
        batch: clearBatch ? null : (batch ?? this.batch),
        note: note ?? this.note,
        extra: extra ?? this.extra,
      );

  /// The same entry for another amount: every number scales with the grams (the stored snapshot,
  /// so a deleted custom food can still be re-amounted). A quick add (no grams) is returned as is.
  MealEntry scaledTo(double newGrams, {double? newQty}) {
    final g = grams;
    if (g == null || g <= 0) return copyWith(grams: newGrams, qty: newQty);
    final k = newGrams / g;
    return copyWith(grams: newGrams, qty: newQty ?? (qty == null ? null : qty! * k), kcal: kcal * k, p: p * k, c: c * k, f: f * k, fiber: fiber == null ? null : fiber! * k);
  }

  Map<String, Object?> toRow() => {
        'id': id,
        'day': day,
        'slot': slot,
        'ord': ord,
        'at': at.millisecondsSinceEpoch,
        'food_id': foodId,
        'name': name,
        'grams': grams,
        'portion': portion,
        'qty': qty,
        'kcal': kcal,
        'protein': p,
        'carbs': c,
        'fat': f,
        'fiber': fiber,
        'src': source,
        'ai_conf': confidence,
        'batch': batch,
        'note': note,
        'json': extra.isEmpty ? '{}' : jsonEncode(extra),
      };

  factory MealEntry.fromRow(Map<String, Object?> r) => MealEntry(
        id: r['id'] as String?,
        day: r['day'] as String,
        slot: r['slot'] as String,
        ord: (r['ord'] as int?) ?? 0,
        at: DateTime.fromMillisecondsSinceEpoch(r['at'] as int),
        foodId: r['food_id'] as String?,
        name: r['name'] as String,
        grams: _dn(r['grams']),
        portion: (r['portion'] as String?) ?? '',
        qty: _dn(r['qty']),
        kcal: _d(r['kcal']),
        p: _d(r['protein']),
        c: _d(r['carbs']),
        f: _d(r['fat']),
        fiber: _dn(r['fiber']),
        source: mealSources.contains(r['src']) ? r['src'] as String : 'manual',
        confidence: _dn(r['ai_conf']),
        batch: r['batch'] as String?,
        note: (r['note'] as String?) ?? '',
        extra: _json(r['json']),
      );

  @override
  String toString() => 'MealEntry($day $slot#$ord $name ${kcal.toStringAsFixed(0)} kcal)';
}

/// The sums of one day (from the database, never stored).
class DayTotals {
  final String day;
  final double kcal, p, c, f, fiber;
  final int entries;
  const DayTotals(this.day, {this.kcal = 0, this.p = 0, this.c = 0, this.f = 0, this.fiber = 0, this.entries = 0});

  factory DayTotals.of(String day, Iterable<MealEntry> l) {
    var k = 0.0, p = 0.0, c = 0.0, f = 0.0, fi = 0.0, n = 0;
    for (final e in l) {
      k += e.kcal;
      p += e.p;
      c += e.c;
      f += e.f;
      fi += e.fiber ?? 0;
      n++;
    }
    return DayTotals(day, kcal: k, p: p, c: c, f: f, fiber: fi, entries: n);
  }

  @override
  String toString() => 'DayTotals($day ${kcal.toStringAsFixed(0)} kcal, $entries)';
}

/// A target CHANGE (a `meal_target` row): from [fromDay] on, or on that day only ([onlyDay], a
/// one-day exception). A day's target is the newest change on or before it (see [TargetBook]);
/// past days keep theirs without a copy per day.
class MealTarget {
  final String? id;
  final String fromDay;
  final bool onlyDay;
  final double kcal;
  final double? protein, carbs, fat; // null = no target for it
  final String goal; // 'lose' | 'keep' | 'gain' | ''
  final DateTime setAt; // two changes on one day: the newer wins
  final Map<String, dynamic> extra;

  MealTarget({this.id, required this.fromDay, this.onlyDay = false, required this.kcal, this.protein, this.carbs, this.fat, this.goal = '', DateTime? setAt, this.extra = const {}})
      : setAt = setAt ?? DateTime.now();

  MealTarget copyWith({String? id}) => MealTarget(id: id ?? this.id, fromDay: fromDay, onlyDay: onlyDay, kcal: kcal, protein: protein, carbs: carbs, fat: fat, goal: goal, setAt: setAt, extra: extra);

  Map<String, Object?> toRow() => {
        'id': id,
        'from_day': fromDay,
        'only_day': onlyDay ? 1 : 0,
        'kcal': kcal,
        'protein': protein,
        'carbs': carbs,
        'fat': fat,
        'goal': goal,
        'set_at': setAt.millisecondsSinceEpoch,
        'json': extra.isEmpty ? '{}' : jsonEncode(extra),
      };

  factory MealTarget.fromRow(Map<String, Object?> r) => MealTarget(
        id: r['id'] as String?,
        fromDay: r['from_day'] as String,
        onlyDay: (r['only_day'] as int? ?? 0) != 0,
        kcal: _d(r['kcal']),
        protein: _dn(r['protein']),
        carbs: _dn(r['carbs']),
        fat: _dn(r['fat']),
        goal: (r['goal'] as String?) ?? '',
        setAt: DateTime.fromMillisecondsSinceEpoch(r['set_at'] as int),
        extra: _json(r['json']),
      );

  /// The training-day / rest-day numbers kept with this target (M5, opt-in): extra 'split' =
  /// {'days': [1 = Monday ..], 'base': kcal, 'train': {'kcal', 'carbs'}, 'rest': {'kcal', 'carbs'}}.
  /// The plan weekdays are frozen in the row, so a day keeps its kind and its target once set
  /// (a new plan schedule takes effect with the next target change). Null when there is none or
  /// it is damaged (a backup's JSON is not checked), so the plain [kcal] holds.
  ({Set<int> days, double trainKcal, double? trainCarbs, double restKcal, double? restCarbs})? get split {
    final x = extra['split'];
    if (x is! Map) return null;
    final d = x['days'], tr = x['train'], re = x['rest'];
    if (d is! List || tr is! Map || re is! Map) return null;
    final days = <int>{for (final v in d) if (v is int && v >= 1 && v <= 7) v};
    if (days.isEmpty || days.length > 6) return null;
    double? k(Object? v) => v is num && v.isFinite && v >= targetMinKcal && v <= targetMaxKcal ? v.toDouble() : null;
    double? g(Object? v) => v is num && v.isFinite && v >= 0 && v <= targetMaxGrams ? v.toDouble() : null;
    final tk = k(tr['kcal']), rk = k(re['kcal']);
    if (tk == null || rk == null) return null;
    return (days: days, trainKcal: tk, trainCarbs: carbs == null ? null : g(tr['carbs']), restKcal: rk, restCarbs: carbs == null ? null : g(re['carbs']));
  }

  /// 'train' or 'rest' on [day] when this target has a training-day split, else null.
  String? dayKind(String day) {
    final sp = split;
    final d = parseDay(day);
    if (sp == null || d == null) return null;
    return sp.days.contains(d.weekday) ? 'train' : 'rest';
  }

  /// This target as it applies on [day]: with a split, that day's kcal and carbs (protein and fat
  /// stay); otherwise itself. [TargetBook.on] gives every screen this.
  MealTarget forDay(String day) {
    final sp = split;
    final kind = dayKind(day);
    if (sp == null || kind == null) return this;
    final train = kind == 'train';
    return MealTarget(
      id: id,
      fromDay: fromDay,
      onlyDay: onlyDay,
      kcal: train ? sp.trainKcal : sp.restKcal,
      protein: protein,
      carbs: (train ? sp.trainCarbs : sp.restCarbs) ?? carbs,
      fat: fat,
      goal: goal,
      setAt: setAt,
      extra: extra,
    );
  }

  /// The day target before any training-day split (what the maths worked out).
  double get baseKcal {
    final b = (extra['split'] is Map) ? (extra['split'] as Map)['base'] : null;
    return split != null && b is num && b.isFinite && b > 0 ? b.toDouble() : kcal;
  }

  /// Protein to aim for at each meal, g (M5): kept with the target ('meal_p'), or about a fifth
  /// of the day's protein for older targets; null without a protein target. A plain fill only.
  double? get mealProtein {
    final v = extra['meal_p'];
    if (v is num && v.isFinite && v > 0 && v <= targetMaxGrams) return v.toDouble();
    final p = protein;
    return p == null || p <= 0 ? null : ((p * 0.2) / 5).round() * 5.0;
  }

  @override
  String toString() => 'MealTarget($fromDay${onlyDay ? ' only' : ''} ${kcal.toStringAsFixed(0)} kcal)';
}

/// All target changes, resolved in Dart (a few dozen rows): [on] is a binary search.
class TargetBook {
  final List<MealTarget> _from; // ongoing changes, by from_day then set_at
  final Map<String, MealTarget> _only; // one-day exceptions: the newest per day
  final MealTarget? Function(MealTarget? t)? _show; // what a stored target may show as now

  TargetBook(Iterable<MealTarget> all)
      : _show = null,
        _from = [for (final t in all) if (!t.onlyDay) t]..sort((a, b) {
          final c = a.fromDay.compareTo(b.fromDay);
          return c != 0 ? c : a.setAt.compareTo(b.setAt);
        }),
        _only = {} {
    for (final t in all.where((t) => t.onlyDay)) {
      final o = _only[t.fromDay];
      if (o == null || !t.setAt.isBefore(o.setAt)) _only[t.fromDay] = t;
    }
  }

  TargetBook._filtered(TargetBook b, this._show)
      : _from = b._from,
        _only = b._only;

  /// The same book with every day's target passed through [show] (null = no target that day),
  /// e.g. the safety rules of the profile today (see effectiveBook).
  TargetBook showing(MealTarget? Function(MealTarget? t) show) => TargetBook._filtered(this, show);

  bool get isEmpty => _from.isEmpty && _only.isEmpty;

  /// The target that applies on [day], or null (no target set yet: totals without bars). A
  /// training-day split gives that day's numbers (see [MealTarget.forDay]).
  MealTarget? on(String day) {
    final t = _stored(day)?.forDay(day);
    final f = _show;
    return f == null ? t : f(t);
  }

  MealTarget? _stored(String day) {
    final o = _only[day];
    if (o != null) return o;
    // the last ongoing change with fromDay <= day (the list is sorted, so the newest set_at of a
    // day is its last row)
    var lo = 0, hi = _from.length;
    while (lo < hi) {
      final m = (lo + hi) >> 1;
      if (_from[m].fromDay.compareTo(day) <= 0) {
        lo = m + 1;
      } else {
        hi = m;
      }
    }
    return lo == 0 ? null : _from[lo - 1];
  }
}

/// Averages over LOGGED days only (unlogged days are left out, not counted as 0), each day
/// against its own target.
class MealAverage {
  final int days; // logged days in the range
  final int targetDays; // logged days that had a target
  final double kcal, p, c, f; // mean per logged day
  final double? targetKcal, targetP, targetC, targetF; // mean target over the logged days that had one
  const MealAverage({this.days = 0, this.targetDays = 0, this.kcal = 0, this.p = 0, this.c = 0, this.f = 0, this.targetKcal, this.targetP, this.targetC, this.targetF});

  /// The averages of [totals] (days with no entries are skipped) with [book]'s target per day.
  factory MealAverage.of(Iterable<DayTotals> totals, TargetBook book) {
    var n = 0, tn = 0, tpn = 0, tcn = 0, tfn = 0;
    var k = 0.0, p = 0.0, c = 0.0, f = 0.0, tk = 0.0, tp = 0.0, tc = 0.0, tf = 0.0;
    for (final d in totals) {
      if (d.entries == 0) continue;
      n++;
      k += d.kcal;
      p += d.p;
      c += d.c;
      f += d.f;
      final t = book.on(d.day);
      if (t == null) continue;
      tn++;
      tk += t.kcal;
      if (t.protein != null) {
        tpn++;
        tp += t.protein!;
      }
      if (t.carbs != null) {
        tcn++;
        tc += t.carbs!;
      }
      if (t.fat != null) {
        tfn++;
        tf += t.fat!;
      }
    }
    if (n == 0) return const MealAverage();
    return MealAverage(
      days: n,
      targetDays: tn,
      kcal: k / n,
      p: p / n,
      c: c / n,
      f: f / n,
      targetKcal: tn == 0 ? null : tk / tn,
      targetP: tpn == 0 ? null : tp / tpn,
      targetC: tcn == 0 ? null : tc / tcn,
      targetF: tfn == 0 ? null : tf / tfn,
    );
  }
}

/// A food eaten lately (for the Recent list): its newest entry's amount and numbers.
class RecentFood {
  final String? foodId;
  final String name;
  final double? grams;
  final String portion;
  final double? qty;
  final double kcal, p, c, f;
  final double? fiber;
  final DateTime last;
  final int times; // how often in the window
  const RecentFood({this.foodId, required this.name, this.grams, this.portion = '', this.qty, required this.kcal, this.p = 0, this.c = 0, this.f = 0, this.fiber, required this.last, this.times = 1});

  /// A new entry of this food for [day] / [slot], with the same amount (the Recent row's quick +).
  MealEntry entry(String day, String slot, {DateTime? at}) =>
      MealEntry(day: day, slot: slot, at: at ?? DateTime.now(), foodId: foodId, name: name, grams: grams, portion: portion, qty: qty, kcal: kcal, p: p, c: c, f: f, fiber: fiber, source: 'recent');
}

/// One portion of a custom food: '1 slice' = 30 g.
class FoodPortion {
  final String name;
  final double grams;
  const FoodPortion(this.name, this.grams);
  Map<String, Object?> toJson() => {'n': name, 'g': grams};
  factory FoodPortion.fromJson(Map<String, dynamic> j) {
    final g = (j['g'] as num).toDouble();
    if (g.isNaN || g <= 0) throw const FormatException('portion grams');
    return FoodPortion(j['n'] as String, g);
  }
}

/// The portions JSON of a `food` row, read the way the app reads it (throws when damaged).
List<FoodPortion> readPortions(String v) => [for (final x in jsonDecode(v) as List) FoodPortion.fromJson((x as Map).cast<String, dynamic>())];

/// A food the person made or kept (a `food` row): per-100 g numbers. The bundled list stays an
/// asset and is never copied here.
class MyFood {
  final String id;
  final String src; // 'custom' | 'ai' | 'copy'
  final String name, brand;
  final double kcal100, p100, c100, f100;
  final double? fiber100;
  final List<FoodPortion> portions;
  final DateTime created, updated;
  final bool hidden; // "removed" from lists; old entries keep their link and numbers
  final Map<String, dynamic> extra;

  MyFood({required this.id, this.src = 'custom', required this.name, this.brand = '', required this.kcal100, this.p100 = 0, this.c100 = 0, this.f100 = 0, this.fiber100, this.portions = const [], DateTime? created, DateTime? updated, this.hidden = false, this.extra = const {}})
      : created = created ?? DateTime.now(),
        updated = updated ?? created ?? DateTime.now();

  /// An entry of [grams] of this food (numbers scaled from per 100 g).
  MealEntry entry(String day, String slot, double grams, {String portion = '', double? qty, String source = 'search', DateTime? at}) {
    final k = grams / 100;
    return MealEntry(day: day, slot: slot, at: at ?? DateTime.now(), foodId: id, name: name, grams: grams, portion: portion, qty: qty, kcal: kcal100 * k, p: p100 * k, c: c100 * k, f: f100 * k, fiber: fiber100 == null ? null : fiber100! * k, source: source);
  }

  Map<String, Object?> toRow() => {
        'id': id,
        'src': src,
        'name': name,
        'brand': brand,
        'kcal': kcal100,
        'protein': p100,
        'carbs': c100,
        'fat': f100,
        'fiber': fiber100,
        'portions': jsonEncode([for (final x in portions) x.toJson()]),
        'created': created.millisecondsSinceEpoch,
        'updated': updated.millisecondsSinceEpoch,
        'hidden': hidden ? 1 : 0,
        'json': extra.isEmpty ? '{}' : jsonEncode(extra),
      };

  factory MyFood.fromRow(Map<String, Object?> r) {
    List<FoodPortion> ps;
    try {
      ps = readPortions((r['portions'] as String?) ?? '[]');
    } catch (_) {
      ps = const [];
    }
    return MyFood(
      id: r['id'] as String,
      src: (r['src'] as String?) ?? 'custom',
      name: r['name'] as String,
      brand: (r['brand'] as String?) ?? '',
      kcal100: _d(r['kcal']),
      p100: _d(r['protein']),
      c100: _d(r['carbs']),
      f100: _d(r['fat']),
      fiber100: _dn(r['fiber']),
      portions: ps,
      created: DateTime.fromMillisecondsSinceEpoch(r['created'] as int),
      updated: DateTime.fromMillisecondsSinceEpoch(r['updated'] as int),
      hidden: (r['hidden'] as int? ?? 0) != 0,
      extra: _json(r['json']),
    );
  }
}

/// Per-food choices for any food id (bundled 'b:..' or custom): saved ("favourite") and the
/// portion used last, so the next add is pre-filled.
class FoodPref {
  final String foodId;
  final bool fav;
  final String portion; // '' = grams
  final double? grams;
  const FoodPref(this.foodId, {this.fav = false, this.portion = '', this.grams});
  Map<String, Object?> toRow() => {'food_id': foodId, 'fav': fav ? 1 : 0, 'portion': portion, 'grams': grams};
  factory FoodPref.fromRow(Map<String, Object?> r) => FoodPref(r['food_id'] as String, fav: (r['fav'] as int? ?? 0) != 0, portion: (r['portion'] as String?) ?? '', grams: _dn(r['grams']));
}

/// One item of a saved meal, with its own snapshot numbers.
class SavedItem {
  final String? foodId;
  final String name;
  final double? grams;
  final String portion;
  final double? qty;
  final double kcal, p, c, f;
  final double? fiber;
  const SavedItem({this.foodId, required this.name, this.grams, this.portion = '', this.qty, required this.kcal, this.p = 0, this.c = 0, this.f = 0, this.fiber});

  factory SavedItem.ofEntry(MealEntry e) => SavedItem(foodId: e.foodId, name: e.name, grams: e.grams, portion: e.portion, qty: e.qty, kcal: e.kcal, p: e.p, c: e.c, f: e.f, fiber: e.fiber);

  Map<String, Object?> toJson() => {
        if (foodId != null) 'food_id': foodId,
        'name': name,
        if (grams != null) 'grams': grams,
        'portion': portion,
        if (qty != null) 'qty': qty,
        'kcal': kcal,
        'protein': p,
        'carbs': c,
        'fat': f,
        if (fiber != null) 'fiber': fiber,
      };

  /// Reads one item; throws when it is damaged (a backup check uses this too).
  factory SavedItem.fromJson(Map<String, dynamic> j) {
    // the same limits as an entry: kcal up to mealMaxKcal, each macro up to mealMaxGrams
    double n(String k) {
      final v = (j[k] as num?)?.toDouble() ?? 0;
      if (v.isNaN || v < 0 || v > (k == 'kcal' ? mealMaxKcal : mealMaxGrams)) throw FormatException('saved item $k');
      return v;
    }

    return SavedItem(
      foodId: j['food_id'] as String?,
      name: j['name'] as String,
      grams: (j['grams'] as num?)?.toDouble(),
      portion: (j['portion'] as String?) ?? '',
      qty: (j['qty'] as num?)?.toDouble(),
      kcal: n('kcal'),
      p: n('protein'),
      c: n('carbs'),
      f: n('fat'),
      fiber: (j['fiber'] as num?)?.toDouble(),
    );
  }
}

/// The items JSON of a `saved_meal` row, read the way the app reads it (throws when damaged).
List<SavedItem> readSavedItems(String v) => [for (final x in jsonDecode(v) as List) SavedItem.fromJson((x as Map).cast<String, dynamic>())];

/// "My usual breakfast": a named list of items.
class SavedMeal {
  final String id;
  final String name;
  final List<SavedItem> items;
  final DateTime created;
  final Map<String, dynamic> extra;
  SavedMeal({required this.id, required this.name, required this.items, DateTime? created, this.extra = const {}}) : created = created ?? DateTime.now();

  double get kcal => items.fold(0, (a, x) => a + x.kcal);

  Map<String, Object?> toRow() => {
        'id': id,
        'name': name,
        'items': jsonEncode([for (final x in items) x.toJson()]),
        'created': created.millisecondsSinceEpoch,
        'json': extra.isEmpty ? '{}' : jsonEncode(extra),
      };

  factory SavedMeal.fromRow(Map<String, Object?> r) {
    List<SavedItem> items;
    try {
      items = readSavedItems(r['items'] as String);
    } catch (_) {
      items = const [];
    }
    return SavedMeal(id: r['id'] as String, name: r['name'] as String, items: items, created: DateTime.fromMillisecondsSinceEpoch(r['created'] as int), extra: _json(r['json']));
  }
}
