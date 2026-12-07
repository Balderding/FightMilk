import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import 'entry.dart';

/// The Meal Plan's tables (database v5) and every read and write on them (research 4, 1.2-1.3).
///
/// Every screen reads a RANGE of days over an index, never "all entries": years of food (~55,000
/// rows in 10 years) stay quick. Day totals are summed when asked (no stored copies to keep right).
/// Nothing here deletes data except the person's own delete of an entry, which hands back the
/// rows for Undo ([restoreMeals]).
class MealRepo {
  final Database db;
  static const _uuid = Uuid();

  MealRepo(this.db);

  /// The five tables of database version 5. Only new tables: no old row changes, so an upgrade
  /// cannot lose a workout.
  static const tables = ['food', 'food_pref', 'saved_meal', 'meal_entry', 'meal_target'];

  /// Version 5 (Meal Plan): foods, saved meals, the food diary and targets over time.
  static Future<void> createTables(DatabaseExecutor db) async {
    // foods the person made or kept; the bundled list stays an asset ('b:<id>' elsewhere)
    await db.execute('CREATE TABLE food (id TEXT PRIMARY KEY, src TEXT NOT NULL, name TEXT NOT NULL, brand TEXT NOT NULL DEFAULT \'\', '
        'kcal REAL NOT NULL, protein REAL NOT NULL, carbs REAL NOT NULL, fat REAL NOT NULL, fiber REAL, '
        'portions TEXT NOT NULL DEFAULT \'[]\', created INTEGER NOT NULL, updated INTEGER NOT NULL, hidden INTEGER NOT NULL DEFAULT 0, '
        'json TEXT NOT NULL DEFAULT \'{}\')');
    // per-food choices for any food id: saved (fav) and the portion used last
    await db.execute('CREATE TABLE food_pref (food_id TEXT PRIMARY KEY, fav INTEGER NOT NULL DEFAULT 0, portion TEXT NOT NULL DEFAULT \'\', grams REAL)');
    await db.execute('CREATE TABLE saved_meal (id TEXT PRIMARY KEY, name TEXT NOT NULL, items TEXT NOT NULL, created INTEGER NOT NULL, json TEXT NOT NULL DEFAULT \'{}\')');
    // the diary: one row per thing eaten, with its own snapshot numbers
    await db.execute('CREATE TABLE meal_entry (id TEXT PRIMARY KEY, day TEXT NOT NULL, slot TEXT NOT NULL, ord INTEGER NOT NULL, at INTEGER NOT NULL, '
        'food_id TEXT, name TEXT NOT NULL, grams REAL, portion TEXT NOT NULL DEFAULT \'\', qty REAL, '
        'kcal REAL NOT NULL, protein REAL NOT NULL DEFAULT 0, carbs REAL NOT NULL DEFAULT 0, fat REAL NOT NULL DEFAULT 0, fiber REAL, '
        'src TEXT NOT NULL DEFAULT \'manual\', ai_conf REAL, batch TEXT, note TEXT NOT NULL DEFAULT \'\', json TEXT NOT NULL DEFAULT \'{}\')');
    await db.execute('CREATE INDEX meal_by_day ON meal_entry(day, slot, ord)');
    await db.execute('CREATE INDEX meal_by_food ON meal_entry(food_id, at)');
    await db.execute('CREATE INDEX meal_by_at ON meal_entry(at)');
    // targets over time: one row per change, from its day on (or that day only)
    await db.execute('CREATE TABLE meal_target (id TEXT PRIMARY KEY, from_day TEXT NOT NULL, only_day INTEGER NOT NULL DEFAULT 0, '
        'kcal REAL NOT NULL, protein REAL, carbs REAL, fat REAL, goal TEXT NOT NULL DEFAULT \'\', set_at INTEGER NOT NULL, '
        'json TEXT NOT NULL DEFAULT \'{}\')');
    await db.execute('CREATE INDEX target_by_day ON meal_target(from_day)');
  }

