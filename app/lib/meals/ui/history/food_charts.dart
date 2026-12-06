import 'package:flutter/material.dart';

import '../../../domain/stats.dart' show Pt;
import '../../../domain/units.dart';
import '../../../ui/a11y.dart';
import '../../../ui/app_state.dart';
import '../../../ui/lift_chart.dart' show ChartPainter;
import '../../../ui/widgets.dart';
import '../../entry.dart';
import '../../nutrition.dart' show WeighIn, trendWeights;
import '../meal_gauge.dart' show effectiveBook;
import 'food_stats.dart';

/// Food and body-weight charts (M2-history): on Progress when Meal Plan is on, and from
/// History → Food → Charts. Calories, protein, carbs or fat per logged day with the 7-day average
/// and the target line; body weight with its smoothed trend. One series per chart, the lift
/// chart's painter, a spoken summary for TalkBack. No projections.

/// What a food chart can show.
const foodChartKinds = {'kcal': 'Calories', 'protein': 'Protein', 'carbs': 'Carbs', 'fat': 'Fat', 'body': 'Body weight'};

/// The ranges, in days (0 = everything logged).
const foodChartRanges = {30: '1 month', 91: '3 months', 365: '1 year', 0: 'All'};

/// The chart data of one range: the day totals, the targets and the weigh-ins.
class FoodChartData {
  final Map<String, DayTotals> days;
  final TargetBook book;
  final List<(DateTime, double)> body; // kg, oldest first, everything (the trend needs the past)
  final String from, to;
  const FoodChartData(this.days, this.book, this.body, this.from, this.to);
}

Future<FoodChartData> loadFoodCharts(AppState s, int rangeDays) async {
  final m = s.repo.meals;
  final to = dayKey(DateTime.now());
  var from = rangeDays == 0 ? ((await m.span())?.$1 ?? to) : addDays(to, -(rangeDays - 1));
  if (from.compareTo(to) > 0) from = to;
  final body = [...await s.bodySeries()]..sort((a, b) => a.$1.compareTo(b.$1));
  return FoodChartData(await m.totals(from, to), effectiveBook(s, await m.targetBook()), body, from, to);
}

class FoodChartsCard extends StatefulWidget {
  final AppState s;
  const FoodChartsCard({super.key, required this.s});
  @override
  State<FoodChartsCard> createState() => _FoodChartsCardState();
}

