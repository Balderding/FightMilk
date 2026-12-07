import 'package:flutter/material.dart';

import '../../ui/app_state.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../entry.dart';
import '../food.dart';
import '../meal_repo.dart' show Recipe;
import 'meal_photo_screen.dart';
import 'meal_ui.dart';
import 'recipe_screen.dart';
import 'saved_meal_sheet.dart';

/// Opens the add screen for [day] (today when null) and [slot] (by the clock when null).
/// [tab]: 0 search, 1 recent and saved, 2 copy, 3 type it in.
Future<void> openAddFood(BuildContext context, AppState s, {String? day, String? slot, int tab = 0}) =>
    Navigator.push(context, MaterialPageRoute(builder: (_) => MealAddScreen(s: s, day: day, slot: slot, tab: tab)));

/// Add food, six ways, each one tap from here: photo (camera or gallery), say it in words (AI),
/// search the food list, recent and saved, copy a past meal or day, type it in. All but the photo
/// and the words work offline.
class MealAddScreen extends StatefulWidget {
  final AppState? s;
  final String? day;
  final String? slot;
  final int tab;
  final String typed; // "Type it in" starts its name box with this (from "What did I eat?")
  const MealAddScreen({super.key, this.s, this.day, this.slot, this.tab = 0, this.typed = ''});
  @override
  State<MealAddScreen> createState() => _MealAddScreenState();
}

class _MealAddScreenState extends State<MealAddScreen> {
  late final AppState s = appFor(widget.s);
  late final String day = widget.day ?? todayKey();
  late String slot = widget.slot ?? slotNow();
  late Future<FoodList> foods = foodListFor(s);

  /// Reads the food list again (a food of the person's own was made, changed or hidden here).
  void _refreshFoods() {
    if (mounted) setState(() { foods = foodListFor(s); }); // a block: setState may not return the Future
  }

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: 4,
        initialIndex: widget.tab.clamp(0, 3),
        child: Scaffold(
          appBar: AppBar(
            title: Text('Add food · ${dayWords(day)}'),
            bottom: const TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [
              Tab(text: 'Search'),
              Tab(text: 'Recent & saved'),
              Tab(text: 'Copy'),
              Tab(text: 'Type it in'),
            ]),
          ),
          body: SafeArea(
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
                  for (final sl in mealSlots)
                    ChoiceChip(
                      key: Key('slot_$sl'),
                      avatar: Icon(slotIcon[sl], size: 18),
                      label: Text(slotLabel[sl]!),
                      selected: slot == sl,
                      onSelected: (_) => setState(() => slot = sl),
                    ),
                ]),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 4),
                child: Wrap(spacing: 8, runSpacing: 6, children: [
                  FilledButton.tonalIcon(
                    key: const Key('addTakePhoto'),
                    icon: const Icon(Icons.photo_camera_outlined),
                    label: const Text('Photo'),
                    onPressed: () => openMealPhoto(context, s, day: day, slot: slot, camera: true),
                  ),
                  FilledButton.tonalIcon(
                    key: const Key('addPickPhoto'),
                    icon: const Icon(Icons.photo_library_outlined),
                    label: const Text('Gallery'),
                    onPressed: () => openMealPhoto(context, s, day: day, slot: slot, camera: false),
                  ),
                  FilledButton.tonalIcon(
                    key: const Key('addSayIt'),
                    icon: const Icon(Icons.chat_outlined),
                    label: const Text('Say it'),
                    onPressed: () => openMealWords(context, s, day: day, slot: slot),
                  ),
                ]),
              ),
              Expanded(
                child: TabBarView(children: [
                  _SearchTab(s: s, day: day, slot: () => slot, foods: foods),
                  _RecentTab(s: s, day: day, slot: () => slot, foods: foods, refresh: _refreshFoods),
                  _CopyTab(s: s, day: day, slot: () => slot),
                  _TypeTab(s: s, day: day, slot: () => slot, typed: widget.typed),
                ]),
              ),
            ]),
          ),
        ),
      );
}

// ---------------------------------------------------------------------------------------------
// Search

class _SearchTab extends StatefulWidget {
  final AppState s;
  final String day;
  final String Function() slot;
  final Future<FoodList> foods;
  const _SearchTab({required this.s, required this.day, required this.slot, required this.foods});
  @override
  State<_SearchTab> createState() => _SearchTabState();
}

