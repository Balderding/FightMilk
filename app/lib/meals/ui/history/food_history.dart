import 'package:flutter/material.dart';

import '../../../data/export.dart' show ExportKind;
import '../../../ui/a11y.dart' show spokenDate;
import '../../../ui/app_state.dart';
import '../../../ui/export_screen.dart';
import '../../../ui/month_grid.dart';
import '../../../ui/theme.dart';
import '../../../ui/widgets.dart';
import '../../entry.dart';
import '../meal_day_screen.dart';
import '../meal_gauge.dart' show effectiveBook;
import 'food_charts.dart';
import 'food_stats.dart';

/// History → Food (M2-history): every logged day, newest first, with the week / month averages,
/// the quiet streak line, the food calendar, the charts and the two CSV exports. Read once per
/// food change ([AppState.foodVersion]); logging food never reloads the workout History.

/// Everything the food History shows: the day totals of the whole diary (one GROUP BY over the
/// day index: ten years are ~3,650 rows) and the targets over time.
class FoodHistoryData {
  final Map<String, DayTotals> days; // logged days only
  final TargetBook book;
  const FoodHistoryData(this.days, this.book);
}

Future<FoodHistoryData> loadFoodHistory(AppState s) async {
  final m = s.repo.meals;
  final span = await m.span();
  final book = effectiveBook(s, await m.targetBook()); // today's safety rules on stored targets
  if (span == null) return FoodHistoryData(const {}, book);
  return FoodHistoryData(await m.totals(span.$1, span.$2), book);
}

/// Today's day key (local).
String foodToday() => dayKey(DateTime.now());

/// The "Workouts | Food" switch at the top of History (shown only when Meal Plan is on).
class HistoryKindSwitch extends StatelessWidget {
  final bool food;
  final ValueChanged<bool> onChanged;
  const HistoryKindSwitch({super.key, required this.food, required this.onChanged});

  @override
  Widget build(BuildContext context) => SegmentedButton<bool>(
        key: const Key('historyKind'),
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: false, label: Text('Workouts')),
          ButtonSegment(value: true, label: Text('Food')),
        ],
        selected: {food},
        onSelectionChanged: (v) => onChanged(v.first),
      );
}

Future<void> openFoodDay(BuildContext context, String day, AppState s) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => MealDayScreen(s: s, day: day)));

/// The CSV buttons: open the Export screen on one of the food kinds (which then shows them).
class FoodExportButton extends StatelessWidget {
  final AppState s;
  const FoodExportButton({super.key, required this.s});

  @override
  Widget build(BuildContext context) => PopupMenuButton<ExportKind>(
        key: const Key('foodExport'),
        tooltip: 'Export food as CSV',
        onSelected: (k) => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => ExportScreen(s: s, kind: k))),
        itemBuilder: (c) => const [
          PopupMenuItem(value: ExportKind.foodCsv, child: Text('Every entry (CSV)')),
          PopupMenuItem(value: ExportKind.foodDaysCsv, child: Text('Day totals and targets (CSV)')),
        ],
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 8, vertical: 12),
          child: Row(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.file_download_outlined, size: 18), SizedBox(width: 6), Text('CSV')]),
        ),
      );
}

/// "Food history" from the Meal Plan home's app bar: the same list as History → Food, as a page.
class FoodHistoryScreen extends StatelessWidget {
  final AppState s;
  const FoodHistoryScreen({super.key, required this.s});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Food history')),
        body: SafeArea(child: ListenableBuilder(listenable: s, builder: (c, _) => FoodHistoryView(s: s))),
      );
}

/// The cache key of the food History reads: a food change, and the profile (today's safety rules
/// on stored targets read it, [effectiveBook]).
String foodHistoryKey(AppState s, [String more = '']) => '${s.foodVersion}|${s.profile.hashCode}|$more';

class FoodHistoryView extends StatelessWidget {
  final AppState s;
  const FoodHistoryView({super.key, required this.s});

  @override
  Widget build(BuildContext context) => CachedFuture<FoodHistoryData>(
        cacheKey: foodHistoryKey(s),
        load: () => loadFoodHistory(s),
        builder: (c, snap) {
          if (snap.hasError) return LoadFailed(error: snap.error, stack: snap.stackTrace, what: 'your food diary');
          final d = snap.data;
          if (d == null) return const Center(child: CircularProgressIndicator());
          return _list(context, d);
        },
      );

