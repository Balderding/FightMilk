import 'package:flutter/material.dart';

import '../../ui/app_state.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../entry.dart';
import 'meal_add_screen.dart';
import 'meal_gauge.dart';
import 'meal_plan_screen.dart';
import 'meal_setup_screen.dart';
import 'meal_ui.dart';

/// The Meal Plan on Today. With the Meal Plan on: "Food today", kcal and P/C/F against today's
/// target, + to add (one tap), tap the card for the Meal Plan. With it off: the one "New: Meal
/// Plan, turn on?" card for an install that already has workouts; a new install never sees it
/// (it finds the Meal Plan in Settings).
class FoodTodayCard extends StatelessWidget {
  final AppState? s;
  const FoodTodayCard({super.key, this.s});

  @override
  Widget build(BuildContext context) {
    final a = appFor(s);
    return ListenableBuilder(
      listenable: a,
      builder: (c, _) {
        if (a.settings.mealsOn) return _FoodCard(s: a);
        // under 13 the Meal Plan is not offered
        if (!a.settings.mealsOffered && !mealTooYoung(a)) return _OfferCard(s: a);
        return const SizedBox.shrink();
      },
    );
  }
}

class _Today {
  final DayTotals totals;
  final MealTarget? stored; // today's target as stored
  const _Today(this.totals, this.stored);
}

class _FoodCard extends StatelessWidget {
  final AppState s;
  const _FoodCard({required this.s});

  @override
  Widget build(BuildContext context) {
    final today = todayKey();
    return CachedFuture<_Today>(
      cacheKey: '$today|${s.foodVersion}',
      load: () async => _Today(await s.repo.meals.dayTotals(today), await s.repo.meals.targetOn(today)),
      builder: (c, snap) {
        final d = snap.data;
        // the stored target through today's safety rules (none for under-18s, nor a refused lose)
        final why = targetHiddenWhy(s, d?.stored);
        final target = why == null ? d?.stored : null;
        return Card(
          key: const Key('foodTodayCard'),
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => Navigator.push(c, MaterialPageRoute(builder: (_) => MealPlanScreen(s: s))),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 6, 12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Icon(Icons.restaurant_outlined, color: C.teal),
                  const SizedBox(width: 10),
                  const Expanded(child: Text('Food today', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16))),
                  IconButton(
                    key: const Key('foodTodayAdd'),
                    tooltip: 'Add food',
                    icon: Icon(Icons.add_circle, color: C.teal, size: 30),
                    onPressed: () => openAddFood(c, s, day: today),
                  ),
                ]),
                Padding(
                  padding: const EdgeInsets.only(right: 10),
                  child: d == null
                      ? const SizedBox(height: 24)
                      : TotalsBlock(totals: d.totals, target: target, hide: s.settings.mealHide, macros: !s.settings.simple),
                ),
                if (why == TargetHidden.loseRefused) const Padding(padding: EdgeInsets.only(top: 4, right: 10), child: Dim(updateGoalWords, size: 12, key: Key('updateGoalNote'))),
              ]),
            ),
          ),
        );
      },
    );
  }
}

/// "New: Meal Plan, turn on?": once, for an install that already has finished workouts. On a
/// fresh install (no workout yet) it marks itself answered without showing, so new installs stay
/// off with no card.
class _OfferCard extends StatelessWidget {
  final AppState s;
  const _OfferCard({required this.s});

  Future<bool> _existing() async {
    final r = await s.repo.db.rawQuery('SELECT 1 FROM session WHERE finished IS NOT NULL LIMIT 1');
    if (r.isNotEmpty) return true;
    // a new install: never offer (the person finds it in Settings)
    if (!s.settings.mealsOffered && !s.settings.mealsOn) await s.saveSettings(s.settings.copyWith(mealsOffered: true));
    return false;
  }

  @override
  Widget build(BuildContext context) => CachedFuture<bool>(
        cacheKey: 'offer',
        load: _existing,
        builder: (c, snap) {
          if (snap.data != true) return const SizedBox.shrink();
          return Card(
            key: const Key('mealOfferCard'),
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Icon(Icons.restaurant_outlined, color: C.gold),
                  const SizedBox(width: 10),
                  const Expanded(child: Text('New: Meal Plan. Turn it on?', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16))),
                ]),
                const SizedBox(height: 4),
                const Dim('Log what you eat by photo, search or typing; see calories and protein against a target for gaining, keeping or losing weight. Everything stays on your phone. Off until you turn it on.', size: 13),
                const SizedBox(height: 8),
                Wrap(spacing: 10, runSpacing: 6, alignment: WrapAlignment.end, children: [
                  TextButton(
                    key: const Key('mealOfferNo'),
                    onPressed: () async {
                      await s.saveSettings(s.settings.copyWith(mealsOffered: true));
                      if (c.mounted) toast(c, 'You can turn it on any time in Settings, Meal Plan.');
                    },
                    child: const Text('No thanks'),
                  ),
                  FilledButton(
                    key: const Key('mealOfferYes'),
                    onPressed: () async {
                      final nav = Navigator.of(c);
                      await s.saveSettings(s.settings.copyWith(mealsOn: true, mealsOffered: true));
                      await nav.push(MaterialPageRoute(builder: (_) => MealSetupScreen(s: s)));
                    },
                    child: const Text('Turn it on'),
                  ),
                ]),
              ]),
            ),
          );
        },
      );
}