class _SearchTabState extends State<_SearchTab> with AutomaticKeepAliveClientMixin {
  final q = TextEditingController();

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    q.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final hide = widget.s.settings.mealHide;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
        child: TextField(
          key: const Key('foodSearch'),
          controller: q,
          enableIMEPersonalizedLearning: !keyboardHidden,
          textInputAction: TextInputAction.search,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search),
            hintText: 'Search foods: "chicken breast", "oats"',
            suffixIcon: q.text.isEmpty ? null : IconButton(tooltip: 'Clear', icon: const Icon(Icons.clear), onPressed: () => setState(q.clear)),
          ),
        ),
      ),
      Expanded(
        child: FutureBuilder<FoodList>(
          future: widget.foods,
          builder: (c, snap) {
            if (snap.hasError) return LoadFailed(error: snap.error, stack: snap.stackTrace, what: 'the food list');
            final list = snap.data;
            if (list == null) return const Center(child: CircularProgressIndicator());
            final hits = list.search(q.text, limit: 40);
            if (hits.isEmpty) {
              final said = q.text.trim();
              return ListView(padding: const EdgeInsets.all(16), children: [
                Dim('Nothing found for "${q.text}". Try fewer words, say it to the AI, or type it in (the last tab).', size: 14),
                if (said.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.tonalIcon(
                      key: const Key('searchSayIt'),
                      icon: const Icon(Icons.chat_outlined),
                      label: Text('Say it: "$said"'),
                      onPressed: () => openMealWords(context, widget.s, day: widget.day, slot: widget.slot(), said: said),
                    ),
                  ),
                ],
              ]);
            }
            return ListView.builder(
              itemCount: hits.length + 1,
              itemBuilder: (c, i) {
                if (i == hits.length) return Padding(padding: const EdgeInsets.all(12), child: Dim(FoodList.attribution, size: 12));
                final f = hits[i];
                final pp = f.defaultPortion;
                return ListTile(
                  title: Text(f.name),
                  subtitle: Dim(hide ? portionLabel(pp) : '${portionLabel(pp)} · ${kcalText(f.kcalFor(pp.grams))}', size: 13),
                  onTap: () => portionSheet(context, widget.s, f, day: widget.day, slot: widget.slot()),
                  trailing: IconButton(
                    tooltip: 'Add ${f.name}, ${portionLabel(pp)}',
                    icon: Icon(Icons.add_circle_outline, color: C.teal),
                    onPressed: () => quickAddFood(context, widget.s, f, day: widget.day, slot: widget.slot()),
                  ),
                );
              },
            );
          },
        ),
      ),
    ]);
  }
}

/// One tap: [f] in the portion used last for it (else its usual portion).
Future<void> quickAddFood(BuildContext context, AppState s, Food f, {required String day, required String slot, String source = 'search'}) async {
  final r = s.repo.meals;
  final id = entryFoodId(f);
  final pref = await r.pref(id);
  var portion = f.defaultPortion;
  double qty = 1;
  if (pref != null && pref.grams != null && pref.grams! > 0) {
    final same = f.portions.where((x) => x.label == pref.portion).firstOrNull;
    if (same != null) {
      portion = same;
      qty = pref.grams! / same.grams;
    } else {
      portion = Portion('', pref.grams!);
    }
  }
  final grams = portion.grams * qty;
  if (!context.mounted) return;
  await logWithUndo(context, s, [entryOf(f, day: day, slot: slot, grams: grams, portion: portion.label == 'typical portion' ? 'usual portion' : portion.label, qty: portion.label.isEmpty ? null : qty, source: source)]);
}

/// Pick the amount of [f], see its numbers, save it as a favourite, add it.
Future<void> portionSheet(BuildContext context, AppState s, Food f, {required String day, required String slot, String source = 'search'}) async {
  final pref = await s.repo.meals.pref(entryFoodId(f));
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: C.card,
    builder: (c) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
      child: _PortionSheet(s: s, f: f, day: day, slot: slot, source: source, fav: pref?.fav ?? false, outer: context),
    ),
  );
}

class _PortionSheet extends StatefulWidget {
  final AppState s;
  final Food f;
  final String day, slot, source;
  final bool fav;
  final BuildContext outer;
  const _PortionSheet({required this.s, required this.f, required this.day, required this.slot, required this.source, required this.fav, required this.outer});
  @override
  State<_PortionSheet> createState() => _PortionSheetState();
}

class _PortionSheetState extends State<_PortionSheet> {
  late final List<Portion> options = [...widget.f.portions, const Portion('grams', 1)];
  late Portion portion = options.first;
  late final qty = TextEditingController(text: portion.label == 'grams' ? '100' : '1');
  late bool fav = widget.fav;