  static const _order = "CASE slot WHEN 'breakfast' THEN 0 WHEN 'lunch' THEN 1 WHEN 'dinner' THEN 2 WHEN 'snack' THEN 3 ELSE 4 END, ord";

  // ---- the diary ----

  /// One day's entries, in slot order (breakfast, lunch, dinner, snack) and their order in it.
  Future<List<MealEntry>> day(String day) async => [for (final r in await db.query('meal_entry', where: 'day = ?', whereArgs: [day], orderBy: _order)) MealEntry.fromRow(r)];

  /// Every entry from [from] to [to] (day keys, both included), oldest day first.
  Future<List<MealEntry>> range(String from, String to) async =>
      [for (final r in await db.query('meal_entry', where: 'day BETWEEN ? AND ?', whereArgs: [from, to], orderBy: 'day, $_order')) MealEntry.fromRow(r)];

  /// One entry by id.
  Future<MealEntry?> entry(String id) async {
    final r = await db.query('meal_entry', where: 'id = ?', whereArgs: [id]);
    return r.isEmpty ? null : MealEntry.fromRow(r.first);
  }

  Future<int> _nextOrd(DatabaseExecutor t, String day, String slot) async {
    final r = await t.rawQuery('SELECT MAX(ord) m FROM meal_entry WHERE day = ? AND slot = ?', [day, slot]);
    return ((r.first['m'] as int?) ?? -1) + 1;
  }

  static void _in(double? v, num hi, String what, {num lo = 0}) {
    if (v != null && (v.isNaN || v < lo || v > hi)) throw ArgumentError.value(v, what, 'must be $lo to $hi');
  }

  /// A time from 1990 to a day from now (the backup check's rule for every time).
  static void _time(DateTime t, String what) {
    if (t.isBefore(DateTime(1990)) || t.isAfter(DateTime.now().add(const Duration(days: 1)))) throw ArgumentError.value(t, what, 'must be from 1990 to a day from now');
  }

  /// The limits of [mealMaxKcal] and the rest: what the backup check takes.
  static void _check(MealEntry e) {
    if (!diaryDay(e.day)) throw ArgumentError.value(e.day, 'day', 'not a YYYY-MM-DD day from 1990 to a year ahead');
    _time(e.at, 'at');
    if (!mealSlots.contains(e.slot)) throw ArgumentError.value(e.slot, 'slot');
    _in(e.kcal, mealMaxKcal, 'kcal');
    for (final v in [e.p, e.c, e.f, e.fiber]) {
      _in(v, mealMaxGrams, 'grams of a macro');
    }
    _in(e.grams, mealMaxAmount, 'grams');
    _in(e.qty, mealMaxQty, 'portions');
    _in(e.confidence, 1, 'confidence');
  }

  /// Logs one entry at the end of its slot; returns it with its id and order.
  Future<MealEntry> log(MealEntry e) async => (await logAll([e])).single;

  /// Logs several entries in one transaction (a photo, a saved meal), each at the end of its slot,
  /// in the order given. With [batch], all of them share it (Undo takes them together).
  Future<List<MealEntry>> logAll(List<MealEntry> l, {String? batch}) async {
    l.forEach(_check);
    return db.transaction((t) async {
      final out = <MealEntry>[];
      final next = <String, int>{};
      for (final e in l) {
        final k = '${e.day}|${e.slot}';
        final ord = next[k] ?? await _nextOrd(t, e.day, e.slot);
        next[k] = ord + 1;
        final x = e.copyWith(id: e.id ?? _uuid.v4(), ord: ord, batch: batch);
        await t.insert('meal_entry', x.toRow());
        out.add(x);
      }
      return out;
    });
  }

  /// A new batch id (for [logAll]).
  String newBatch() => _uuid.v4();

