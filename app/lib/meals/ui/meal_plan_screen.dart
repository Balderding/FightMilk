import 'package:flutter/material.dart';

import '../../ui/app_state.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../entry.dart';
import '../nutrition.dart';
import 'history/food_charts.dart';
import 'meal_add_screen.dart';
import 'meal_day_screen.dart';
import 'meal_gauge.dart';
import 'meal_photo_screen.dart';
import 'meal_setup_screen.dart';
import 'meal_ui.dart';

/// The Meal Plan home: how the plan is going in plain words, today's totals against the target,
/// today's meals by slot, and + to add (one tap to each way of adding).
class MealPlanScreen extends StatelessWidget {
  final AppState? s;
  const MealPlanScreen({super.key, this.s});

  @override
  Widget build(BuildContext context) {
    final a = appFor(s);
    final today = todayKey();
    return Scaffold(
      appBar: AppBar(
        title: const Text('Meal Plan'),
        actions: [
          IconButton(
            key: const Key('planCharts'),
            tooltip: 'Food charts',
            icon: const Icon(Icons.bar_chart),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => FoodChartsScreen(s: a))),
          ),
          IconButton(
            tooltip: 'Another day',
            icon: const Icon(Icons.calendar_month),
            onPressed: () async {
              final now = DateTime.now();
              final d = await showDatePicker(context: context, firstDate: DateTime(1990), lastDate: DateTime(now.year + 1, now.month, now.day), initialDate: now);
              if (d != null && context.mounted) await Navigator.push(context, MaterialPageRoute(builder: (_) => MealDayScreen(s: a, day: dayKey(d))));
            },
          ),
          IconButton(
            key: const Key('planSetup'),
            tooltip: 'Goal and targets',
            icon: const Icon(Icons.tune),
            onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => MealSetupScreen(s: a))),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('planAdd'),
        onPressed: () => openAddFood(context, a, day: today),
        icon: const Icon(Icons.add),
        label: const Text('Add food'),
      ),
      body: SafeArea(child: MealDayView(s: a, day: today, header: [GaugeCard(s: a), SayItCard(s: a)])),
    );
  }
}

/// The gain/lose gauge in plain words: the goal, how the last weeks sit against it, and a new
/// target to take with one tap when the estimate has moved. Never a judgement, never red.
class GaugeCard extends StatelessWidget {
  final AppState s;
  const GaugeCard({super.key, required this.s});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: s,
        builder: (c, _) => CachedFuture<MealPlanState>(
          cacheKey: '${s.foodVersion}|${s.historyVersion}|${s.settings.mealGoal}|${s.settings.mealRate}|${s.settings.mealActivity}|${s.settings.mealHide}|${s.profile.hashCode}',
          load: () => loadPlanState(s),
          builder: (c, snap) {
            final st = snap.data;
            if (st == null) return const SizedBox.shrink();
            final hide = s.settings.mealHide;
            final t = st.targets;
            final lines = <Widget>[];
            void setup(String label) => lines.add(Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(key: const Key('gaugeSetup'), onPressed: () => Navigator.push(c, MaterialPageRoute(builder: (_) => MealSetupScreen(s: s))), child: Text(label)),
                ));
            switch (t.status) {
              case TargetStatus.tooYoung:
              case TargetStatus.under18:
                lines.add(Dim(t.notes.join('\n'), size: 14));
              case TargetStatus.needMore:
                lines.add(Dim('For targets the app needs your ${t.missing.join(', ')}. Asked once; stays on your phone.', size: 14));
                setup('Add them');
              case TargetStatus.ok:
                if (st.current == null && st.hidden == TargetHidden.loseRefused) {
                  lines.add(const Dim('Losing weight is not offered for you now, so today has no target.', size: 14));
                  setup('Update my goal');
                } else if (st.current == null) {
                  lines.add(const Dim('No target set yet. Your goal and targets take a minute.', size: 14));
                  setup('Set my goal');
                } else if (st.track.words.isNotEmpty) {
                  lines.add(Text(st.track.words, key: const Key('gaugeWords')));
                }
                if (t.careful) lines.add(Dim(t.notes.join('\n'), size: 13));
                final sug = st.track.suggestedKcal;
                if (sug != null && st.current != null) {
                  lines.add(Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      key: const Key('gaugeUseNew'),
                      onPressed: () async {
                        final row = await s.repo.meals.setTarget(targetRow(t, todayKey(), more: carriedOf(st.current)));
                        s.foodChanged();
                        if (c.mounted) {
                          undoSnack(c, 'New target from today', () async {
                            await s.repo.meals.undoTarget(row.id!);
                            s.foodChanged();
                          });
                        }
                      },
                      child: Text(hide ? 'Use the new target' : 'Use ${fmtKcal(sug)} kcal from today'),
                    ),
                  ));
                }
            }
            return Card(
              key: const Key('gaugeCard'),
              margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    Icon(Icons.speed, color: C.teal),
                    const SizedBox(width: 8),
                    Expanded(child: Text(st.goalWords(hide: hide), style: const TextStyle(fontWeight: FontWeight.w700))),
                  ]),
                  const SizedBox(height: 4),
                  ...lines,
                ]),
              ),
            );
          },
        ),
      );
}