  @override
  void dispose() {
    qty.dispose();
    super.dispose();
  }

  double get grams => (readNum(qty.text) ?? 0) * portion.grams;

  @override
  Widget build(BuildContext context) {
    final f = widget.f;
    final g = grams;
    final hide = widget.s.settings.mealHide;
    final isGrams = portion.label == 'grams';
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(f.name, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
            IconButton(
              key: const Key('favFood'),
              tooltip: fav ? 'Saved: tap to unsave' : 'Save this food',
              icon: Icon(fav ? Icons.star : Icons.star_border, color: C.gold),
              onPressed: () async {
                setState(() => fav = !fav);
                await widget.s.repo.meals.setFav(entryFoodId(f), fav);
                widget.s.foodChanged();
              },
            ),
          ]),
          Dim(f.source == 'fndds' ? 'From the food list' : (f.source == 'recipe' ? 'One of my recipes' : 'One of my foods'), size: 13),
          const SizedBox(height: 8),
          DropdownButtonFormField<int>(
            key: const Key('portionPick'),
            isExpanded: true,
            initialValue: options.indexOf(portion),
            decoration: const InputDecoration(labelText: 'Portion'),
            items: [for (var i = 0; i < options.length; i++) DropdownMenuItem(value: i, child: Text(options[i].label == 'grams' ? 'grams' : portionLabel(options[i]), overflow: TextOverflow.ellipsis))],
            onChanged: (i) => setState(() {
              final was = portion.label == 'grams';
              portion = options[i!];
              if (portion.label == 'grams' && !was) qty.text = '100';
              if (portion.label != 'grams' && was) qty.text = '1';
            }),
          ),
          TextField(
            key: const Key('portionQty'),
            controller: qty,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            enableIMEPersonalizedLearning: !keyboardHidden,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(labelText: isGrams ? 'How many grams' : 'How many', suffixText: isGrams ? 'g' : null),
          ),
          const SizedBox(height: 8),
          if (!hide && g > 0)
            Semantics(
              liveRegion: true,
              child: Text('${gramsText(g)}: ${kcalText(f.kcalFor(g))} · protein ${gramsText(f.proteinFor(g))} · carbs ${gramsText(f.carbsFor(g))} · fat ${gramsText(f.fatFor(g))}'),
            ),
          if (hide && g > 0) Text(gramsText(g)),
          const SizedBox(height: 12),
          FilledButton(
            key: const Key('portionAdd'),
            onPressed: g <= 0 || g > mealMaxAmount
                ? null
                : () async {
                    Navigator.pop(context);
                    final e = entryOf(f,
                        day: widget.day,
                        slot: widget.slot,
                        grams: g,
                        portion: isGrams ? '' : (portion.label == 'typical portion' ? 'usual portion' : portion.label),
                        qty: isGrams ? null : readNum(qty.text),
                        source: widget.source);
                    try {
                      await logWithUndo(widget.outer, widget.s, [e]);
                      await widget.s.repo.meals.rememberPortion(entryFoodId(f), isGrams ? '' : portion.label, g);
                    } on ArgumentError catch (err) {
                      if (widget.outer.mounted) toast(widget.outer, 'Not added: ${err.message}');
                    }
                  },
            child: Text('Add to ${slotLabel[widget.slot]!.toLowerCase()}'),
          ),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Recent and saved

class _RecentData {
  final List<SavedMeal> meals;
  final List<Food> favs;
  final List<RecentFood> recent;
  final List<MyFood> mine;
  const _RecentData(this.meals, this.favs, this.recent, this.mine);
}

/// Logs [l] with Undo; a limit the repo refuses is said in plain words, never thrown at the tap.
Future<void> _logSafely(BuildContext c, AppState s, List<MealEntry> l, {String? what}) async {
  try {
    await logWithUndo(c, s, l, what: what);
  } on ArgumentError catch (err) {
    if (c.mounted) toast(c, 'Not added: ${err.message}');
  }
}

class _RecentTab extends StatelessWidget {
  final AppState s;
  final String day;
  final String Function() slot;
  final Future<FoodList> foods;
  final VoidCallback refresh; // the food list must be read again (own food made, changed, hidden)
  const _RecentTab({required this.s, required this.day, required this.slot, required this.foods, required this.refresh});

  Future<_RecentData> _load() async {
    final r = s.repo.meals;
    final list = await foods;
    final favs = [for (final p in await r.favs()) foodOfEntry(list, p.foodId)].whereType<Food>().toList()..sort((a, b) => a.name.compareTo(b.name));
    return _RecentData(await r.savedMeals(), favs, await r.recentFoods(), await r.myFoods());
  }