class _FoodChartsCardState extends State<FoodChartsCard> {
  String kind = 'kcal';
  int range = 30;

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    final hide = s.settings.mealHide;
    // Simple mode: calories only; hidden numbers: no food numbers, body weight stays
    final kinds = [
      for (final k in foodChartKinds.keys)
        if (k == 'body' || (!hide && (!s.settings.simple || k == 'kcal'))) k
    ];
    final cur = kinds.contains(kind) ? kind : kinds.first;
    return Card(
      key: const Key('foodChartsCard'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('Food and body weight', style: TextStyle(fontWeight: FontWeight.w700)),
          if (hide) const Dim('Food numbers are hidden. Turn "hide numbers" off in Settings to see them.', size: 12),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final k in kinds) ChoiceChip(key: ValueKey('foodChart-$k'), label: Text(foodChartKinds[k]!), selected: k == cur, showCheckmark: false, onSelected: (_) => setState(() => kind = k)),
          ]),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final r in foodChartRanges.entries) ChoiceChip(key: ValueKey('foodRange-${r.key}'), label: Text(r.value), selected: r.key == range, showCheckmark: false, onSelected: (_) => setState(() => range = r.key)),
          ]),
          const SizedBox(height: 8),
          CachedFuture<FoodChartData>(
            cacheKey: '${s.foodVersion}|${s.historyVersion}|$range',
            load: () => loadFoodCharts(s, range),
            builder: (c, snap) {
              if (snap.hasError) return LoadFailed(error: snap.error, stack: snap.stackTrace, what: 'your food charts');
              final d = snap.data;
              if (d == null) return const SizedBox(height: 180, child: Center(child: CircularProgressIndicator()));
              return cur == 'body' ? _body(context, d) : _food(context, d, cur);
            },
          ),
        ]),
      ),
    );
  }

  Widget _food(BuildContext context, FoodChartData d, String what) {
    final s = widget.s;
    final weekly = d.days.length > 400; // years of days: one point a week
    final pts = foodPoints(d.days.values, what, weekly: weekly);
    if (pts.length < 2) return const Dim('Log food on two days or more to see a chart here.', size: 12.5);
    final t = d.book.on(d.to);
    final tv = switch (what) { 'protein' => t?.protein, 'carbs' => t?.carbs, 'fat' => t?.fat, _ => t?.kcal };
    final unit = what == 'kcal' ? 'kcal' : 'g';
    final from = parseDay(d.from)!;
    final body = [for (final b in d.body) if (!b.$1.isBefore(from)) Pt(b.$1, b.$2, '')];
    final name = '${foodChartKinds[what]}${weekly ? ' per week (average of logged days)' : ' per logged day'}';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(
        height: 180,
        child: ChartLabel(
          seriesSummary(name, pts, unit),
          child: CustomPaint(
            size: Size.infinite,
            painter: ChartPainter(
              pts: [for (final p in pts) Pt(p.$1, p.$2, '')],
              avg: weekly ? null : rollingMean(pts),
              lines: tv == null ? const [] : [(tv, 'target')],
              body: what == 'kcal' && body.length > 1 ? body : const [],
              label: paintLabel(context),
              smooth: s.settings.chartSmooth,
              dots: s.settings.chartDots && pts.length <= 120,
            ),
          ),
        ),
      ),
      Dim(
          [
            weekly ? 'Each point: a week\'s average over the days you logged.' : 'Dots: logged days. Line: the 7-day average.',
            if (tv != null) 'Dashed: today\'s target.',
            if (what == 'kcal' && body.length > 1) 'Blue line at the bottom: body weight.',
          ].join(' '),
          size: 12),
    ]);
  }

  Widget _body(BuildContext context, FoodChartData d) {
    final s = widget.s;
    final bu = s.bodyUnit;
    final all = [for (final b in d.body) if (b.$2.isFinite && b.$2 > 0) b];
    final trend = trendWeights([for (final b in all) WeighIn(b.$1, b.$2)]);
    final from = range == 0 ? DateTime(1900) : parseDay(d.from)!; // All: every weigh-in
    final pts = <Pt>[], avg = <double>[];
    for (var i = 0; i < all.length && i < trend.length; i++) {
      if (all[i].$1.isBefore(from)) continue;
      pts.add(Pt(all[i].$1, toBody(all[i].$2, bu), ''));
      avg.add(toBody(trend[i].kg, bu));
    }
    if (pts.length < 2) return const Dim('Weigh in on two days or more to see your body weight here (Progress → Weigh in).', size: 12.5);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(
        height: 180,
        child: ChartLabel(
          seriesSummary('Body weight', [for (final p in pts) (p.at, p.v)], bodyLabel(bu)),
          child: CustomPaint(
            size: Size.infinite,
            painter: ChartPainter(pts: pts, avg: avg, label: paintLabel(context), smooth: s.settings.chartSmooth, dots: s.settings.chartDots),
          ),
        ),
      ),
      const Dim('Dots: weigh-ins. Line: the trend (day-to-day water swings smoothed out).', size: 12),
    ]);
  }
}

/// History → Food → Charts: the same card on its own page.
class FoodChartsScreen extends StatelessWidget {
  final AppState s;
  const FoodChartsScreen({super.key, required this.s});
  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Food charts')),
        body: ListenableBuilder(listenable: s, builder: (c, _) => ListView(padding: const EdgeInsets.all(12), children: [FoodChartsCard(s: s)])),
      );
}
