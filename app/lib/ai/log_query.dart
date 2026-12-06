import 'package:sqflite/sqflite.dart';

import '../domain/exercise.dart';
import '../domain/library.dart';
import '../domain/stats.dart' show coreWord;
import '../domain/units.dart';
import '../domain/volume.dart';

/// Ask your log (wave 3 D2): questions about your own training answered on the phone from the
/// database. "When did I last squat 140?", "best bench this year", "how many sets of chest last
/// week". Read-only: the tools here only run SELECT queries; nothing is written, nothing is sent.
/// The numbers always come from the database. A plain rule reader understands the usual
/// phrasings with no model at all; the on-phone model (when installed) may pick a tool for odd
/// phrasings and word the answer, but it never makes the numbers.
///
/// The read-only tools (the AI asks for one with a line "ASK: <tool> <arguments>"):
///   last_time <exercise_id> [<weight>] [<reps>]
///   best <exercise_id> weight|e1rm|reps <period>
///   count_sets <muscle|exercise_id> <period>
///   trend <exercise_id> <period>
///   find_sets <exercise_id> <weight> [<reps>] <period>
///   most_improved <period>

enum LogTool { lastTime, best, countSets, trend, findSets, mostImproved }

const logToolName = {
  LogTool.lastTime: 'last_time',
  LogTool.best: 'best',
  LogTool.countSets: 'count_sets',
  LogTool.trend: 'trend',
  LogTool.findSets: 'find_sets',
  LogTool.mostImproved: 'most_improved',
};

/// A time span: [from] inclusive, [to] exclusive, and its words.
class LogPeriod {
  final String id; // 'all', 'this_year', 'last_week', 'month_3' ...
  final DateTime from, to;
  final String words;
  const LogPeriod(this.id, this.from, this.to, this.words);
}

/// Period ids the tools take (besides month names).
const logPeriodIds = ['all', 'today', 'yesterday', 'this_week', 'last_week', 'this_month', 'last_month', 'this_year', 'last_year', 'last_30_days', 'last_90_days'];
const _months = ['january', 'february', 'march', 'april', 'may', 'june', 'july', 'august', 'september', 'october', 'november', 'december'];

DateTime _d(DateTime t) => DateTime(t.year, t.month, t.day);

/// A period by id ('this_year', 'march' = the latest March up to now). Null if unknown.
LogPeriod? periodById(String id, DateTime now) {
  final today = _d(now), tomorrow = today.add(const Duration(days: 1));
  final monday = today.subtract(Duration(days: today.weekday - 1));
  switch (id) {
    case 'all':
      return LogPeriod(id, DateTime(1970), DateTime(9999), 'all time');
    case 'today':
      return LogPeriod(id, today, tomorrow, 'today');
    case 'yesterday':
      return LogPeriod(id, today.subtract(const Duration(days: 1)), today, 'yesterday');
    case 'this_week':
      return LogPeriod(id, monday, tomorrow, 'this week');
    case 'last_week':
      return LogPeriod(id, monday.subtract(const Duration(days: 7)), monday, 'last week');
    case 'this_month':
      return LogPeriod(id, DateTime(now.year, now.month), tomorrow, 'this month');
    case 'last_month':
      return LogPeriod(id, DateTime(now.year, now.month - 1), DateTime(now.year, now.month), 'last month');
    case 'this_year':
      return LogPeriod(id, DateTime(now.year), tomorrow, 'this year');
    case 'last_year':
      return LogPeriod(id, DateTime(now.year - 1), DateTime(now.year), 'last year');
    case 'last_30_days':
      return LogPeriod(id, today.subtract(const Duration(days: 29)), tomorrow, 'the last 30 days');
    case 'last_90_days':
      return LogPeriod(id, today.subtract(const Duration(days: 89)), tomorrow, 'the last 90 days');
  }
  final m = _months.indexOf(id);
  if (m < 0) return null;
  final y = m + 1 > now.month ? now.year - 1 : now.year;
  return LogPeriod(id, DateTime(y, m + 1), DateTime(y, m + 2), '${id[0].toUpperCase()}${id.substring(1)} $y');
}