  Future<void> _logMeal(BuildContext c, SavedMeal m) async {
    final List<MealEntry> got;
    try {
      got = await s.repo.meals.logSaved(m, day, slot());
    } on ArgumentError catch (err) {
      if (c.mounted) toast(c, 'Not added: ${err.message}');
      return;
    }
    s.foodChanged();
    if (c.mounted && got.isNotEmpty) {
      undoSnack(c, 'Added ${m.name}', () async {
        await s.repo.meals.deleteBatch(got.first.batch!);
        s.foodChanged();
      });
    }
  }

  Future<void> _newRecipe(BuildContext c) async {
    await openRecipe(c, s, day: day, slot: slot());
    refresh();
    s.foodChanged(); // the lists read again with the new food list
  }

  Future<void> _edit(BuildContext c, MyFood m) async {
    if (m.src == Recipe.src) {
      await openRecipe(c, s, food: m, day: day, slot: slot());
    } else {
      await editMyFood(c, s, m);
    }
    refresh();
    s.foodChanged(); // the lists read again with the new food list
  }

  /// "Remove" one of my foods: hidden, never deleted (old days keep it), with Undo.
  Future<void> _hide(BuildContext c, MyFood m) async {
    final r = s.repo.meals;
    await r.hideFood(m.id);
    refresh();
    s.foodChanged();
    if (c.mounted) {
      undoSnack(c, 'Hid ${m.name}. Days you logged keep it.', () async {
        await r.hideFood(m.id, hidden: false);
        refresh();
        s.foodChanged();
      });
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: s,
        builder: (c, _) => CachedFuture<_RecentData>(
          cacheKey: s.foodVersion,
          load: _load,
          builder: (c, snap) {
            if (snap.hasError) return LoadFailed(error: snap.error, stack: snap.stackTrace, what: 'your recent foods');
            final d = snap.data;
            if (d == null) return const Center(child: CircularProgressIndicator());
            final hide = s.settings.mealHide;
            final newRecipe = ListTile(
              key: const Key('newRecipe'),
              leading: Icon(Icons.soup_kitchen_outlined, color: C.green),
              title: const Text('New recipe'),
              subtitle: const Dim('A dish from its ingredients, logged by grams or portion', size: 13),
              onTap: () => _newRecipe(c),
            );
            if (d.meals.isEmpty && d.favs.isEmpty && d.recent.isEmpty && d.mine.isEmpty) {
              return ListView(children: [
                const Padding(padding: EdgeInsets.all(16), child: Dim('Foods you add show up here, so the next time is one tap. Save a whole meal from a day\'s meal menu (⋮).', size: 14)),
                newRecipe,
              ]);
            }
            return ListView(children: [
              if (d.meals.isNotEmpty) const _Head('Usual meals'),
              for (final m in d.meals)
                ListTile(
                  leading: const Icon(Icons.bookmark_outline),
                  title: Text(m.name),
                  subtitle: Dim(hide ? '${m.items.length} items' : '${m.items.length} items · ${kcalText(m.kcal)}', size: 13),
                  // the sheet: its items and amounts, a new name, which meal
                  onTap: () => openSavedMealSheet(c, s, m, day: day, slot: slot()),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    IconButton(
                      tooltip: 'Add ${m.name} as saved',
                      icon: Icon(Icons.add_circle_outline, color: C.green),
                      onPressed: () => _logMeal(c, m),
                    ),
                    IconButton(
                      tooltip: 'Remove the saved meal ${m.name}',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () async {
                        final gone = await s.repo.meals.deleteSavedMeal(m.id);
                        s.foodChanged();
                        if (c.mounted && gone != null) {
                          undoSnack(c, 'Removed the saved meal ${m.name}', () async {
                            await s.repo.meals.restoreSavedMeal(gone);
                            s.foodChanged();
                          });
                        }
                      },
                    ),
                  ]),
                ),
              if (d.favs.isNotEmpty) const _Head('Saved foods'),
              for (final f in d.favs)
                ListTile(
                  leading: Icon(Icons.star, color: C.gold),
                  title: Text(f.name),
                  onTap: () => portionSheet(c, s, f, day: day, slot: slot(), source: 'saved'),
                  trailing: IconButton(
                    tooltip: 'Add ${f.name}',
                    icon: Icon(Icons.add_circle_outline, color: C.teal),
                    onPressed: () => quickAddFood(c, s, f, day: day, slot: slot(), source: 'saved'),
                  ),
                ),
              if (d.recent.isNotEmpty) const _Head('Recent'),
              for (final x in d.recent)
                ListTile(
                  leading: const Icon(Icons.history),
                  title: Text(x.name),
                  subtitle: Dim([
                    if (x.portion.isNotEmpty) x.qty == null || (x.qty! - 1).abs() < 1e-6 ? x.portion : '${x.qty!.toStringAsFixed(x.qty! % 1 == 0 ? 0 : 1)} x ${x.portion}' else if (x.grams != null) gramsText(x.grams!),
                    if (!hide) kcalText(x.kcal),
                  ].join(' · '), size: 13),
                  onTap: () => _logSafely(c, s, [x.entry(day, slot())]),
                  trailing: IconButton(
                    tooltip: 'Add ${x.name} again',
                    icon: Icon(Icons.add_circle_outline, color: C.teal),
                    onPressed: () => _logSafely(c, s, [x.entry(day, slot())]),
                  ),
                ),
              const _Head('My foods'),
              newRecipe,
              for (final m in d.mine)
                ListTile(
                  key: Key('myFood_${m.id}'),
                  leading: Icon(m.src == Recipe.src ? Icons.soup_kitchen_outlined : Icons.restaurant_outlined),
                  title: Text(m.name),
                  subtitle: Dim(_mineWords(m, hide), size: 13),
                  onTap: () => portionSheet(c, s, foodOfMine(m), day: day, slot: slot()),
                  trailing: PopupMenuButton<String>(
                    tooltip: 'More for ${m.name}',
                    onSelected: (v) => v == 'edit' ? _edit(c, m) : _hide(c, m),
                    itemBuilder: (_) => [
                      PopupMenuItem(value: 'edit', child: Text(m.src == Recipe.src ? 'Change the recipe' : 'Edit')),
                      const PopupMenuItem(value: 'hide', child: Text('Hide')),
                    ],
                  ),
                ),
            ]);
          },
        ),
      );

