import '../../entry.dart';
import '../../nutrition.dart' show fmtKcal, roundKcal;

/// Food history words and sums (M2-history). Pure Dart: no Flutter, no database, so every rule
/// here is tested on its own. Plain words, no pressure: nothing says "missed", "broke" or "failed",
/// and a day above its target says "above target" (never a red colour, never a warning).

const _mon = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const _monthLong = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
const _wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// "Tue 1 Dec" (the year added when it is not [thisYear]).
String foodDayTitle(String day, {int? thisYear}) {
  final d = parseDay(day);
  if (d == null) return day;
  return '${_wd[d.weekday - 1]} ${d.day} ${_mon[d.month - 1]}${thisYear == null || d.year == thisYear ? '' : ' ${d.year}'}';
}

/// "December 2026".
String foodMonthTitle(int year, int month) => '${_monthLong[month - 1]} $year';

String _k(double v) => fmtKcal(roundKcal(v));
String _g(double v) => '${v.round()}';

/// How a logged day sits against its own target. [none]: no target that day (or numbers hidden).
enum DayMark { none, under, near, above }

/// Within 10 % of the kcal target counts as near it; more is above, less is under.
const nearPart = 0.10;

DayMark dayMark(DayTotals t, MealTarget? target) {
  if (t.entries == 0 || target == null || target.kcal <= 0) return DayMark.none;
  final r = t.kcal / target.kcal;
  if (r > 1 + nearPart) return DayMark.above;
  if (r < 1 - nearPart) return DayMark.under;
  return DayMark.near;
}

/// The History list row for one logged day: "2,240 of 2,300 kcal · protein 158 of 160 g".
/// [hide] (Settings → hide numbers): only how many things were logged.
String foodDayLine(DayTotals t, MealTarget? target, {bool hide = false}) {
  final n = '${t.entries} item${t.entries == 1 ? '' : 's'} logged';
  if (hide) return n;
  final kcal = target == null ? '${_k(t.kcal)} kcal' : '${_k(t.kcal)} of ${_k(target.kcal)} kcal';
  final p = target?.protein == null ? 'protein ${_g(t.p)} g' : 'protein ${_g(t.p)} of ${_g(target!.protein!)} g';
  final above = dayMark(t, target) == DayMark.above ? ' · above target' : '';
  return '$kcal · $p$above';
}

/// What TalkBack says for a calendar day of the food calendar.
String foodDaySpoken(DayTotals? t, MealTarget? target, {bool hide = false}) {
  if (t == null || t.entries == 0) return '';
  if (hide) return ', logged';
  final of = target == null ? '${_k(t.kcal)} calories' : '${_k(t.kcal)} of ${_k(target.kcal)} calories';
  final m = dayMark(t, target);
  return ', logged, $of${m == DayMark.above ? ', above target' : (m == DayMark.near ? ', near target' : '')}';
}

/// A month header of the History list: "December 2026 · 5 days logged · avg 2,180 kcal".
String foodMonthHeader(int year, int month, Iterable<DayTotals> days, {bool hide = false}) {
  final l = [for (final d in days) if (d.entries > 0) d];
  final n = '${l.length} day${l.length == 1 ? '' : 's'} logged';
  if (hide || l.isEmpty) return '${foodMonthTitle(year, month)} · $n';
  final avg = l.fold<double>(0, (a, d) => a + d.kcal) / l.length;
  return '${foodMonthTitle(year, month)} · $n · avg ${_k(avg)} kcal';
}

/// The first and last day key of the week (Monday to Sunday) [back] weeks before the one of [today].
(String, String) weekOfDay(String today, {int back = 0}) {
  final d = parseDay(today)!;
  final mon = DateTime(d.year, d.month, d.day - (d.weekday - 1) - 7 * back);
  return (dayKey(mon), dayKey(DateTime(mon.year, mon.month, mon.day + 6)));
}

/// The first and last day key of the month [back] months before the one of [today].
(String, String) monthOfDay(String today, {int back = 0}) {
  final d = parseDay(today)!;
  final first = DateTime(d.year, d.month - back);
  return (dayKey(first), dayKey(DateTime(first.year, first.month + 1, 0)));
}