/// One look-up.
class LogQuery {
  final LogTool tool;
  final String? exerciseId;
  final String? muscle;
  final double? kg; // at least this much (kg)
  final int? reps; // at least this many reps
  final String metric; // best: 'weight' | 'e1rm' | 'reps'
  final LogPeriod period;
  const LogQuery(this.tool, this.period, {this.exerciseId, this.muscle, this.kg, this.reps, this.metric = 'weight'});

  /// The tool line ("ASK: best bench_press weight this_year"), weights in [u].
  String askLine(Unit u) => 'ASK: ${[
        logToolName[tool],
        if (tool == LogTool.countSets) muscle ?? exerciseId,
        if (tool != LogTool.countSets && exerciseId != null) exerciseId,
        if (tool == LogTool.best) metric,
        if (kg != null) fmtNum(toUnit(kg!, u)),
        if (reps != null) '$reps',
        if (tool != LogTool.lastTime) period.id,
      ].join(' ')}';
}

/// What came back: the plain answer, what was looked for, and the workouts behind it.
class LogAnswer {
  final String text;
  final String lookedFor;
  final List<(String, DateTime)> workouts; // session id, when
  final bool meet; // wave 3 F3: a Meet Day look-up (the answer offers to open Meet Day mode)
  const LogAnswer(this.text, this.lookedFor, [this.workouts = const [], this.meet = false]);
}

// ---------------------------------------------------------------- reading the question