  /// "Recipe · 4 portions · 450 kcal a portion" / "My food · 250 kcal per 100 g" (no numbers when
  /// they are hidden).
  static String _mineWords(MyFood m, bool hide) {
    final r = Recipe.of(m);
    if (r != null) {
      final what = r.serves == 1 ? 'Recipe' : 'Recipe · ${r.serves} portions';
      return hide ? what : '$what · ${kcalText(m.kcal100 * r.portionGrams / 100)}${r.serves == 1 ? '' : ' a portion'}';
    }
    return hide ? 'My food' : 'My food · ${kcalText(m.kcal100)} per 100 g';
  }
}

/// Edit one of my foods (not a recipe): name, brand, numbers per 100 g, one portion. Old days keep
/// their numbers; Undo puts the food back as it was.
Future<void> editMyFood(BuildContext context, AppState s, MyFood m) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: C.card,
      builder: (c) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
        child: _MyFoodSheet(s: s, m: m, outer: context),
      ),
    );

class _MyFoodSheet extends StatefulWidget {
  final AppState s;
  final MyFood m;
  final BuildContext outer;
  const _MyFoodSheet({required this.s, required this.m, required this.outer});
  @override
  State<_MyFoodSheet> createState() => _MyFoodSheetState();
}

class _MyFoodSheetState extends State<_MyFoodSheet> {
  static String _n(double v) {
    final r = (v * 10).round() / 10;
    return r == r.roundToDouble() ? r.round().toString() : r.toStringAsFixed(1);
  }

  late final MyFood m = widget.m;
  late final name = TextEditingController(text: m.name), brand = TextEditingController(text: m.brand);
  late final kcal = TextEditingController(text: _n(m.kcal100)), p = TextEditingController(text: _n(m.p100)), c = TextEditingController(text: _n(m.c100)), f = TextEditingController(text: _n(m.f100));
  late final fiber = TextEditingController(text: m.fiber100 == null ? '' : _n(m.fiber100!));
  late final pName = TextEditingController(text: m.portions.isEmpty ? '' : m.portions.first.name), pGrams = TextEditingController(text: m.portions.isEmpty ? '' : _n(m.portions.first.grams));
  late bool numbers = !widget.s.settings.mealHide; // hidden numbers wait behind a tap
  String? problem;

