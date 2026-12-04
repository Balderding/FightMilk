import 'package:flutter/widgets.dart';

/// C14: what TalkBack says for the parts of the app it can't read by itself. A chart is a
/// picture to a screen reader, so each one gets a short spoken summary: how many points, the
/// first, the last, the highest and which way it went. Plain words, no symbols.

const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
const _days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

/// "3 March 2026"; the year is left out when it is [thisYear].
String spokenDate(DateTime d, {int? thisYear}) => '${d.day} ${_months[d.month - 1]}${d.year == thisYear ? '' : ' ${d.year}'}';

/// A number as it is spoken: whole numbers plain, others to one decimal.
String spokenNum(double v) {
  final r = (v * 10).round() / 10;
  return r == r.roundToDouble() ? '${r.round()}' : r.toStringAsFixed(1);
}

String _with(double v, String unit) => unit.isEmpty ? spokenNum(v) : '${spokenNum(v)} $unit';

/// A line chart over time: "Body weight chart, kg: 12 points from 3 January to 1 March.
/// First 80, last 78.5, highest 81 on 20 January. Down 1.5 since the first."
String seriesSummary(String what, List<(DateTime, double)> pts, String unit, {DateTime? now}) {
  final year = (now ?? DateTime.now()).year;
  final u = unit.isEmpty ? '' : ', $unit';
  if (pts.isEmpty) return '$what chart$u: nothing to show yet.';
  if (pts.length == 1) return '$what chart$u: one point, ${_with(pts.first.$2, unit)} on ${spokenDate(pts.first.$1, thisYear: year)}.';
  final sorted = [...pts]..sort((a, b) => a.$1.compareTo(b.$1));
  final first = sorted.first, last = sorted.last;
  var top = sorted.first;
  for (final p in sorted) {
    if (p.$2 > top.$2) top = p;
  }
  final d = last.$2 - first.$2;
  final way = d.abs() < 0.05 ? 'Level since the first.' : '${d > 0 ? 'Up' : 'Down'} ${spokenNum(d.abs())} since the first.';
  return '$what chart$u: ${sorted.length} points from ${spokenDate(first.$1, thisYear: year)} to ${spokenDate(last.$1, thisYear: year)}. '
      'First ${spokenNum(first.$2)}, last ${spokenNum(last.$2)}, highest ${spokenNum(top.$2)} on ${spokenDate(top.$1, thisYear: year)}. $way';
}

/// The workouts-per-week bars: the weeks, the average, the best week and this week against the goal.
String weeksSummary(List<(DateTime week, int workouts, int avgMinutes)> pw, int goal) {
  if (pw.isEmpty) return 'Workouts per week chart: no weeks yet.';
  final avg = pw.fold<int>(0, (a, x) => a + x.$2) / pw.length;
  var best = pw.first;
  for (final x in pw) {
    if (x.$2 > best.$2) best = x;
  }
  final hit = pw.where((x) => x.$2 >= goal).length;
  return 'Workouts per week chart, last ${pw.length} weeks: about ${spokenNum(avg)} a week, most ${best.$2} in the week of ${spokenDate(best.$1)}. '
      'This week ${pw.last.$2} of your $goal. Your goal was reached in $hit of the ${pw.length} weeks.';
}

/// The weekday-by-hour grid: the busiest days and the usual hour.
String whenSummary(List<List<int>> g) {
  final perDay = [for (final row in g) row.fold<int>(0, (a, b) => a + b)];
  final total = perDay.fold<int>(0, (a, b) => a + b);
  if (total == 0) return 'When you train chart: no workouts yet.';
  final perHour = List<int>.filled(24, 0);
  for (final row in g) {
    for (var h = 0; h < 24 && h < row.length; h++) {
      perHour[h] += row[h];
    }
  }
  var hour = 0;
  for (var h = 1; h < 24; h++) {
    if (perHour[h] > perHour[hour]) hour = h;
  }
  final order = [for (var d = 0; d < 7; d++) d]..sort((a, b) => perDay[b].compareTo(perDay[a]));
  final days = [for (final d in order.take(3)) if (perDay[d] > 0) '${_days[d]} ${perDay[d]}'];
  return 'When you train chart: most often around ${hour.toString().padLeft(2, '0')}:00. Busiest days: ${days.join(', ')}.';
}

/// The year heatmap: training days in the year and the busiest month.
String yearSummary(int year, Map<DateTime, double> vol) {
  final days = vol.keys.where((d) => d.year == year).toList();
  if (days.isEmpty) return 'Year chart for $year: no training days.';
  final perMonth = List<int>.filled(12, 0);
  for (final d in days) {
    perMonth[d.month - 1]++;
  }
  var m = 0;
  for (var i = 1; i < 12; i++) {
    if (perMonth[i] > perMonth[m]) m = i;
  }
  return 'Year chart for $year: ${days.length} training day${days.length == 1 ? '' : 's'}; the busiest month was ${_months[m]} with ${perMonth[m]}.';
}

/// A running total that only grows: where it started, where it is now.
String runningSummary(List<(DateTime, double)> run, String unit) {
  if (run.isEmpty) return 'Running total chart: nothing lifted yet.';
  return 'Running total lifted chart: ${_with(run.last.$2, unit)} in all, from ${spokenDate(run.first.$1)} to ${spokenDate(run.last.$1)}.';
}

/// The balance chart: each muscle's average sets a week against the top of its range.
String balanceSummary(List<(String muscle, double sets, int lo, int hi)> m) {
  if (m.isEmpty) return 'Balance chart: nothing yet.';
  String word(double v, int lo, int hi) => v + 0.01 < lo ? 'under its range' : (v <= hi + 0.01 ? 'in range' : 'over its range');
  return 'Balance chart, average sets a week: ${[for (final x in m) '${x.$1} ${spokenNum(x.$2)}, ${word(x.$2, x.$3, x.$4)}'].join('; ')}.';
}

/// One muscle's sets week by week, oldest first, against its good range.
String weekSetsSummary(String muscle, List<double> v, int lo, int hi) =>
    '$muscle sets each week, oldest first: ${v.map(spokenNum).join(', ')}. Good range $lo to $hi.';

/// A chart for TalkBack: read as one item, [summary], instead of a silent picture.
class ChartLabel extends StatelessWidget {
  final String summary;
  final Widget child;
  const ChartLabel(this.summary, {super.key, required this.child});
  @override
  Widget build(BuildContext context) => Semantics(container: true, image: true, label: summary, excludeSemantics: true, child: child);
}