/// The Meal Plan on the tablet rail (below the five tabs) while it is on: one tap to the home.
class MealRailItem extends StatelessWidget {
  final AppState? s;
  const MealRailItem({super.key, this.s});

  @override
  Widget build(BuildContext context) {
    final a = appFor(s);
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        IconButton(
          key: const Key('railMealPlan'),
          tooltip: 'Meal Plan',
          icon: const Icon(Icons.restaurant_outlined),
          onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => MealPlanScreen(s: a))),
        ),
        ExcludeSemantics(child: Text('Meals', style: TextStyle(color: C.dim, fontSize: 12))),
      ]),
    );
  }
}

/// The Meals tab in the bottom bar: the Meal Plan home while it is on; while it is off, one card
/// that says what it is and turns it on (then the goal setup opens, as from the offer card).
class MealsTab extends StatelessWidget {
  final AppState? s;
  const MealsTab({super.key, this.s});

  @override
  Widget build(BuildContext context) {
    final a = appFor(s);
    if (a.settings.mealsOn) return MealPlanScreen(s: a);
    return Scaffold(
      appBar: AppBar(title: const Text('Meals')),
      body: SafeArea(
        child: ListView(padding: const EdgeInsets.all(16), children: [
          Card(
            key: const Key('mealsTabOff'),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                Row(children: [
                  Icon(Icons.restaurant_outlined, color: C.gold),
                  const SizedBox(width: 10),
                  const Expanded(child: Text('Meal Plan is off', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 16))),
                ]),
                const SizedBox(height: 4),
                const Dim('Log what you eat by photo, by saying it in your own words, by search or by typing; see calories and protein against a target for gaining, keeping or losing weight. Your food diary stays on your phone.', size: 13),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    key: const Key('mealsTabTurnOn'),
                    onPressed: () async {
                      final nav = Navigator.of(context);
                      await a.saveSettings(a.settings.copyWith(mealsOn: true, mealsOffered: true));
                      await nav.push(MaterialPageRoute(builder: (_) => MealSetupScreen(s: a)));
                    },
                    child: const Text('Turn it on'),
                  ),
                ),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}

/// "What did I eat?" on the Meal Plan home: say the meal in your own words; the next screen shows
/// exactly what is sent and the AI works out calories, protein, carbs and fat for each item.
class SayItCard extends StatefulWidget {
  final AppState s;
  const SayItCard({super.key, required this.s});
  @override
  State<SayItCard> createState() => _SayItCardState();
}

class _SayItCardState extends State<SayItCard> {
  final said = TextEditingController();

  @override
  void dispose() {
    said.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    final text = said.text.trim();
    await openMealWords(context, widget.s, day: todayKey(), slot: slotNow(), said: text);
    if (mounted) said.clear();
  }

  @override
  Widget build(BuildContext context) => Card(
        key: const Key('sayItCard'),
        margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextField(
              key: const Key('sayItText'),
              controller: said,
              enableIMEPersonalizedLearning: !keyboardHidden,
              minLines: 1,
              maxLines: 4,
              textCapitalization: TextCapitalization.sentences,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _go(),
              decoration: const InputDecoration(
                labelText: 'What did I eat?',
                hintText: 'e.g. two eggs, toast with butter, a latte',
                prefixIcon: Icon(Icons.chat_outlined),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 6, alignment: WrapAlignment.end, children: [
              OutlinedButton.icon(
                key: const Key('sayItPhoto'),
                icon: const Icon(Icons.photo_camera_outlined),
                label: const Text('Photo'),
                onPressed: () => openMealPhoto(context, widget.s, day: todayKey(), slot: slotNow(), camera: true),
              ),
              FilledButton.icon(
                key: const Key('sayItGo'),
                icon: const Icon(Icons.auto_awesome),
                label: const Text('Work it out'),
                onPressed: _go,
              ),
            ]),
          ]),
        ),
      );
}
