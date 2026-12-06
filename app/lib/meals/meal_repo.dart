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

  /// Logs a saved meal on [toDay] in [slot]: one batch, source 'saved'.
  Future<List<MealEntry>> logSaved(SavedMeal m, String toDay, String slot, {DateTime? at}) {
    final when = at ?? DateTime.now();
    return logAll([
      for (final x in m.items) MealEntry(day: toDay, slot: slot, at: when, foodId: x.foodId, name: x.name, grams: x.grams, portion: x.portion, qty: x.qty, kcal: x.kcal, p: x.p, c: x.c, f: x.f, fiber: x.fiber, source: 'saved'),
    ], batch: newBatch());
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