  Widget _list(BuildContext context, FoodHistoryData d) {
    final hide = s.settings.mealHide;
    final today = foodToday();
    final year = DateTime.now().year;
    final keys = d.days.keys.toList()..sort((a, b) => b.compareTo(a)); // newest first
    final perMonth = <String, List<DayTotals>>{};
    for (final k in keys) {
      (perMonth[k.substring(0, 7)] ??= []).add(d.days[k]!);
    }
    final rows = <Object>[]; // a String month header or a DayTotals
    String? month;
    for (final k in keys) {
      final m = k.substring(0, 7);
      if (m != month) {
        month = m;
        rows.add(foodMonthHeader(int.parse(m.substring(0, 4)), int.parse(m.substring(5, 7)), perMonth[m]!, hide: hide));
      }
      rows.add(d.days[k]!);
    }
    final streak = s.settings.mealStreak ? streakLine(d.days.keys.toSet(), today) : null;
    final top = <Widget>[
      Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 4, children: [
        TextButton.icon(key: const Key('foodCalendar'), onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => FoodCalendarScreen(s: s))), icon: const Icon(Icons.calendar_month_outlined, size: 18), label: const Text('Calendar')),
        TextButton.icon(key: const Key('foodCharts'), onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => FoodChartsScreen(s: s))), icon: const Icon(Icons.show_chart, size: 18), label: const Text('Charts')),
        FoodExportButton(s: s),
      ]),
      if (keys.isEmpty) const Padding(padding: EdgeInsets.all(20), child: Center(child: Dim('Nothing logged yet. The days you log food show up here.', size: 15))),
      if (keys.isNotEmpty) FoodAveragesCard(s: s, data: d),
      if (streak != null) Padding(padding: const EdgeInsets.fromLTRB(4, 0, 4, 4), child: Dim(streak, size: 12)),
    ];
    return ListView.builder(
      primary: false, // beside the workout list in History (both stay built)
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
      itemCount: top.length + rows.length,
      itemBuilder: (c, i) {
        if (i < top.length) return top[i];
        final r = rows[i - top.length];
        if (r is String) return Padding(padding: const EdgeInsets.fromLTRB(4, 12, 4, 4), child: Text(r, style: TextStyle(color: C.teal, fontWeight: FontWeight.w600)));
        final t = r as DayTotals;
        final target = d.book.on(t.day);
        return Card(
          child: ListTile(
            key: ValueKey('foodDay-${t.day}'),
            title: Text(t.day == today ? 'Today' : foodDayTitle(t.day, thisYear: year), style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Dim(foodDayLine(t, target, hide: hide)),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => openFoodDay(c, t.day, s),
          ),
        );
      },
    );
  }
}

/// Week / month averages: over the LOGGED days only, each day against its own target, with how
/// many days that is. Arrows step back; computed from the totals already loaded (no new read).
class FoodAveragesCard extends StatefulWidget {
  final AppState s;
  final FoodHistoryData data;
  const FoodAveragesCard({super.key, required this.s, required this.data});
  @override
  State<FoodAveragesCard> createState() => _FoodAveragesCardState();
}

class _FoodAveragesCardState extends State<FoodAveragesCard> {
  bool month = false;
  int back = 0;