/// How many days of [from]..[to] have passed by [today] (the whole range when it is over; 0 when
/// it has not started).
int daysSoFar(String from, String to, String today) {
  if (today.compareTo(from) < 0) return 0;
  final end = today.compareTo(to) < 0 ? today : to;
  final a = parseDay(from)!, b = parseDay(end)!;
  return DateTime.utc(b.year, b.month, b.day).difference(DateTime.utc(a.year, a.month, a.day)).inDays + 1;
}

/// The averages card's lines for one week or month: averages over LOGGED days only, each against
/// that day's own target, and how many days that is. Never divides by zero: a range with no
/// logged day says so.
List<String> averageLines(MealAverage a, {required int daysInRange, required bool soFar, bool hide = false, bool simple = false}) {
  final of = '${a.days} of $daysInRange day${daysInRange == 1 ? '' : 's'} logged${soFar ? ' so far' : ''}';
  if (a.days == 0) return ['Nothing logged${soFar ? ' yet' : ''} in these days.'];
  if (hide) return [of];
  String line(String what, double v, double? t, String unit) => t == null ? '$what ${unit == 'kcal' ? _k(v) : _g(v)} $unit' : '$what ${unit == 'kcal' ? _k(v) : _g(v)} of ${unit == 'kcal' ? _k(t) : _g(t)} $unit';
  return [
    line('Average', a.kcal, a.targetKcal, 'kcal'),
    line('Protein', a.p, a.targetP, 'g'),
    if (!simple) line('Carbs', a.c, a.targetC, 'g'),
    if (!simple) line('Fat', a.f, a.targetF, 'g'),
    of,
    if (a.targetDays > 0 && a.targetDays < a.days) 'Targets: from the ${a.targetDays} logged day${a.targetDays == 1 ? '' : 's'} that had one.',
  ];
}

/// The quiet streak line: "Logged 5 of the last 7 days". Null when nothing was logged in those
/// days (no "0 of 7", no pressure). [logged] holds day keys.
String? streakLine(Set<String> logged, String today, {int last = 7}) {
  var n = 0;
  for (var i = 0; i < last; i++) {
    if (logged.contains(addDays(today, -i))) n++;
  }
  if (n == 0) return null;
  return n == last ? 'Logged each of the last $last days' : 'Logged $n of the last $last days';
}

/// A food chart's points from day totals: (date, value) for each logged day, oldest first. With
/// [weekly] each Monday-to-Sunday week becomes one point, the mean over its logged days (years of
/// days stay readable and quick).
List<(DateTime, double)> foodPoints(Iterable<DayTotals> days, String what, {bool weekly = false}) {
  double v(DayTotals d) => switch (what) { 'protein' => d.p, 'carbs' => d.c, 'fat' => d.f, _ => d.kcal };
  final l = [for (final d in days) if (d.entries > 0 && parseDay(d.day) != null) d]..sort((a, b) => a.day.compareTo(b.day));
  if (!weekly) return [for (final d in l) (parseDay(d.day)!, v(d))];
  final sums = <String, (double, int)>{};
  final order = <String>[];
  for (final d in l) {
    final w = weekOfDay(d.day).$1;
    final o = sums[w];
    if (o == null) order.add(w);
    sums[w] = ((o?.$1 ?? 0) + v(d), (o?.$2 ?? 0) + 1);
  }
  return [for (final w in order) (parseDay(w)!, sums[w]!.$1 / sums[w]!.$2)];
}

/// The mean of each point and the points of the [days] days before it (logged days only), for
/// the chart's average line; one value per point.
List<double> rollingMean(List<(DateTime, double)> pts, {int days = 7}) {
  final out = <double>[];
  var lo = 0;
  var sum = 0.0;
  for (var i = 0; i < pts.length; i++) {
    sum += pts[i].$2;
    while (pts[i].$1.difference(pts[lo].$1).inDays >= days) {
      sum -= pts[lo].$2;
      lo++;
    }
    out.add(sum / (i - lo + 1));
  }
  return out;
}