  @override
  void dispose() {
    for (final x in [name, brand, kcal, p, c, f, fiber, pName, pGrams]) {
      x.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final n = name.text.trim();
    final k = readNum(kcal.text), pp = readNum(p.text.isEmpty ? '0' : p.text), cc = readNum(c.text.isEmpty ? '0' : c.text), ff = readNum(f.text.isEmpty ? '0' : f.text);
    final fi = fiber.text.trim().isEmpty ? null : readNum(fiber.text);
    final pn = pName.text.trim(), pg = pGrams.text.trim().isEmpty ? null : readNum(pGrams.text);
    String? bad;
    if (n.isEmpty) bad = 'Type a name.';
    if (k == null || k > 900 || [pp, cc, ff].any((v) => v == null || v > 100) || (fiber.text.trim().isNotEmpty && (fi == null || fi > 100))) {
      bad ??= 'Per 100 g: calories up to 900, each macro up to 100 g.';
    }
    if (pn.isEmpty != (pg == null) || (pg != null && (pg <= 0 || pg > mealMaxAmount))) bad ??= 'A portion needs its name and its grams (1 to 20,000 g), or leave both empty.';
    if (bad != null) {
      setState(() => problem = bad);
      return;
    }
    final portions = [if (pn.isNotEmpty && pg != null) FoodPortion(pn, pg), ...m.portions.skip(1)];
    final x = MyFood(id: m.id, src: m.src, name: n, brand: brand.text.trim(), kcal100: k!, p100: pp!, c100: cc!, f100: ff!, fiber100: fi, portions: portions, created: m.created, hidden: m.hidden, extra: m.extra);
    final r = widget.s.repo.meals;
    try {
      await r.saveFood(x);
    } on ArgumentError catch (err) {
      if (mounted) setState(() => problem = 'Not saved: ${err.message}');
      return;
    }
    widget.s.foodChanged();
    if (mounted) Navigator.pop(context);
    final outer = widget.outer;
    if (outer.mounted) {
      undoSnack(outer, 'Changed $n. Days you logged keep their numbers.', () async {
        await r.saveFood(m);
        widget.s.foodChanged();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final kb = !keyboardHidden;
    final box = macroBoxWidth(context);
    Widget field(TextEditingController x, String label, {String suffix = 'g', Key? key}) => TextField(
          key: key,
          controller: x,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          enableIMEPersonalizedLearning: kb,
          decoration: InputDecoration(labelText: label, suffixText: suffix),
        );
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Edit my food', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
          TextField(key: const Key('myFoodName'), controller: name, enableIMEPersonalizedLearning: kb, decoration: const InputDecoration(labelText: 'Name')),
          TextField(key: const Key('myFoodBrand'), controller: brand, enableIMEPersonalizedLearning: kb, decoration: const InputDecoration(labelText: 'Brand (optional)')),
          if (!numbers) Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: () => setState(() => numbers = true), child: const Text('Show the numbers'))),
          if (numbers) ...[
            const SizedBox(height: 6),
            const Dim('Per 100 g', size: 13),
            field(kcal, 'Calories', suffix: 'kcal', key: const Key('myFoodKcal')),
            Wrap(spacing: 12, children: [
              for (final (x, l, k) in [(p, 'Protein', 'myFoodP'), (c, 'Carbs', 'myFoodC'), (f, 'Fat', 'myFoodF'), (fiber, 'Fibre', 'myFoodFiber')]) SizedBox(width: box, child: field(x, l, key: Key(k))),
            ]),
          ],
          const SizedBox(height: 6),
          Wrap(spacing: 12, children: [
            SizedBox(width: box == double.infinity ? double.infinity : box * 1.6, child: TextField(key: const Key('myFoodPortion'), controller: pName, enableIMEPersonalizedLearning: kb, decoration: const InputDecoration(labelText: 'Portion', hintText: '1 slice'))),
            SizedBox(width: box, child: field(pGrams, 'Its grams', key: const Key('myFoodPortionGrams'))),
          ]),
          if (problem != null) Padding(padding: const EdgeInsets.only(top: 8), child: Problem([problem!])),
          const SizedBox(height: 12),
          FilledButton(key: const Key('myFoodSave'), onPressed: _save, child: const Text('Save')),
          const SizedBox(height: 4),
          const Dim('Days you already logged keep their numbers.', size: 12),
        ]),
      ),
    );
  }
}

class _Head extends StatelessWidget {
  final String text;
  const _Head(this.text);
  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.fromLTRB(16, 14, 16, 4), child: Text(text, style: TextStyle(fontWeight: FontWeight.w700, color: C.dim)));
}

// ---------------------------------------------------------------------------------------------
// Copy a past meal or day

class _CopyTab extends StatelessWidget {
  final AppState s;
  final String day;
  final String Function() slot;
  const _CopyTab({required this.s, required this.day, required this.slot});