  /// Saves an edited entry; returns the entry as it was before (for Undo: call [update] with it).
  /// A move to another day or slot puts it at the end there.
  Future<MealEntry?> update(MealEntry e) async {
    _check(e);
    if (e.id == null) throw ArgumentError('update needs an id');
    return db.transaction((t) async {
      final old = await t.query('meal_entry', where: 'id = ?', whereArgs: [e.id]);
      if (old.isEmpty) return null;
      final before = MealEntry.fromRow(old.first);
      var x = e;
      if (before.day != e.day || before.slot != e.slot) x = e.copyWith(ord: await _nextOrd(t, e.day, e.slot));
      await t.update('meal_entry', x.toRow(), where: 'id = ?', whereArgs: [e.id]);
      return before;
    });
  }

  /// Puts an entry back exactly as it was (Undo of an edit): same day, slot and order.
  Future<void> putBack(MealEntry before) => db.insert('meal_entry', before.toRow(), conflictAlgorithm: ConflictAlgorithm.replace);

  /// Deletes one entry (the person's own delete); returns it for Undo ([restoreMeals]).
  Future<List<MealEntry>> delete(String id) => _deleteWhere('id = ?', [id]);

  /// Deletes every entry of one batch (a photo, a copy, a saved meal); returns them for Undo.
  Future<List<MealEntry>> deleteBatch(String batch) => _deleteWhere('batch = ?', [batch]);

  Future<List<MealEntry>> _deleteWhere(String where, List<Object?> args) => db.transaction((t) async {
        final rows = [for (final r in await t.query('meal_entry', where: where, whereArgs: args, orderBy: 'day, $_order')) MealEntry.fromRow(r)];
        await t.delete('meal_entry', where: where, whereArgs: args);
        return rows;
      });

