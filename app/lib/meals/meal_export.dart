import '../data/csv_export.dart' show csvNum;
import '../data/export.dart' show ExportOptions;
import '../data/repo.dart';
import '../domain/units.dart';
import 'entry.dart';

/// The Meal Plan's two CSV exports (research 4, 1.6). Rows only; export.dart makes the files.
/// Food intake is health data. "Food: every entry" is only made when the person asks for that
/// file (the ask is the yes; the zip and the spreadsheet put it in only with [ExportOptions.body]).
/// "Food: day totals" has the food totals always and the body weight only with
/// [ExportOptions.body]. No photo, photo path or photo list is in either.

/// "Food: every entry": one row per thing eaten. Column names close to Cronometer's servings
/// export, so a spreadsheet reads it.
const foodCsvHeader = ['Date', 'Time', 'Meal', 'Food', 'Amount', 'Portion', 'Grams', 'Calories (kcal)', 'Protein (g)', 'Carbs (g)', 'Fat (g)', 'Fiber (g)', 'Source', 'AI confidence', 'Note'];

/// "Food: day totals and targets": one row per logged day, with the target that applied that day.
List<String> foodDaysCsvHeader(Unit u) =>
    ['Date', 'Calories (kcal)', 'Protein (g)', 'Carbs (g)', 'Fat (g)', 'Fiber (g)', 'Target calories (kcal)', 'Target protein (g)', 'Target carbs (g)', 'Target fat (g)', 'Entries', 'Body weight (${unitLabel(u)})'];

/// The first and last day key of [o]'s dates; the whole diary when it has none.
Future<(String, String)?> _days(Repo r, ExportOptions o) async {
  final span = await r.meals.span();
  if (span == null) return null;
  final from = o.from == null ? span.$1 : dayKey(o.from!), to = o.to == null ? span.$2 : dayKey(o.to!);
  return from.compareTo(to) > 0 ? null : (from, to);
}

String _hm(DateTime d) => '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
String _n(double? v) => v == null ? '' : csvNum(v);

Future<List<List<String>>> foodEntryRows(Repo r, ExportOptions o) async {
  final rows = <List<String>>[foodCsvHeader];
  final d = await _days(r, o);
  if (d == null) return rows;
  for (final e in await r.meals.range(d.$1, d.$2)) {
    rows.add([
      e.day, _hm(e.at), e.slot, e.name, _n(e.qty), e.portion, _n(e.grams), //
      csvNum(e.kcal), csvNum(e.p), csvNum(e.c), csvNum(e.f), _n(e.fiber), e.source, _n(e.confidence), e.note,
    ]);
  }
  return rows;
}

Future<List<List<String>>> foodDayRows(Repo r, ExportOptions o) async {
  final rows = <List<String>>[foodDaysCsvHeader(o.unit)];
  final d = await _days(r, o);
  if (d == null) return rows;
  final book = await r.meals.targetBook();
  // the last weigh-in of each day, only when the person said yes to body data
  final weight = <String, double>{};
  if (o.body) {
    for (final b in (await r.bodyLog()).reversed) {
      if (b.$3 != null) weight[dayKey(b.$2)] = b.$3!;
    }
  }
  for (final t in (await r.meals.totals(d.$1, d.$2)).values) {
    final g = book.on(t.day);
    final w = weight[t.day];
    rows.add([
      t.day, csvNum(t.kcal), csvNum(t.p), csvNum(t.c), csvNum(t.f), csvNum(t.fiber), //
      _n(g?.kcal), _n(g?.protein), _n(g?.carbs), _n(g?.fat), '${t.entries}', w == null ? '' : csvNum(toUnit(w, o.unit)),
    ]);
  }
  return rows;
}