  Future<List<DayTotals>> _load() async {
    final to = addDays(day, 1), from = addDays(day, -45);
    final t = await s.repo.meals.totals(from, to);
    return [for (final d in t.values) if (d.day != day) d].reversed.toList();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: s,
        builder: (c, _) => CachedFuture<List<DayTotals>>(
          cacheKey: s.foodVersion,
          load: _load,
          builder: (c, snap) {
            if (snap.hasError) return LoadFailed(error: snap.error, stack: snap.stackTrace, what: 'your past days');
            final l = snap.data;
            if (l == null) return const Center(child: CircularProgressIndicator());
            if (l.isEmpty) return const Padding(padding: EdgeInsets.all(16), child: Dim('Days you log show up here to copy.', size: 14));
            final hide = s.settings.mealHide;
            return ListView(children: [
              const Padding(padding: EdgeInsets.fromLTRB(16, 8, 16, 4), child: Dim('Tap a day to copy one meal or the whole day.', size: 13)),
              for (final d in l)
                ListTile(
                  title: Text(dayWords(d.day)),
                  subtitle: Dim(hide ? '${d.entries} items' : '${d.entries} items · ${kcalText(d.kcal)}', size: 13),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _pick(c, d.day),
                ),
            ]);
          },
        ),
      );

  Future<void> _pick(BuildContext context, String from) async {
    final entries = await s.repo.meals.day(from);
    if (!context.mounted) return;
    final bySlot = <String, int>{};
    for (final e in entries) {
      bySlot[e.slot] = (bySlot[e.slot] ?? 0) + 1;
    }
    final to = slot();
    final pick = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: C.card,
      builder: (c) => SafeArea(
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.all(12), children: [
          Padding(padding: const EdgeInsets.all(4), child: Text('Copy from ${dayWords(from)} to ${dayWords(day).toLowerCase() == 'today' ? 'today' : dayWords(day)}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700))),
          ListTile(leading: const Icon(Icons.copy_all), title: const Text('The whole day'), subtitle: Dim('${entries.length} items, each into its own meal', size: 13), onTap: () => Navigator.pop(c, '*')),
          for (final sl in mealSlots)
            if (bySlot[sl] != null)
              ListTile(
                leading: Icon(slotIcon[sl]),
                title: Text(slotLabel[sl]!),
                subtitle: Dim('${bySlot[sl]} items, into ${slotLabel[to]!.toLowerCase()}', size: 13),
                onTap: () => Navigator.pop(c, sl),
              ),
        ]),
      ),
    );
    if (pick == null || !context.mounted) return;
    await copyWithUndo(context, s, from, day, slot: pick == '*' ? null : pick, toSlot: pick == '*' ? null : to);
  }
}

// ---------------------------------------------------------------------------------------------
// Type it in

class _TypeTab extends StatefulWidget {
  final AppState s;
  final String day;
  final String Function() slot;
  final String typed;
  const _TypeTab({required this.s, required this.day, required this.slot, this.typed = ''});
  @override
  State<_TypeTab> createState() => _TypeTabState();
}