  /// Undo of a delete: the same rows back with the same ids and order.
  Future<void> restoreMeals(List<MealEntry> l) => db.transaction((t) async {
        final b = t.batch();
        for (final e in l) {
          b.insert('meal_entry', e.toRow(), conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await b.commit(noResult: true);
      });

  /// Copies the entries of [fromDay] (only [slot] when given) to [toDay] (into [toSlot] when given,
  /// else each into its own slot), after what is there. New ids, source 'copy', one batch, order
  /// kept. Undo = [deleteBatch] with the returned entries' batch.
  Future<List<MealEntry>> copy(String fromDay, String toDay, {String? slot, String? toSlot, DateTime? at}) async {
    final src = (await day(fromDay)).where((e) => slot == null || e.slot == slot).toList();
    if (src.isEmpty) return const [];
    final when = at ?? DateTime.now();
    return logAll([for (final e in src) e.copyWith(clearId: true, day: toDay, slot: toSlot ?? e.slot, at: when, source: 'copy')], batch: newBatch());
  }

  // ---- totals and history ----

  /// Day totals from [from] to [to] (day keys, both included); days without entries are not in
  /// the map. One GROUP BY over the day index.
  Future<Map<String, DayTotals>> totals(String from, String to) async {
    final rows = await db.rawQuery(
        'SELECT day, TOTAL(kcal) k, TOTAL(protein) p, TOTAL(carbs) c, TOTAL(fat) f, TOTAL(fiber) fi, COUNT(*) n FROM meal_entry WHERE day BETWEEN ? AND ? GROUP BY day ORDER BY day', [from, to]);
    return {
      for (final r in rows)
        r['day'] as String: DayTotals(r['day'] as String, kcal: (r['k'] as num).toDouble(), p: (r['p'] as num).toDouble(), c: (r['c'] as num).toDouble(), f: (r['f'] as num).toDouble(), fiber: (r['fi'] as num).toDouble(), entries: r['n'] as int)
    };
  }

  /// One day's totals (the Today card).
  Future<DayTotals> dayTotals(String day) async => (await totals(day, day))[day] ?? DayTotals(day);

  /// The days from [from] to [to] with at least one entry, oldest first (calendar, streak).
  Future<List<String>> days(String from, String to) async =>
      [for (final r in await db.rawQuery('SELECT DISTINCT day FROM meal_entry WHERE day BETWEEN ? AND ? ORDER BY day', [from, to])) r['day'] as String];

  /// The first and last logged day, or null when nothing is logged.
  Future<(String, String)?> span() async {
    final r = await db.rawQuery('SELECT MIN(day) a, MAX(day) b FROM meal_entry');
    final a = r.first['a'] as String?, b = r.first['b'] as String?;
    return a == null || b == null ? null : (a, b);
  }

  /// Averages from [from] to [to] over logged days only, each against its own target.
  Future<MealAverage> average(String from, String to, {TargetBook? book}) async => MealAverage.of((await totals(from, to)).values, book ?? await targetBook());

  /// Calories (or another column) per day for a chart, oldest first: (day, value). Days without
  /// entries are left out.
  Future<List<(String, double)>> series(String from, String to, {String what = 'kcal'}) async {
    final t = await totals(from, to);
    return [
      for (final d in t.values)
        (d.day, switch (what) { 'protein' => d.p, 'carbs' => d.c, 'fat' => d.f, 'fiber' => d.fiber, _ => d.kcal })
    ];
  }

  /// Foods eaten in the last [days] days, the most recent first, one row per food (by food id, or
  /// by name for typed entries), with the newest entry's amount and numbers.
  Future<List<RecentFood>> recentFoods({int days = 90, int limit = 30, DateTime? now}) async {
    final since = (now ?? DateTime.now()).subtract(Duration(days: days)).millisecondsSinceEpoch;
    final rows = await db.rawQuery(
        'SELECT e.*, g.n times FROM (SELECT COALESCE(food_id, \'n:\' || name) k, MAX(at) last, COUNT(*) n FROM meal_entry WHERE at >= ? GROUP BY k ORDER BY last DESC LIMIT ?) g '
        'JOIN meal_entry e ON e.at = g.last AND COALESCE(e.food_id, \'n:\' || e.name) = g.k ORDER BY g.last DESC',
        [since, limit]);
    final seen = <String>{};
    final out = <RecentFood>[];
    for (final r in rows) {
      final e = MealEntry.fromRow(r);
      if (!seen.add(e.foodId ?? 'n:${e.name}')) continue; // two entries at the same ms
      out.add(RecentFood(foodId: e.foodId, name: e.name, grams: e.grams, portion: e.portion, qty: e.qty, kcal: e.kcal, p: e.p, c: e.c, f: e.f, fiber: e.fiber, last: e.at, times: r['times'] as int));
    }
    return out;
  }

  /// When [foodId] was last eaten (its newest entry), or null.
  Future<MealEntry?> lastOf(String foodId) async {
    final r = await db.query('meal_entry', where: 'food_id = ?', whereArgs: [foodId], orderBy: 'at DESC', limit: 1);
    return r.isEmpty ? null : MealEntry.fromRow(r.first);
  }

  // ---- targets over time ----

  /// Every target change (a few dozen rows), oldest first.
  Future<List<MealTarget>> targets() async => [for (final r in await db.query('meal_target', orderBy: 'from_day, set_at')) MealTarget.fromRow(r)];

  Future<TargetBook> targetBook() async => TargetBook(await targets());

  /// The target on [day], or null.
  Future<MealTarget?> targetOn(String day) async => (await targetBook()).on(day);

  /// Sets a target from [MealTarget.fromDay] on (or that day only). Days before keep theirs:
  /// nothing older is rewritten. Returns the saved row (with its id).
  Future<MealTarget> setTarget(MealTarget t) async {
    if (!diaryDay(t.fromDay)) throw ArgumentError.value(t.fromDay, 'fromDay', 'not a YYYY-MM-DD day from 1990 to a year ahead');
    _time(t.setAt, 'setAt');
    _in(t.kcal, targetMaxKcal, 'kcal', lo: targetMinKcal);
    for (final v in [t.protein, t.carbs, t.fat]) {
      _in(v, targetMaxGrams, 'grams of a macro');
    }
    final x = t.copyWith(id: t.id ?? _uuid.v4());
    await db.insert('meal_target', x.toRow(), conflictAlgorithm: ConflictAlgorithm.replace);
    return x;
  }

  /// Undo of [setTarget]: takes that one change back out (older changes apply again).
  Future<void> undoTarget(String id) => db.delete('meal_target', where: 'id = ?', whereArgs: [id]);

  // ---- saved meals ----

  Future<List<SavedMeal>> savedMeals() async => [for (final r in await db.query('saved_meal', orderBy: 'name COLLATE NOCASE')) SavedMeal.fromRow(r)];

  Future<SavedMeal> saveMeal(String name, List<SavedItem> items, {String? id}) async {
    final m = SavedMeal(id: id ?? _uuid.v4(), name: name, items: items);
    await db.insert('saved_meal', m.toRow(), conflictAlgorithm: ConflictAlgorithm.replace);
    return m;
  }

  /// Saves [day]'s entries (only [slot] when given) as a saved meal.
  Future<SavedMeal> saveMealFrom(String name, String fromDay, {String? slot}) async =>
      saveMeal(name, [for (final e in await day(fromDay)) if (slot == null || e.slot == slot) SavedItem.ofEntry(e)]);

  /// The person's own delete of a saved meal; returns it (Undo: [restoreSavedMeal]).
  Future<SavedMeal?> deleteSavedMeal(String id) => db.transaction((t) async {
        final r = await t.query('saved_meal', where: 'id = ?', whereArgs: [id]);
        if (r.isEmpty) return null;
        await t.delete('saved_meal', where: 'id = ?', whereArgs: [id]);
        return SavedMeal.fromRow(r.first);
      });

  Future<void> restoreSavedMeal(SavedMeal m) => db.insert('saved_meal', m.toRow(), conflictAlgorithm: ConflictAlgorithm.replace);

  /// Gives the saved meal [id] a new name (its items, date and extra stay). Returns the meal as it
  /// was (Undo: [restoreSavedMeal]), or null when it is not there.
  Future<SavedMeal?> renameSavedMeal(String id, String name) async {
    final n = name.trim();
    if (n.isEmpty) throw ArgumentError.value(name, 'name', 'must not be empty');
    return db.transaction((t) async {
      final r = await t.query('saved_meal', where: 'id = ?', whereArgs: [id]);
      if (r.isEmpty) return null;
      final before = SavedMeal.fromRow(r.first);
      await t.update('saved_meal', {'name': n}, where: 'id = ?', whereArgs: [id]);
      return before;
    });
  }

  /// Logs a saved meal on [toDay] in [slot]: one batch, source 'saved'. [items] (the sheet's
  /// edited amounts) replaces the meal's own items; [scale] multiplies every item (½, 1.5x, 2x).
  /// Throws ArgumentError when an amount goes past the limits (nothing is logged then).
  Future<List<MealEntry>> logSaved(SavedMeal m, String toDay, String slot, {DateTime? at, double scale = 1, List<SavedItem>? items}) {
    if (scale.isNaN || scale <= 0 || scale > mealMaxQty) throw ArgumentError.value(scale, 'scale', 'must be above 0');
    final when = at ?? DateTime.now();
    final l = [for (final x in items ?? m.items) scaleSavedItem(x, scale)];
    return logAll([
      for (final x in l)
        MealEntry(day: toDay, slot: slot, at: when, foodId: x.foodId, name: x.name, grams: x.grams, portion: x.portion, qty: x.qty, kcal: x.kcal, p: x.p, c: x.c, f: x.f, fiber: x.fiber, source: 'saved'),
    ], batch: newBatch());
  }

  // ---- recipes (a food of the person's own with src 'recipe', no schema change) ----

  /// Saves [r] as the recipe [name] (a new one, or the food [id] changed). Its per-100 g numbers
  /// come from the ingredients and the cooked weight; one portion is the cooked weight / serves.
  /// Old entries of it keep their numbers. Throws ArgumentError when the numbers are not possible
  /// (a cooked weight too low for what went in).
  Future<MyFood> saveRecipe(String name, Recipe r, {String? id, DateTime? created}) {
    final n = name.trim();
    if (n.isEmpty) throw ArgumentError.value(name, 'name', 'must not be empty');
    return saveFood(r.toFood(id: id ?? newFoodId(), name: n, created: created));
  }

  // ---- my foods and food choices ----

  /// The person's own foods; hidden ones only with [hidden].
  Future<List<MyFood>> myFoods({bool hidden = false}) async =>
      [for (final r in await db.query('food', where: hidden ? null : 'hidden = 0', orderBy: 'name COLLATE NOCASE')) MyFood.fromRow(r)];

  Future<MyFood?> myFood(String id) async {
    final r = await db.query('food', where: 'id = ?', whereArgs: [id]);
    return r.isEmpty ? null : MyFood.fromRow(r.first);
  }

  /// Adds or changes a food of the person's own. Old entries keep their snapshot numbers.
  Future<MyFood> saveFood(MyFood f) async {
    _in(f.kcal100, 900, 'kcal per 100 g');
    for (final v in [f.p100, f.c100, f.f100, f.fiber100]) {
      _in(v, 100, 'grams per 100 g');
    }
    final x = MyFood(id: f.id, src: f.src, name: f.name, brand: f.brand, kcal100: f.kcal100, p100: f.p100, c100: f.c100, f100: f.f100, fiber100: f.fiber100, portions: f.portions, created: f.created, updated: DateTime.now(), hidden: f.hidden, extra: f.extra);
    await db.insert('food', x.toRow(), conflictAlgorithm: ConflictAlgorithm.replace);
    return x;
  }

  /// A new id for a food of the person's own.
  String newFoodId() => _uuid.v4();

  /// "Remove" a food of the person's own: it is only hidden, so the entries that point at it keep
  /// their name and numbers. [hidden] false brings it back (Undo).
  Future<void> hideFood(String id, {bool hidden = true}) => db.update('food', {'hidden': hidden ? 1 : 0, 'updated': DateTime.now().millisecondsSinceEpoch}, where: 'id = ?', whereArgs: [id]);

  Future<FoodPref?> pref(String foodId) async {
    final r = await db.query('food_pref', where: 'food_id = ?', whereArgs: [foodId]);
    return r.isEmpty ? null : FoodPref.fromRow(r.first);
  }

  Future<void> setPref(FoodPref p) => db.insert('food_pref', p.toRow(), conflictAlgorithm: ConflictAlgorithm.replace);

  /// Remembers the portion used last for [foodId] (keeps its saved mark).
  Future<void> rememberPortion(String foodId, String portion, double? grams) async {
    final old = await pref(foodId);
    await setPref(FoodPref(foodId, fav: old?.fav ?? false, portion: portion, grams: grams));
  }

  /// Marks [foodId] saved (favourite) or not (keeps its last portion).
  Future<void> setFav(String foodId, bool fav) async {
    final old = await pref(foodId);
    await setPref(FoodPref(foodId, fav: fav, portion: old?.portion ?? '', grams: old?.grams));
  }

  /// The saved (favourite) foods' prefs.
  Future<List<FoodPref>> favs() async => [for (final r in await db.query('food_pref', where: 'fav = 1')) FoodPref.fromRow(r)];
}

/// [x] times [k]: grams, portions and every number (a quick add without grams too).
SavedItem scaleSavedItem(SavedItem x, double k) => k == 1
    ? x
    : SavedItem(
        foodId: x.foodId,
        name: x.name,
        grams: x.grams == null ? null : x.grams! * k,
        portion: x.portion,
        qty: x.qty == null ? null : x.qty! * k,
        kcal: x.kcal * k,
        p: x.p * k,
        c: x.c * k,
        f: x.f * k,
        fiber: x.fiber == null ? null : x.fiber! * k,
      );

/// A dish made from ingredients: a [MyFood] with src [Recipe.src] whose `json` holds
/// `{"items": [<saved item>...], "cooked_g": 900, "serves": 4}`. The food's own per-100 g numbers
/// are what is logged; the items are kept so the recipe can be changed later. The backup check
/// reads every recipe with [Recipe.fromExtra], so a restored one always opens.
class Recipe {
  static const src = 'recipe';
  static const maxItems = 200, maxServes = 1000;

  final List<SavedItem> items;
  final double cookedGrams; // the whole dish once cooked
  final int serves; // how many portions it makes

  Recipe({required this.items, required this.cookedGrams, this.serves = 1});

  double get kcal => items.fold(0.0, (a, x) => a + x.kcal);
  double get p => items.fold(0.0, (a, x) => a + x.p);
  double get c => items.fold(0.0, (a, x) => a + x.c);
  double get f => items.fold(0.0, (a, x) => a + x.f);

  /// The fibre of the dish, when every ingredient has a number for it (else null: not known).
  double? get fiber => items.isEmpty || items.any((x) => x.fiber == null) ? null : items.fold<double>(0, (a, x) => a + x.fiber!);

  /// The grams that went in (ingredients without grams count 0).
  double get rawGrams => items.fold(0.0, (a, x) => a + (x.grams ?? 0));

  /// One portion's grams of the cooked dish.
  double get portionGrams => cookedGrams / serves;

  /// Null when this recipe can be saved, else the problem in plain words.
  String? get problem {
    if (items.isEmpty) return 'Add at least one ingredient.';
    if (items.length > maxItems) return 'A recipe takes up to $maxItems ingredients.';
    if (items.any((x) => [x.kcal, x.p, x.c, x.f, x.fiber ?? 0].any((v) => v.isNaN || v < 0 || v > mealMaxAmount))) return 'Check the ingredients: each one up to 20,000 kcal.';
    if (cookedGrams.isNaN || cookedGrams <= 0 || cookedGrams > mealMaxAmount) return 'The cooked weight should be 1 to 20,000 g.';
    if (serves < 1 || serves > maxServes) return 'Portions should be 1 to $maxServes.';
    final k = 100 / cookedGrams;
    if (kcal * k > 900 || p * k > 100 || c * k > 100 || f * k > 100 || (fiber ?? 0) * k > 100) {
      return 'That is more than 100 g of food can hold: check the cooked weight (the whole pot, once cooked).';
    }
    return null;
  }

  Map<String, dynamic> toExtra() => {'items': [for (final x in items) x.toJson()], 'cooked_g': cookedGrams, 'serves': serves};

  /// Reads a recipe food's `json`; throws when it is damaged (the backup check uses this too).
  factory Recipe.fromExtra(Map<String, dynamic> j) {
    final l = j['items'];
    if (l is! List || l.length > maxItems) throw const FormatException('recipe items');
    final items = [for (final x in l) SavedItem.fromJson((x as Map).cast<String, dynamic>())];
    final g = (j['cooked_g'] as num?)?.toDouble();
    if (g == null || g.isNaN || g <= 0 || g > mealMaxAmount) throw const FormatException('recipe cooked weight');
    final n = (j['serves'] as num?) ?? 1;
    if (n is! int && n != n.roundToDouble()) throw const FormatException('recipe portions');
    final s = n.toInt();
    if (s < 1 || s > maxServes) throw const FormatException('recipe portions');
    return Recipe(items: items, cookedGrams: g, serves: s);
  }

  /// The recipe of [m], or null when [m] is not a recipe (or its recipe part is damaged: it still
  /// logs as a plain food of its own).
  static Recipe? of(MyFood m) {
    if (m.src != src) return null;
    try {
      return Recipe.fromExtra(m.extra);
    } catch (_) {
      return null;
    }
  }

  /// The food to save: per-100 g numbers of the cooked dish, one portion = [portionGrams].
  MyFood toFood({required String id, required String name, DateTime? created}) {
    final bad = problem;
    if (bad != null) throw ArgumentError(bad);
    final k = 100 / cookedGrams;
    final fi = fiber;
    return MyFood(
      id: id,
      src: src,
      name: name,
      kcal100: kcal * k,
      p100: p * k,
      c100: c * k,
      f100: f * k,
      fiber100: fi == null ? null : fi * k,
      portions: [FoodPortion(serves == 1 ? 'the whole dish' : '1 portion', portionGrams)],
      created: created,
      extra: toExtra(),
    );
  }
}
