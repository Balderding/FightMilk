import 'package:flutter/material.dart';

import '../../ui/app_state.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../entry.dart';
import 'meal_protein_fill.dart';
import '../nutrition.dart' show estimateFooter;
import 'meal_add_screen.dart';
import 'meal_entry_sheet.dart';
import 'meal_gauge.dart' show TargetHidden, targetHiddenWhy, updateGoalWords;
import 'meal_ui.dart';

/// Any day's food: its meals by slot, the totals against THAT day's target, edit and remove with
/// Undo, copy a meal or the whole day, save a meal as a usual meal. Arrows step a day at a time.
class MealDayScreen extends StatefulWidget {
  final String day;
  final AppState? s;
  const MealDayScreen({super.key, required this.day, this.s});
  @override
  State<MealDayScreen> createState() => _MealDayScreenState();
}

class _MealDayScreenState extends State<MealDayScreen> {
  late final AppState s = appFor(widget.s);
  late String day = parseDay(widget.day) == null ? todayKey() : widget.day;

  @override
  Widget build(BuildContext context) {
    final last = addDays(todayKey(), 365);
    return Scaffold(
      appBar: AppBar(
        title: Text(dayWords(day)),
        actions: [
          IconButton(tooltip: 'The day before', icon: const Icon(Icons.chevron_left), onPressed: day.compareTo('1990-01-02') < 0 ? null : () => setState(() => day = addDays(day, -1))),
          IconButton(tooltip: 'The day after', icon: const Icon(Icons.chevron_right), onPressed: day.compareTo(last) >= 0 ? null : () => setState(() => day = addDays(day, 1))),
          _DayMenu(s: s, day: day),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('dayAdd'),
        onPressed: () => openAddFood(context, s, day: day, slot: day == todayKey() ? null : 'snack'),
        icon: const Icon(Icons.add),
        label: const Text('Add food'),
      ),
      body: SafeArea(child: MealDayView(s: s, day: day)),
    );
  }
}

/// The day's ⋮ menu: copy the whole day, save it as a usual meal.
class _DayMenu extends StatelessWidget {
  final AppState s;
  final String day;
  const _DayMenu({required this.s, required this.day});

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
        tooltip: 'More for this day',
        onSelected: (v) async {
          if (v == 'copy') {
            final to = await pickDay(context, exclude: day, title: 'Copy this whole day to which day?');
            if (to != null && context.mounted) await copyWithUndo(context, s, day, to);
          } else if (v == 'save') {
            await saveAsMeal(context, s, day);
          }
        },
        itemBuilder: (_) => const [
          PopupMenuItem(value: 'copy', child: Text('Copy this day to…')),
          PopupMenuItem(value: 'save', child: Text('Save this day as a usual meal')),
        ],
      );
}

/// Asks for a name and saves [day]'s entries (only [slot] when given) as a usual meal.
Future<void> saveAsMeal(BuildContext context, AppState s, String day, {String? slot}) async {
  final ctl = TextEditingController(text: slot == null ? 'My usual day' : 'My usual ${slotLabel[slot]!.toLowerCase()}');
  final name = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: C.card,
    builder: (c) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('Save as a usual meal', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
            const Dim('Then it is one tap under Add food, Recent & saved.', size: 13),
            TextField(key: const Key('savedMealName'), controller: ctl, autofocus: true, enableIMEPersonalizedLearning: !keyboardHidden, decoration: const InputDecoration(labelText: 'Name')),
            const SizedBox(height: 12),
            FilledButton(key: const Key('savedMealSave'), onPressed: () => Navigator.pop(c, ctl.text.trim()), child: const Text('Save')),
          ]),
        ),
      ),
    ),
  );
  ctl.dispose();
  if (name == null || name.isEmpty || !context.mounted) return;
  final m = await s.repo.meals.saveMealFrom(name, day, slot: slot);
  s.foodChanged();
  if (context.mounted) {
    undoSnack(context, 'Saved "${m.name}" (${m.items.length} items)', () async {
      await s.repo.meals.deleteSavedMeal(m.id);
      s.foodChanged();
    });
  }
}

class _DayData {
  final List<MealEntry> entries;
  final MealTarget? target;
  const _DayData(this.entries, this.target);
}

/// The body of a day: totals card, then each meal with its entries. Used by the day screen and by
/// the Meal Plan home (for today). [header] goes above the totals (the home's gauge).
class MealDayView extends StatelessWidget {
  final AppState s;
  final String day;
  final List<Widget> header;
  final bool partlySwitch; // the "Partly logged" switch (the day screen; not the home)
  const MealDayView({super.key, required this.s, required this.day, this.header = const [], this.partlySwitch = true});