class _TypeTabState extends State<_TypeTab> with AutomaticKeepAliveClientMixin {
  late final name = TextEditingController(text: widget.typed), kcal = TextEditingController(), p = TextEditingController(), c = TextEditingController(), f = TextEditingController(), grams = TextEditingController();
  bool keep = false;
  bool numbers = false; // with hidden numbers the number fields wait behind a tap
  String? problem;

  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    for (final x in [name, kcal, p, c, f, grams]) {
      x.dispose();
    }
    super.dispose();
  }

  Future<void> _add() async {
    final s = widget.s;
    final n = name.text.trim();
    final g = grams.text.trim().isEmpty ? null : readNum(grams.text);
    final pp = readNum(p.text.isEmpty ? '0' : p.text), cc = readNum(c.text.isEmpty ? '0' : c.text), ff = readNum(f.text.isEmpty ? '0' : f.text);
    // no calories typed: worked out from the macros (4 / 4 / 9)
    final k = kcal.text.trim().isEmpty ? (pp == null || cc == null || ff == null ? null : 4 * pp + 4 * cc + 9 * ff) : readNum(kcal.text);
    String? bad;
    if (n.isEmpty && (k == null || k == 0)) bad = 'Type a name, or the calories for a quick add.';
    if (grams.text.trim().isNotEmpty && (g == null || g <= 0 || g > mealMaxAmount)) bad = 'The amount should be 1 to 20,000 g.';
    if (k == null || k > mealMaxKcal || [pp, cc, ff].any((v) => v == null || v > mealMaxGrams)) bad ??= 'Check the numbers: calories up to 20,000, each macro up to 2,000 g.';
    if (keep && (g == null || g <= 0)) bad ??= 'To keep it in My foods, type the grams it was.';
    if (bad != null) {
      setState(() => problem = bad);
      return;
    }
    setState(() => problem = null);
    final r = s.repo.meals;
    String? foodId;
    if (keep && g != null && n.isNotEmpty) {
      final per = 100 / g;
      final kc = k! * per, pr = pp! * per, ca = cc! * per, fa = ff! * per;
      if (kc > 900 || pr > 100 || ca > 100 || fa > 100) {
        setState(() => problem = 'Those numbers are more than 100 g can hold: check the grams.');
        return;
      }
      final food = await r.saveFood(MyFood(id: r.newFoodId(), name: n, kcal100: kc, p100: pr, c100: ca, f100: fa));
      foodId = food.id;
    }
    final e = MealEntry(day: widget.day, slot: widget.slot(), at: DateTime.now(), foodId: foodId, name: n.isEmpty ? 'Quick add' : n, grams: g, kcal: k!, p: pp!, c: cc!, f: ff!, source: n.isEmpty ? 'quick' : 'manual');
    if (!mounted) return;
    try {
      await logWithUndo(context, s, [e]);
    } on ArgumentError catch (err) {
      if (mounted) setState(() => problem = 'Not added: ${err.message}');
      return;
    }
    for (final x in [name, kcal, p, c, f, grams]) {
      x.clear();
    }
    setState(() => keep = false);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final hide = widget.s.settings.mealHide;
    final kb = !keyboardHidden;
    Widget field(TextEditingController x, String label, {String suffix = 'g', Key? key}) => TextField(
          key: key,
          controller: x,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          enableIMEPersonalizedLearning: kb,
          decoration: InputDecoration(labelText: label, suffixText: suffix),
        );
    final showNumbers = !hide || numbers;
    return ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 24), children: [
      TextField(key: const Key('typeName'), controller: name, enableIMEPersonalizedLearning: kb, decoration: const InputDecoration(labelText: 'What was it?', hintText: 'e.g. Mum\'s lasagne')),
      field(grams, 'Amount (optional)', key: const Key('typeGrams')),
      if (!showNumbers)
        Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: () => setState(() => numbers = true), child: const Text('Add numbers (optional)'))),
      if (showNumbers) ...[
        field(kcal, 'Calories', suffix: 'kcal', key: const Key('typeKcal')),
        // grows with the text size, so at large text each box takes a row of its own (wave 3 E)
        Wrap(spacing: 12, children: [
          for (final (x, l, k) in [(p, 'Protein', 'typeP'), (c, 'Carbs', 'typeC'), (f, 'Fat', 'typeF')]) SizedBox(width: macroBoxWidth(context), child: field(x, l, key: Key(k))),
        ]),
        const Dim('Leave calories empty to work them out from protein, carbs and fat. Calories alone is a quick add.', size: 12),
      ],
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: keep,
        onChanged: (v) => setState(() => keep = v),
        title: const Text('Keep it in My foods'),
        subtitle: const Dim('Then search finds it next time (needs the amount).', size: 12),
      ),
      if (problem != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Problem([problem!])),
      // a name with no numbers is never logged as 0 kcal: the one button asks the AI instead
      ListenableBuilder(
        listenable: Listenable.merge([name, kcal, p, c, f, grams]),
        builder: (context, _) {
          if (!_needsAi) return FilledButton(key: const Key('typeAdd'), onPressed: _add, child: Text('Add to ${slotLabel[widget.slot()]!.toLowerCase()}'));
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            FilledButton.icon(
              key: const Key('typeAskAi'),
              icon: const Icon(Icons.auto_awesome),
              label: const Text('Work it out with AI'),
              onPressed: () => openMealWords(context, widget.s, day: widget.day, slot: widget.slot(), said: _saidText),
            ),
            const Padding(padding: EdgeInsets.only(top: 4), child: Dim('No calories typed. Type them (or protein, carbs and fat) to add it as it is.', size: 12)),
          ]);
        },
      ),
    ]);
  }

  /// A name but no number at all: Add would log 0 kcal, so the button asks the AI.
  bool get _needsAi => name.text.trim().isNotEmpty && [kcal, p, c, f].every((x) => x.text.trim().isEmpty);

  /// What the AI gets to see first (the person still checks it on the send preview).
  String get _saidText {
    final n = name.text.trim(), g = grams.text.trim();
    return g.isEmpty ? n : '$n, $g g';
  }
}