  @override
  Widget build(BuildContext context) {
    final s = widget.s, d = widget.data;
    final today = foodToday();
    final (from, to) = month ? monthOfDay(today, back: back) : weekOfDay(today, back: back);
    final inRange = [for (final e in d.days.entries) if (e.key.compareTo(from) >= 0 && e.key.compareTo(to) <= 0 && e.key.compareTo(today) <= 0) e.value]; // meals planned ahead are not eaten yet
    final avg = MealAverage.of(inRange, d.book);
    final total = daysSoFar(from, to, '9999-12-31');
    final soFar = today.compareTo(to) < 0;
    final n = soFar ? daysSoFar(from, to, today) : total;
    final title = back == 0 ? (month ? 'This month' : 'This week') : (back == 1 ? (month ? 'Last month' : 'Last week') : (month ? foodMonthTitle(parseDay(from)!.year, parseDay(from)!.month) : 'Week of ${foodDayTitle(from)}'));
    final lines = averageLines(avg, daysInRange: n, soFar: soFar, hide: s.settings.mealHide, simple: s.settings.simple);
    return Card(
      key: const Key('foodAverages'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 4, children: [
            SegmentedButton<bool>(
              key: const Key('avgKind'),
              showSelectedIcon: false,
              segments: const [ButtonSegment(value: false, label: Text('Week')), ButtonSegment(value: true, label: Text('Month'))],
              selected: {month},
              onSelectionChanged: (v) => setState(() {
                month = v.first;
                back = 0;
              }),
            ),
            IconButton(key: const Key('avgBack'), tooltip: month ? 'Month before' : 'Week before', onPressed: () => setState(() => back++), icon: const Icon(Icons.chevron_left)),
            IconButton(key: const Key('avgNext'), tooltip: month ? 'Month after' : 'Week after', onPressed: back == 0 ? null : () => setState(() => back--), icon: const Icon(Icons.chevron_right)),
          ]),
          const SizedBox(height: 4),
          Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
          for (final (i, l) in lines.indexed) i == 0 && avg.days > 0 && !s.settings.mealHide ? Text(l) : Dim(l, size: 12.5),
          if (avg.days > 0 && !s.settings.mealHide) const Dim('Averages count only the days you logged.', size: 12),
        ]),
      ),
    );
  }
}

/// History → Food → Calendar: the workout calendar's month, filled on the days food was logged.
class FoodCalendarScreen extends StatefulWidget {
  final AppState s;
  const FoodCalendarScreen({super.key, required this.s});
  @override
  State<FoodCalendarScreen> createState() => _FoodCalendarScreenState();
}

class _FoodCalendarScreenState extends State<FoodCalendarScreen> {
  DateTime month = DateTime(DateTime.now().year, DateTime.now().month);

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    final from = dayKey(month), to = dayKey(DateTime(month.year, month.month + 1, 0));
    return Scaffold(
      appBar: AppBar(title: const Text('Food calendar')),
      body: CachedFuture<(Map<String, DayTotals>, TargetBook)>(
        cacheKey: foodHistoryKey(s, from),
        load: () async => (await s.repo.meals.totals(from, to), effectiveBook(s, await s.repo.meals.targetBook())),
        builder: (c, snap) {
          if (snap.hasError) return LoadFailed(error: snap.error, stack: snap.stackTrace, what: 'your food diary');
          final d = snap.data;
          if (d == null) return const Center(child: CircularProgressIndicator());
          final (totals, book) = d;
          final hide = s.settings.mealHide;
          final now = DateTime.now();
          final today = DateTime(now.year, now.month, now.day);
          return ListView(padding: const EdgeInsets.all(12), children: [
            MonthHeader(month: month, onMonth: (m) => setState(() => month = m)),
            MonthGrid(
              month: month,
              cell: (day) {
                final k = dayKey(day);
                final t = totals[k];
                final logged = t != null && t.entries > 0;
                final mark = logged && !hide ? dayMark(t!, book.on(k)) : DayMark.none;
                final above = mark == DayMark.above;
                return CalCell(
                  key: ValueKey('foodCal-$k'),
                  label: '${spokenDate(day)}${foodDaySpoken(t, book.on(k), hide: hide)}${day == today ? ', today' : ''}',
                  // any day up to today opens its page (to look, or to add to a past day)
                  onTap: logged || !day.isAfter(today) ? () => openFoodDay(context, k, s) : null,
                  // above its target: lighter with a blue ring, and the words say it (never red)
                  fill: logged ? C.teal.withValues(alpha: above ? 0.35 : 0.85) : null,
                  border: above ? C.sky : (day == today ? C.dim : null),
                  borderWidth: above ? 2 : 1,
                  textColor: logged && !above ? C.onTeal : C.text,
                  bold: logged,
                );
              },
            ),
            Dim(hide ? 'Filled: food logged that day. Tap a day to open it.' : 'Filled: food logged that day. Lighter with a blue ring: above that day\'s target. Tap a day to open it.', size: 12),
            const SizedBox(height: 8),
            Dim(foodMonthHeader(month.year, month.month, totals.values, hide: hide), size: 13),
          ]);
        },
      ),
    );
  }
}