String _norm(String s) => ' ${s.toLowerCase().replaceAll('’', "'").replaceAll(RegExp(r"[^a-z0-9.' ]"), ' ').replaceAll(RegExp(r'\s+'), ' ').trim()} ';

/// Verb forms to the word the exercise names use.
String _stems(String t) => t
    .replaceAllMapped(RegExp(r'\bsquat(?:ted|ting|s)\b'), (_) => 'squat')
    .replaceAllMapped(RegExp(r'\bbench(?:ed|es|ing)\b'), (_) => 'bench')
    .replaceAllMapped(RegExp(r'\bdeadlift(?:ed|s|ing)\b'), (_) => 'deadlift')
    .replaceAllMapped(RegExp(r'\b(?:deads|dl)\b'), (_) => 'deadlift')
    .replaceAllMapped(RegExp(r'\bpress(?:ed|ing|es)\b'), (_) => 'press')
    .replaceAllMapped(RegExp(r'\brow(?:ed|s|ing)\b'), (_) => 'row')
    .replaceAllMapped(RegExp(r'\bcurl(?:ed|s|ing)\b'), (_) => 'curl')
    .replaceAllMapped(RegExp(r'\bpull ?ups?\b'), (_) => 'pull up')
    .replaceAllMapped(RegExp(r'\bchin ?ups?\b'), (_) => 'chin up')
    .replaceAllMapped(RegExp(r'\bohp\b'), (_) => 'overhead press')
    .replaceAllMapped(RegExp(r'\brdls?\b'), (_) => 'romanian deadlift');

/// Short words people use, and the exercise each means first.
const _alias = {
  'squat': 'back_squat',
  'bench': 'bench_press',
  'deadlift': 'deadlift',
  'overhead press': 'overhead_press',
  'press': 'overhead_press',
  'row': 'barbell_row',
  'pull up': 'pull_up',
  'chin up': 'chin_up',
  'curl': 'db_curl',
  'dip': 'dips',
  'dips': 'dips',
  'hip thrust': 'hip_thrust',
};

/// Muscles by the words people use.
const _muscleWords = {
  'chest': 'chest', 'pecs': 'chest', 'back': 'back', 'lats': 'back', 'shoulders': 'shoulders', 'shoulder': 'shoulders', 'delts': 'shoulders',
  'biceps': 'biceps', 'bicep': 'biceps', 'triceps': 'triceps', 'tricep': 'triceps', 'quads': 'quads', 'quad': 'quads', 'hamstrings': 'hamstrings',
  'hamstring': 'hamstrings', 'hams': 'hamstrings', 'glutes': 'glutes', 'glute': 'glutes', 'calves': 'calves', 'calf': 'calves', 'core': 'core',
  'abs': 'core', 'traps': 'traps', 'forearms': 'forearms',
};

/// The exercise named in [t] (normalised): a full name first (the longest), else a short word,
/// where an exercise you have logged wins ("bench" is your dumbbell bench if that is all you do).
Exercise? findExerciseIn(String t, Library lib, List<String> logged) {
  Exercise? best;
  var len = 0;
  for (final e in lib.all) {
    final n = _norm(e.name).trim();
    if (n.length >= 4 && n.length > len && t.contains(' $n ')) {
      best = e;
      len = n.length;
    }
  }
  if (best != null) return best;
  final words = _alias.keys.toList()..sort((a, b) => b.length.compareTo(a.length));
  for (final w in words) {
    if (!t.contains(' $w ')) continue;
    final pref = lib.byId(_alias[w]!);
    if (pref != null && logged.contains(pref.id)) return pref;
    final core = pref == null ? w.split(' ').last : coreWord(pref);
    for (final id in logged) {
      final e = lib.byId(id);
      if (e != null && !e.cardio && (coreWord(e) == core || e.id.split('_').contains(core))) return e;
    }
    if (pref != null) return pref;
  }
  return null;
}

/// The period named in [t], or null. Returns the period and the text with it taken out.
(LogPeriod?, String) _periodIn(String t, DateTime now) {
  final pats = <(RegExp, String)>[
    (RegExp(r'\b(?:all time|ever)\b'), 'all'),
    (RegExp(r'\btoday\b'), 'today'),
    (RegExp(r'\byesterday\b'), 'yesterday'),
    (RegExp(r'\bthis week\b'), 'this_week'),
    (RegExp(r'\blast week\b'), 'last_week'),
    (RegExp(r'\bthis month\b'), 'this_month'),
    (RegExp(r'\blast month\b'), 'last_month'),
    (RegExp(r'\b(?:this year|in \d{4}|so far this year)\b'), 'this_year'),
    (RegExp(r'\blast year\b'), 'last_year'),
    (RegExp(r'\b(?:last|past) (?:30 days|month and a bit|4 weeks)\b'), 'last_30_days'),
    (RegExp(r'\b(?:last|past) (?:90 days|3 months|three months|12 weeks)\b'), 'last_90_days'),
  ];
  for (final (re, id) in pats) {
    final m = re.firstMatch(t);
    if (m == null) continue;
    if (id == 'this_year' && m[0]!.startsWith('in ')) {
      final y = int.parse(m[0]!.substring(3));
      final p = y == now.year ? periodById('this_year', now)! : LogPeriod('year_$y', DateTime(y), DateTime(y + 1), 'in $y');
      return (p, t.replaceFirst(m[0]!, ' '));
    }
    return (periodById(id, now), t.replaceFirst(m[0]!, ' '));
  }
  for (final mo in _months) {
    final m = RegExp('\\b(?:in )?(?:$mo|${mo.substring(0, 3)})\\b').firstMatch(t);
    if (m != null && !(mo == 'may' && !m[0]!.startsWith('in '))) return (periodById(mo, now), t.replaceFirst(m[0]!, ' '));
  }
  return (null, t);
}

/// Does this look like a question about the log (for the on-phone model when the rules fail)?
bool looksLikeLogQuestion(String q) {
  final t = _norm(q);
  return RegExp(r'\b(when did i|last time i|how many (sets|times|workouts)|my best|heaviest|personal best|\bpr\b|most improved|improved most|went down|gone down|went up|trend|how much did i)\b').hasMatch(t);
}

/// Reads a question about the log with plain rules (no model). Null when it is not one, or when
/// the lift or muscle it needs is not named. [logged]: exercise ids you have logged, most first.
LogQuery? parseLogQuestion(String q, Library lib, Unit unit, DateTime now, {List<String> logged = const []}) {
  var t = _stems(_norm(q.replaceAllMapped(RegExp(r'(\d)\s*[x×]\s*(\d)'), (m) => '${m[1]} x ${m[2]}')));
  final question = q.trim().endsWith('?') ||
      RegExp(r'^ (when|what|whats|what.s|how|which|best|heaviest|show|list|my|last time|did|have|top|max|pr|most)\b').hasMatch(t);
  if (!question) return null;
  if (RegExp(r'\b(set me up|give me|make|swap|replace|remind|add|remove|change|should i|can i|what should|how do i|how to)\b').hasMatch(t)) return null;
  final (per, rest) = _periodIn(t, now);
  t = rest;
  final e = findExerciseIn(t, lib, logged);
  String? muscle;
  for (final w in _muscleWords.entries) {
    if (t.contains(' ${w.key} ')) {
      muscle = w.value;
      break;
    }
  }
  // weight and reps: "140", "140 kg", "315 lbs", "140 for 5", "5 reps"
  int? reps;
  final rm = RegExp(r'\b(?:for|x)\s*(\d{1,2})\b(?!\s*(?:kg|kgs|kilos?|lbs?|pounds?))').firstMatch(t) ?? RegExp(r'\b(\d{1,2})\s*reps?\b').firstMatch(t);
  if (rm != null) {
    reps = int.parse(rm[1]!);
    t = t.replaceFirst(rm[0]!, ' ');
  }
  double? kg;
  final wm = RegExp(r'\b(\d{1,4}(?:\.\d+)?)\s*(kg|kgs|kilos?|lbs?|pounds?)?\b(?!\s*(?:sets?|times|days|weeks|months|workouts))').firstMatch(t);
  if (wm != null) {
    final v = double.parse(wm[1]!);
    final u = wm[2] == null ? unit : (wm[2]!.startsWith('k') ? Unit.kg : Unit.lb);
    if (v > 0) kg = fromUnit(v, u);
  }
  final all = periodById('all', now)!;

  if (RegExp(r'\bhow many (?:working )?sets\b').hasMatch(t) || RegExp(r'\bsets (?:of|for|did i do)\b').hasMatch(t) && RegExp(r'\bhow many\b').hasMatch(t)) {
    if (e == null && muscle == null) return null;
    // a muscle word wins over a lift only when no full lift name was said ("chest" in "chest press")
    final fullName = e != null && t.contains(' ${_norm(e.name).trim()} ');
    final useMuscle = muscle != null && !fullName;
    return LogQuery(LogTool.countSets, per ?? periodById('this_week', now)!, exerciseId: useMuscle ? null : e?.id, muscle: useMuscle ? muscle : null);
  }
  if (RegExp(r'\b(which|what) (lift|exercise|lifts|exercises)\b').hasMatch(t) && RegExp(r'\b(improv|progress|gained|went up|grew)').hasMatch(t)) {
    return LogQuery(LogTool.mostImproved, per ?? periodById('this_year', now)!);
  }
  if (e == null) return null;
  if (RegExp(r'\bhow many times\b|\b(every time|each time|all the times|list)\b').hasMatch(t) && kg != null) {
    return LogQuery(LogTool.findSets, per ?? all, exerciseId: e.id, kg: kg, reps: reps);
  }
  if (RegExp(r'\b(trend|progress|improv|went down|gone down|go down|went up|going up|gone up|changed)').hasMatch(t)) {
    return LogQuery(LogTool.trend, per ?? periodById(RegExp(r'\bevery\b').hasMatch(t) ? 'all' : 'this_year', now)!, exerciseId: e.id);
  }
  if (RegExp(r'\b(when|last time)\b').hasMatch(t)) {
    return LogQuery(LogTool.lastTime, per ?? all, exerciseId: e.id, kg: kg, reps: reps);
  }
  if (RegExp(r'\b(best|heaviest|max|pr|prs|top|strongest|most|record)\b').hasMatch(t)) {
    final metric = RegExp(r'\b(1rm|one rep max|1 rep max|e1rm|estimated|est)\b').hasMatch(t)
        ? 'e1rm'
        : RegExp(r'\bmost reps\b').hasMatch(t) || e.bodyweight
            ? 'reps'
            : 'weight';
    return LogQuery(LogTool.best, per ?? all, exerciseId: e.id, metric: metric, reps: metric == 'weight' ? reps : null);
  }
  return null;
}

/// Reads one tool line ("ASK: best bench_press weight this_year", from the AI) into a query.
/// Weights are in [unit]. Null when it does not fit the tools.
LogQuery? parseAskLine(String line, Library lib, Unit unit, DateTime now) {
  final m = RegExp(r'^\s*ASK:\s*(.+)$', caseSensitive: false).firstMatch(line.trim());
  if (m == null) return null;
  final w = m[1]!.trim().split(RegExp(r'\s+'));
  if (w.isEmpty) return null;
  final tool = logToolName.entries.where((x) => x.value == w[0].toLowerCase()).firstOrNull?.key;
  if (tool == null) return null;
  final args = w.sublist(1);
  LogPeriod? per;
  if (args.isNotEmpty && tool != LogTool.lastTime) {
    per = periodById(args.last.toLowerCase(), now);
    if (per != null) args.removeLast();
  }
  per ??= periodById(tool == LogTool.trend || tool == LogTool.mostImproved ? 'this_year' : tool == LogTool.countSets ? 'this_week' : 'all', now)!;
  double? numAt(int i) => i < args.length ? double.tryParse(args[i]) : null;
  if (tool == LogTool.mostImproved) return LogQuery(tool, per);
  if (args.isEmpty) return null;
  final target = args[0].toLowerCase();
  if (tool == LogTool.countSets && _muscleWords.containsKey(target)) return LogQuery(tool, per, muscle: _muscleWords[target]);
  final e = lib.byId(target) ?? lib.find(target);
  if (e == null) return null;
  switch (tool) {
    case LogTool.countSets:
    case LogTool.trend:
      return LogQuery(tool, per, exerciseId: e.id);
    case LogTool.best:
      final metric = args.length > 1 && const ['weight', 'e1rm', 'reps'].contains(args[1].toLowerCase()) ? args[1].toLowerCase() : 'weight';
      return LogQuery(tool, per, exerciseId: e.id, metric: metric);
    case LogTool.lastTime:
    case LogTool.findSets:
      final v = numAt(1), r = numAt(2);
      if (tool == LogTool.findSets && v == null) return null;
      return LogQuery(tool, per, exerciseId: e.id, kg: v == null ? null : fromUnit(v, unit), reps: r?.round());
    case LogTool.mostImproved:
      return LogQuery(tool, per);
  }
}

// ---------------------------------------------------------------- the read-only tools

/// One set as read for an answer.
class _Row {
  final String ex, session;
  final double kg;
  final int reps;
  final DateTime at;
  _Row(this.ex, this.session, this.kg, this.reps, this.at);
}

/// Counted sets of finished workouts in [p] (optionally of [ids]), oldest first. SELECT only.
Future<List<_Row>> _rows(Database db, LogPeriod p, {List<String>? ids}) async {
  final r = await db.rawQuery(
      'SELECT s.exercise_id, s.session_id, s.kg, s.reps, s.at FROM set_log s JOIN session w ON w.id = s.session_id '
      "WHERE w.finished IS NOT NULL AND s.type NOT IN ('warmup', 'drop') AND s.at >= ? AND s.at < ?"
      '${ids == null ? '' : ' AND s.exercise_id IN (${List.filled(ids.length, '?').join(', ')})'} ORDER BY s.at',
      [p.from.millisecondsSinceEpoch, p.to.millisecondsSinceEpoch, ...?ids]);
  return [
    for (final x in r)
      _Row(x['exercise_id'] as String, x['session_id'] as String, (x['kg'] as num).toDouble(), (x['reps'] as num).toInt(), DateTime.fromMillisecondsSinceEpoch((x['at'] as num).toInt()))
  ];
}

/// "Tue 3 Nov" (with the year when it is not this year).
String logDay(DateTime d, DateTime now) {
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  const w = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  return '${w[d.weekday - 1]} ${d.day} ${m[d.month - 1]}${d.year == now.year ? '' : ' ${d.year}'}';
}

/// What a query looks for, in plain words ("back squat, 140 kg or more, any reps, all time").
String lookedFor(LogQuery q, Library lib, Unit u) {
  final ex = q.exerciseId == null ? null : (lib.byId(q.exerciseId!)?.name ?? q.exerciseId);
  final w = q.kg == null ? null : '${fmtWeight(q.kg!, u)} ${unitLabel(u)} or more';
  final r = q.reps == null ? null : '${q.reps}+ reps';
  final parts = switch (q.tool) {
    LogTool.lastTime => ['the last time', ex, w, r ?? (w == null ? null : 'any reps'), q.period.id == 'all' ? null : q.period.words],
    LogTool.best => ['best ${q.metric == 'e1rm' ? 'est. 1-rep max' : q.metric == 'reps' ? 'reps in a set' : 'weight'}', ex, r, q.period.words],
    LogTool.countSets => ['sets', q.muscle == null ? ex : 'for ${q.muscle}', q.period.words],
    LogTool.trend => ['est. 1-rep max over time', ex, q.period.words],
    LogTool.findSets => ['every workout with', ex, w, r ?? 'any reps', q.period.words],
    LogTool.mostImproved => ['the lift whose est. 1-rep max went up most', q.period.words],
  };
  return 'I looked for: ${parts.whereType<String>().join(', ')}.';
}

/// Runs a query on the database (read only) and says the answer in plain words, in [u].
Future<LogAnswer> runLogQuery(Database db, LogQuery q, Library lib, Unit u, DateTime now) async {
  final look = lookedFor(q, lib, u);
  String w(double kg) => '${fmtWeight(kg, u)} ${unitLabel(u)}';
  final e = q.exerciseId == null ? null : lib.byId(q.exerciseId!);
  final name = e?.name ?? q.exerciseId ?? '';
  bool fits(_Row x) => (q.kg == null || x.kg >= q.kg! - 0.05) && (q.reps == null || x.reps >= q.reps!) && x.reps > 0;
  String setText(_Row x) => e != null && e.bodyweight && x.kg <= 0 ? '${x.reps} reps' : '${w(x.kg)} × ${x.reps}';

  switch (q.tool) {
    case LogTool.lastTime:
      final l = (await _rows(db, q.period, ids: [q.exerciseId!])).where(fits).toList();
      if (l.isEmpty) return LogAnswer('No $name${q.kg == null ? '' : ' at ${w(q.kg!)} or more'}${q.reps == null ? '' : ' for ${q.reps}+ reps'} in your log${q.period.id == 'all' ? '' : ' ${q.period.words}'}.', look);
      final last = l.last;
      final days = _d(now).difference(_d(last.at)).inDays;
      final ago = days == 0 ? 'today' : days == 1 ? 'yesterday' : '$days days ago';
      final top = l.where((x) => x.session == last.session).reduce((a, b) => b.kg > a.kg || (b.kg == a.kg && b.reps > a.reps) ? b : a);
      final before = <String>[];
      final seen = {last.session};
      for (final x in l.reversed) {
        if (!seen.add(x.session)) continue;
        before.add('${logDay(x.at, now)} (${setText(x)})');
        if (before.length == 2) break;
      }
      return LogAnswer(
        'Last time: ${logDay(last.at, now)}, $ago: $name ${setText(top)}.${before.isEmpty ? '' : ' Before that: ${before.join(', ')}.'}',
        look,
        [(last.session, last.at)],
      );
    case LogTool.best:
      final l = (await _rows(db, q.period, ids: [q.exerciseId!])).where(fits).toList();
      if (l.isEmpty) return LogAnswer('No $name in your log ${q.period.words}.', look);
      double v(_Row x) => switch (q.metric) { 'e1rm' => e1rm(x.kg, x.reps), 'reps' => x.reps.toDouble(), _ => x.kg * 1000 + x.reps };
      final b = l.reduce((a, x) => v(x) > v(a) ? x : a);
      final what = switch (q.metric) {
        'e1rm' => 'Best est. 1-rep max for $name ${q.period.words}: ${w(e1rm(b.kg, b.reps))}, from ${setText(b)}',
        'reps' => 'Most reps in a set of $name ${q.period.words}: ${b.reps}${b.kg > 0 && !(e?.bodyweight ?? false) ? ' at ${w(b.kg)}' : ''}',
        _ => 'Heaviest $name ${q.period.words}: ${setText(b)}',
      };
      return LogAnswer('$what, on ${logDay(b.at, now)}.', look, [(b.session, b.at)]);
    case LogTool.countSets:
      final l = await _rows(db, q.period, ids: q.muscle == null ? [q.exerciseId!] : null);
      if (q.muscle == null) {
        final n = l.length, ws = {for (final x in l) x.session}.length;
        return LogAnswer(n == 0 ? 'No sets of $name ${q.period.words}.' : '$n ${n == 1 ? 'set' : 'sets'} of $name ${q.period.words}, in $ws ${ws == 1 ? 'workout' : 'workouts'}.', look,
            [for (final s in {for (final x in l) x.session: x.at}.entries) (s.key, s.value)]);
      }
      final by = <String, double>{};
      var total = 0.0;
      final ses = <String, DateTime>{};
      for (final x in l) {
        final ex = lib.byId(x.ex);
        if (ex == null) continue;
        final share = setShare(ex)[q.muscle] ?? 0;
        if (share <= 0) continue;
        total += share;
        by[ex.name] = (by[ex.name] ?? 0) + share;
        ses[x.session] = x.at;
      }
      final m = muscleName(q.muscle!);
      if (total == 0) return LogAnswer('No sets for ${m.toLowerCase()} ${q.period.words}.', look);
      final top = by.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
      return LogAnswer(
        '${fmtNum(total)} sets for ${m.toLowerCase()} ${q.period.words}: ${top.take(4).map((x) => '${x.key} ${fmtNum(x.value)}').join(', ')}${top.length > 4 ? ' and more' : ''}. Sets where it only helps count half, as in Reports.',
        look,
        [for (final s in ses.entries) (s.key, s.value)],
      );
    case LogTool.trend:
      final best = _bestPerWorkout(await _rows(db, q.period, ids: [q.exerciseId!]));
      if (best.length < 2) return LogAnswer(best.isEmpty ? 'No $name in your log ${q.period.words}.' : 'Only one workout of $name ${q.period.words}: nothing to compare yet.', look);
      final first = best.first, last = best.last;
      final d = last.$2 - first.$2;
      final downs = <String>[];
      for (var i = 1; i < best.length; i++) {
        if (best[i].$2 < best[i - 1].$2 - 0.05) downs.add('${logDay(best[i].$3, now)} (${w(best[i - 1].$2)} → ${w(best[i].$2)})');
      }
      final pct = first.$2 > 0 ? (d / first.$2 * 100).round() : 0;
      return LogAnswer(
        '$name est. 1-rep max ${q.period.words}: ${w(first.$2)} → ${w(last.$2)} (${d >= 0 ? '+' : '−'}${w(d.abs())}, ${pct >= 0 ? '+' : '−'}${pct.abs()}%) over ${best.length} workouts.'
        '${downs.isEmpty ? ' It never went down from one workout to the next.' : ' It went down ${downs.length} ${downs.length == 1 ? 'time' : 'times'}: ${downs.take(5).join(', ')}${downs.length > 5 ? ' and more' : ''}.'}',
        look,
        [(first.$1, first.$3), (last.$1, last.$3)],
      );
    case LogTool.findSets:
      final l = (await _rows(db, q.period, ids: [q.exerciseId!])).where(fits).toList();
      final ses = <String, _Row>{};
      for (final x in l) {
        final o = ses[x.session];
        if (o == null || x.kg > o.kg || (x.kg == o.kg && x.reps > o.reps)) ses[x.session] = x;
      }
      if (ses.isEmpty) return LogAnswer('No $name at ${w(q.kg!)} or more${q.reps == null ? '' : ' for ${q.reps}+ reps'} ${q.period.words}.', look);
      final list = ses.values.toList()..sort((a, b) => b.at.compareTo(a.at));
      return LogAnswer(
        '${list.length} ${list.length == 1 ? 'workout' : 'workouts'} with $name at ${w(q.kg!)} or more${q.reps == null ? '' : ' for ${q.reps}+ reps'} ${q.period.words}: ${list.take(6).map((x) => '${logDay(x.at, now)} (${setText(x)})').join(', ')}${list.length > 6 ? ' and more' : ''}.',
        look,
        [for (final x in list.take(6)) (x.session, x.at)],
      );
    case LogTool.mostImproved:
      final all = await _rows(db, q.period);
      final ids = {for (final x in all) x.ex};
      final gains = <(String, double, double)>[];
      for (final id in ids) {
        final ex = lib.byId(id);
        if (ex == null || ex.bodyweight || ex.timed || ex.cardio || ex.assisted) continue;
        final b = _bestPerWorkout(all.where((x) => x.ex == id).toList());
        if (b.length < 3) continue;
        gains.add((ex.name, b.first.$2, b.last.$2));
      }
      if (gains.isEmpty) return LogAnswer('Not enough workouts ${q.period.words} to compare (each lift needs 3 or more).', look);
      gains.sort((a, b) => ((b.$3 - b.$2) / b.$2).compareTo((a.$3 - a.$2) / a.$2));
      String g((String, double, double) x) => '${x.$1} ${w(x.$2)} → ${w(x.$3)} (${x.$3 >= x.$2 ? '+' : '−'}${(((x.$3 - x.$2) / x.$2) * 100).abs().round()}%)';
      return LogAnswer('Most improved ${q.period.words} (est. 1-rep max, first workout to last): ${gains.take(3).map(g).join('; ')}.', look);
  }
}

/// The best est. 1-rep max of each workout, in order: (session, e1rm, when).
List<(String, double, DateTime)> _bestPerWorkout(List<_Row> l) {
  final out = <String, (String, double, DateTime)>{};
  for (final x in l) {
    if (x.reps <= 0) continue;
    final v = e1rm(x.kg, x.reps);
    final o = out[x.session];
    if (o == null || v > o.$2) out[x.session] = (x.session, v, o?.$3 ?? x.at);
  }
  return out.values.toList()..sort((a, b) => a.$3.compareTo(b.$3));
}

// ---------------------------------------------------------------- for the AI

/// The read-only tools as the AI reads them (in the tool list next to the DO tools).
String logToolHelp() => '''
Questions about the person's own log (sets, records, counts) are looked up on the phone: answer with one line
ASK: <tool> <arguments>
and the app shows the answer from its database (you do not see it). Tools:
ASK: last_time <exercise_id> [<weight>] [<reps>]   when they last did it (at least that weight/reps)
ASK: best <exercise_id> weight|e1rm|reps <period>
ASK: count_sets <muscle|exercise_id> <period>      muscles: ${volumeMuscles.join(', ')}
ASK: trend <exercise_id> <period>                  est. 1-rep max first to last, and every drop
ASK: find_sets <exercise_id> <weight> [<reps>] <period>   every workout at that weight or more
ASK: most_improved <period>
Periods: ${logPeriodIds.join(', ')}, or a month name (january ...). Weights in the person's unit.
''';

/// A grammar (llama.cpp GBNF) that lets the on-phone model write only one tool line, with the
/// exercises you have logged ([ids]).
String logGrammar(List<String> ids) {
  String alt(Iterable<String> l) => l.map((x) => '"$x"').join(' | ');
  final ex = ids.isEmpty ? const ['back_squat', 'bench_press', 'deadlift'] : ids.take(80).toList();
  return '''
root ::= "ASK: " tool
tool ::= "last_time " ex (" " num (" " reps)?)? | "best " ex " " metric " " period | "count_sets " (muscle | ex) " " period | "trend " ex " " period | "find_sets " ex " " num " " period | "most_improved " period
ex ::= ${alt(ex)}
muscle ::= ${alt(volumeMuscles)}
metric ::= "weight" | "e1rm" | "reps"
period ::= ${alt([...logPeriodIds, ..._months])}
num ::= [1-9] [0-9]? [0-9]? ("." [0-9] [0-9]?)?
reps ::= [1-9] [0-9]?
''';
}

/// The instructions for the on-phone model to pick a tool.
String logPickPrompt() => 'You turn a question about the person\'s own training log into one look-up line. Reply with one line only.\n${logToolHelp()}';

/// The instructions for the on-phone model to word an answer.
const logWordPrompt = 'Say these facts from the person\'s training log in one or two short, friendly sentences. Use only the numbers, dates and names given. Do not add advice.';

/// True when every number in the model's [words] is one of the numbers in [facts] (so the
/// wording never brings its own numbers). Dates and weights both count as numbers.
bool numbersFromFacts(String words, String facts) {
  final have = {for (final m in RegExp(r'\d+(?:\.\d+)?').allMatches(facts)) double.parse(m[0]!)};
  for (final m in RegExp(r'\d+(?:\.\d+)?').allMatches(words)) {
    if (!have.contains(double.parse(m[0]!))) return false;
  }
  return words.trim().isNotEmpty;
}