  Future<_DayData> _load() async {
    final r = s.repo.meals;
    return _DayData(await r.day(day), await r.targetOn(day));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: s,
        builder: (c, _) => CachedFuture<_DayData>(
          cacheKey: '$day|${s.foodVersion}|${s.settings.mealHide}',
          load: _load,
          builder: (c, snap) {
            if (snap.hasError) return LoadFailed(error: snap.error, stack: snap.stackTrace, what: 'this day\'s food');
            final d = snap.data;
            if (d == null) return const Center(child: CircularProgressIndicator());
            final hide = s.settings.mealHide;
            final totals = DayTotals.of(day, d.entries);
            // the stored target through today's safety rules (no refused lose)
            final why = targetHiddenWhy(s, d.target);
            final target = why == null ? d.target : null;
            return ListView(padding: const EdgeInsets.only(bottom: 96), children: [
              ...header,
              Card(
                key: const Key('dayTotals'),
                margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    Text(target == null || hide ? 'This day' : 'This day against its target', style: const TextStyle(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 4),
                    TotalsBlock(totals: totals, target: target, hide: hide),
                    if (why == TargetHidden.loseRefused)
                      const Padding(padding: EdgeInsets.only(top: 4), child: Dim(updateGoalWords, size: 12, key: Key('updateGoalNote')))
                    else if (target == null && !hide)
                      const Padding(padding: EdgeInsets.only(top: 4), child: Dim('No target for this day.', size: 12)),
                    // a day not fully logged: the estimate of what you burn leaves it out
                    if (partlySwitch && d.entries.isNotEmpty)
                      SwitchListTile(
                        key: const Key('dayPartly'),
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Partly logged'),
                        subtitle: const Dim('Not everything eaten is here. The estimate leaves this day out.', size: 12),
                        value: dayPartly(day, d.entries),
                        onChanged: (v) => setDayPartly(s, day, v),
                      ),
                  ]),
                ),
              ),
              for (final sl in mealSlots) _Slot(s: s, day: day, slot: sl, entries: [for (final e in d.entries) if (e.slot == sl) e], hide: hide, target: target),
              if (!hide) const Padding(padding: EdgeInsets.fromLTRB(16, 12, 16, 0), child: Dim(estimateFooter, size: 12)),
            ]);
          },
        ),
      );
}

class _Slot extends StatelessWidget {
  final AppState s;
  final String day, slot;
  final List<MealEntry> entries;
  final bool hide;
  final MealTarget? target; // for the protein-per-meal fill
  const _Slot({required this.s, required this.day, required this.slot, required this.entries, required this.hide, this.target});

  @override
  Widget build(BuildContext context) {
    final kcal = entries.fold(0.0, (a, e) => a + e.kcal);
    final protein = entries.fold(0.0, (a, e) => a + e.p);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const SizedBox(width: 8),
          Icon(slotIcon[slot], color: C.dim),
          const SizedBox(width: 8),
          Expanded(
            child: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text(slotLabel[slot]!, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 16)),
              if (!hide && entries.isNotEmpty) Text(kcalText(kcal), style: TextStyle(color: C.dim)),
              // protein per meal (spread over the day's meals helps more than one big one)
              if (!hide && entries.isNotEmpty) Text('${gramsText(protein)} protein', key: Key('slotProtein_$slot'), style: TextStyle(color: C.dim)),
              if (!hide && entries.isNotEmpty && target?.mealProtein != null) MealProteinFill(protein: protein, goal: target!.mealProtein!),
            ]),
          ),
          IconButton(
            key: Key('add_$slot'),
            tooltip: 'Add to ${slotLabel[slot]!.toLowerCase()}',
            icon: Icon(Icons.add_circle_outline, color: C.teal),
            onPressed: () => openAddFood(context, s, day: day, slot: slot),
          ),
          if (entries.isNotEmpty)
            PopupMenuButton<String>(
              tooltip: 'More for ${slotLabel[slot]!.toLowerCase()}',
              onSelected: (v) async {
                if (v == 'copy') {
                  final to = await pickDay(context, title: 'Copy ${slotLabel[slot]!.toLowerCase()} to which day?');
                  if (to != null && context.mounted) await copyWithUndo(context, s, day, to, slot: slot);
                } else if (v == 'save') {
                  await saveAsMeal(context, s, day, slot: slot);
                } else if (v == 'clear') {
                  final gone = <MealEntry>[];
                  for (final e in entries) {
                    gone.addAll(await s.repo.meals.delete(e.id!));
                  }
                  s.foodChanged();
                  if (context.mounted) {
                    undoSnack(context, 'Removed ${slotLabel[slot]!.toLowerCase()} (${gone.length} items)', () async {
                      await s.repo.meals.restoreMeals(gone);
                      s.foodChanged();
                    });
                  }
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'copy', child: Text('Copy this meal to…')),
                PopupMenuItem(value: 'save', child: Text('Save as a usual meal')),
                PopupMenuItem(value: 'clear', child: Text('Remove this meal')),
              ],
            ),
        ]),
        if (entries.isEmpty) const Padding(padding: EdgeInsets.fromLTRB(48, 0, 16, 4), child: Dim('Nothing yet', size: 13)),
        for (final e in entries)
          ListTile(
            key: Key('entry_${e.id}'),
            contentPadding: const EdgeInsets.fromLTRB(16, 0, 12, 0),
            title: Text(e.name),
            subtitle: Dim([if (amountText(e).isNotEmpty) amountText(e), sourceWords(e)].join(' · '), size: 13),
            trailing: hide ? const Icon(Icons.chevron_right) : Text(kcalText(e.kcal)),
            onTap: () => editEntry(context, s, e),
          ),
      ]),
    );
  }
}
