/// Meal Plan maths: energy needs, the estimate learnt from the logs, targets, macros, safety
/// rules and the "on track" words. Pure Dart: no Flutter import, nothing stored, nothing sent.
/// The UI fills a [NutritionInputs] and calls [targetsFor]; the learnt estimate comes from
/// [adaptiveMaintenance] (one step, the caller keeps the result) or [replayMaintenance] (no state).
///
/// DESIGN NOTE: every number and where it comes from
/// (work/research-2026-12-05-meals/2-nutrition.md; "est." = the research's or this file's own pick).
///
/// Resting energy (research 1.1, 1.2)
///  - Mifflin-St Jeor: 10 x kg + 6.25 x cm - 5 x age, + 5 men / - 161 women (Mifflin 1990;
///    picked after Frankenfield 2005). No sex set: the midpoint, - 78.
///  - Katch-McArdle: 370 + 21.6 x lean kg, used only when a body fat % (3-60) is fed in.
/// Life outside the gym (research 1.3, 1.4): 1.2 sedentary, 1.375 lightly active, 1.55 moderately
///    active (the usual multipliers, capped at 1.55 because training is added on its own).
/// Training (research 1.4): net kcal = (MET - 1) x kg x hours, the last 7 days summed and / 7.
///    MET, 2024 Compendium of Physical Activities: 3.5 lifting (02054, default), 5.0 heavy squat/deadlift day
///    (02052), 5.8 circuit or supersets (02055), 6.0 vigorous (02050), 3.0 bodyweight (02056).
/// Estimate from the logs (research 2.2, 2.3)
///  - 7700 kcal per kg of weight change (Hall & Chow 2013: fine for recent, modest changes).
///  - Window 21 days. Needs >= 10 logged days and >= 4 weigh-in days spread over >= 10 days.
///  - A missed or "incomplete" day is left out, never counted as 0. A day under 600 kcal is
///    treated as not fully logged (est., this file).
///  - Weigh-ins: slope = Theil-Sen (median of pairwise slopes). One further than 2.5 kg or 3 % of
///    body weight (the smaller) from the window's first line is an outlier: left out of the slope
///    when 4 weigh-ins over 10 days remain, else clipped to that distance. (The research clips
///    only; on simulated logs leaving a 5 kg typo out moved the figure about half as much.)
///    Trend for charts: moving average, a = 0.1 a day, each step clipped the same way.
///  - One update a week: new = old + k x (observed - old), k = 0.25 for the first 4 updates and
///    0.15 after; a move is at most 150 kcal. Starts from the formula figure.
///  - Observed figures outside 1.1-2.5 x resting are held at that edge and flagged ("logs and
///    weight don't line up").
/// Goals (research 3.1): % of body weight a week.
///  - Lose 0.25-1.0, default 0.5 (Helms, Aragon & Fitschen 2014; 1 % is the cap).
///  - Gain: beginner 0.25-0.5 (0.35), intermediate 0.15-0.35 (0.25), advanced 0.1-0.2 (0.15)
///    (Iraki et al. 2019; Aragon's rule of thumb).
///  - Keep: 0, band +-0.1.
///  - kcal a day for a rate = rate/100 x kg x 7700 / 7 (research 3.2).
/// Floors and caps (research 3.3): never under the higher of the resting estimate and 1200
///    (women) / 1500 (men) / 1350 (no sex set, est.); deficit <= 25 % and surplus <= 20 % of
///    maintenance (Iraki's top figure).
/// Macros (research 3.4)
///  - Protein 1.6-2.2 g/kg (Morton 2018, Iraki 2019): 1.8 keeping or gaining; losing 2.0, and 2.2
///    above 0.5 %/week. BMI over 30: counted on the weight at BMI 25 (est., common practice).
///  - Fat: 25 % of kcal, never under 0.6 g/kg nor under 20 % of kcal. Carbs: the rest; under 50 g
///    the fat drops toward its minimum first; protein never under 1.6 g/kg.
///  - Rounding: kcal to 10, grams to 5 (carbs worked out after protein and fat are rounded).
/// Safety (research 5)
///  - Pregnancy / after a birth: keep only, no deficit, the logs' estimate is not used (weight is
///    meant to change). Added kcal (National Academies): trimester 1 +0, 2 +340, 3 +452;
///    breastfeeding +330 (months 0-6), +400 (months 7-12). Protein at most 2.0 g/kg.
///  - "Lose" is refused under BMI 18.5.
///  - "Lose" when the floor is at or above maintenance: no calorie gap is possible, so the target
///    is maintenance (never under the resting estimate) and the words say so (M5).
/// M5 evidence tweaks (work/PLAN-MEALS-M5-2026-12-07.md)
///  - Losing with a body fat % known: protein ~2.6 g per kg of lean mass (Helms et al. 2014:
///    2.3-3.1 g/kg lean for lean lifters cutting), never under the goal's own g/kg rule and at
///    most 2.4 g/kg of the protein weight (est.). Not in careful mode, not over the person's pick.
///  - A loss rate above 0.7 %/week adds a plain line: a slower pace keeps more muscle.
///  - Carb floor: about 2 g/kg of the protein weight when the kcal allow it (fat gives way to its
///    minimum first), never under 50 g; with too few kcal it is the old 50 g.
///  - Training-day / rest-day targets (opt-in, kept with the target, see [daySplitFor]): plan
///    weekdays get more kcal (all of it carbs), the other days less, the week's total the same.
///  - Protein per meal: about 0.4 g/kg of the protein weight (Schoenfeld & Aragon 2018), a plain
///    fill only, never a "too much".
/// On track (research 4): the trend's rate against the plan, band +-0.15 %/week (+-0.1 for an
///    advanced gain and for keep); "logs and weight disagree" when the weight is on plan while
///    logged food is more than 15 % from the target (est., this file).
library;

import 'dart:math' as math;

import '../domain/units.dart';

// ---------- the numbers ----------

const kcalPerKg = 7700.0;
const windowDays = 21;
const minLoggedDays = 10;
const minWeighDays = 4;
const minWeighSpanDays = 10;
const minDayKcal = 600.0;
const maxWeeklyMoveKcal = 150.0;
const clipKg = 2.5, clipPart = 0.03;
const trendAlpha = 0.1;
const maxDeficitPart = 0.25, maxSurplusPart = 0.20;
const loseBmiFloor = 18.5;
const proteinMin = 1.6, proteinMax = 2.2;
const fatMinPerKg = 0.6, fatMinPart = 0.20, fatDefaultPart = 0.25;
const minCarbsG = 50.0;
const carbFloorPerKg = 2.0; // M5: the carb floor when the kcal allow it
const leanProteinPerKg = 2.6, leanProteinCapPerKg = 2.4; // M5: losing with a body fat % known
const fastLossPct = 0.7; // M5: above this loss rate a plain "slower keeps more muscle" line
const mealProteinPerKg = 0.4; // M5: protein per meal, g per kg of the protein weight
const splitGapPart = 0.15; // M5: training day minus rest day, part of the day's kcal (est.)

/// Shown under every screen with these numbers (research 4).
const estimateFooter = 'Estimates from your logs, not medical advice.';

/// Shown once when the Meal Plan is turned on, and in Settings (research 5.4).
const mealDisclaimer = 'This is a general estimate for healthy people. It isn\'t medical advice. If you have diabetes '
    '(especially using insulin, as carb numbers here are not for dosing), kidney disease (high-protein targets may not '
    'suit you), heart or liver disease, a past eating disorder, or take medicines that affect weight or appetite '
    '(including GLP-1 medicines), check targets with your doctor.';

/// Help text for the estimate from the logs (research 2.1, 2.3).
const adaptiveHelp = 'This estimate comes from what you log and how your weight moves. It is in "logged calories": '
    'if some food is not logged it reads lower, and the targets still work. Log rough days too, even roughly.';

// ---------- resting energy ----------

/// Which Mifflin-St Jeor equation: [average] is the midpoint, for no sex set.
enum SexEq { male, female, average }

/// From the profile's 'm' / 'f' / null.
SexEq sexEqOf(String? sex) => switch (sex) { 'm' => SexEq.male, 'f' => SexEq.female, _ => SexEq.average };

/// Mifflin-St Jeor resting kcal a day.
double bmrMifflin(double kg, double heightCm, int age, SexEq sex) =>
    10 * kg + 6.25 * heightCm - 5 * age + switch (sex) { SexEq.male => 5.0, SexEq.female => -161.0, SexEq.average => -78.0 };

/// Katch-McArdle resting kcal a day from body weight and body fat %.
double bmrKatch(double kg, double fatPct) => 370 + 21.6 * kg * (1 - fatPct / 100);

double bmiOf(double kg, double heightCm) => kg / math.pow(heightCm / 100, 2);

// ---------- life outside the gym ----------

/// The new setting: how active life is apart from training. Saved by [name].
enum LifeActivity { sedentary, light, moderate }

const lifeActivityLabel = {
  LifeActivity.sedentary: 'Mostly sitting',
  LifeActivity.light: 'On your feet some of the day',
  LifeActivity.moderate: 'On your feet most of the day',
};

const lifeActivityHelp = {
  LifeActivity.sedentary: 'Desk job, little walking.',
  LifeActivity.light: 'Some walking or standing, light chores.',
  LifeActivity.moderate: 'A job on your feet, or a lot of walking.',
};

/// Count life outside the gym only: logged workouts are added on their own.
const lifeActivityNote = 'Leave your workouts out: the app adds those from your log.';

LifeActivity lifeActivityOf(String? name) => LifeActivity.values.firstWhere((a) => a.name == name, orElse: () => LifeActivity.sedentary);

double activityFactor(LifeActivity a) => switch (a) { LifeActivity.sedentary => 1.2, LifeActivity.light => 1.375, LifeActivity.moderate => 1.55 };

// ---------- training ----------

enum SessionKind { lifting, heavy, circuit, vigorous, bodyweight }

double metOf(SessionKind k) => switch (k) {
      SessionKind.lifting => 3.5,
      SessionKind.heavy => 5.0,
      SessionKind.circuit => 5.8,
      SessionKind.vigorous => 6.0,
      SessionKind.bodyweight => 3.0,
    };

/// One logged session: [minutes] from the first set to the last. [met] overrides the kind's own.
class TrainedSession {
  final DateTime at;
  final double minutes;
  final SessionKind kind;
  final double? met;
  const TrainedSession(this.at, this.minutes, {this.kind = SessionKind.lifting, this.met});
}

/// Net kcal of one session: the resting burn inside it is already in the resting estimate.
double sessionKcal(double met, double kg, double hours) => math.max(0, met - 1) * kg * math.max(0, hours);

/// kcal a day from training: the sessions of the 7 days up to and with [today], summed and / 7.
/// The same every day of the week, so a gym day gets no "eat-back".
double trainingKcal(List<TrainedSession> sessions, double kg, DateTime today) {
  final t = dayNo(today);
  var sum = 0.0;
  for (final s in sessions) {
    final d = t - dayNo(s.at);
    if (d < 0 || d > 6) continue;
    // a session left open overnight is not 12 hours of lifting
    sum += sessionKcal(s.met ?? metOf(s.kind), kg, s.minutes.clamp(0, 240) / 60);
  }
  return sum / 7;
}

// ---------- days ----------

/// A calendar day as a whole number (the same for any time that day, no daylight-saving steps).
int dayNo(DateTime d) => DateTime.utc(d.year, d.month, d.day).millisecondsSinceEpoch ~/ 86400000;

/// The local midnight of a [dayNo].
DateTime dayOfNo(int n) {
  final u = DateTime.fromMillisecondsSinceEpoch(n * 86400000, isUtc: true);
  return DateTime(u.year, u.month, u.day);
}

/// 'YYYY-MM-DD' (the meal log's day key) for a date.
String ymd(DateTime d) => '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// One day's logged food total. [complete] false = the person marked the day as not fully logged.
class DayIntake {
  final DateTime day;
  final double kcal;
  final bool complete;
  const DayIntake(this.day, this.kcal, {this.complete = true});

  /// From the meal log's 'YYYY-MM-DD' key.
  factory DayIntake.ymd(String day, double kcal, {bool complete = true}) => DayIntake(DateTime.parse(day), kcal, complete: complete);

  /// Counts for the estimate: marked complete and not a stub of a day.
  bool get counts => complete && kcal.isFinite && kcal >= minDayKcal;
}

class WeighIn {
  final DateTime at;
  final double kg;
  const WeighIn(this.at, this.kg);
}

// ---------- the weight trend ----------

double _median(List<double> l) {
  final s = [...l]..sort();
  final n = s.length;
  return n.isOdd ? s[n ~/ 2] : (s[n ~/ 2 - 1] + s[n ~/ 2]) / 2;
}

/// Median of the slopes between every pair of points (kg a day). Needs 2 different days.
double _theilSen(List<int> t, List<double> w) {
  final slopes = <double>[];
  for (var i = 0; i < t.length; i++) {
    for (var j = i + 1; j < t.length; j++) {
      if (t[j] != t[i]) slopes.add((w[j] - w[i]) / (t[j] - t[i]));
    }
  }
  return slopes.isEmpty ? 0 : _median(slopes);
}

/// The smoothed weight at each weigh-in, oldest first (for charts): a moving average with
/// a = 0.1 a day, a weigh-in further than the clip from the trend counted as the clip.
List<WeighIn> trendWeights(List<WeighIn> weighIns) {
  final l = [for (final w in weighIns) if (w.kg.isFinite && w.kg > 0) w]..sort((a, b) => a.at.compareTo(b.at));
  final out = <WeighIn>[];
  double? trend;
  int? last;
  for (final w in l) {
    final d = dayNo(w.at);
    if (trend == null) {
      trend = w.kg;
    } else {
      final lim = math.min(clipKg, clipPart * trend);
      final diff = (w.kg - trend).clamp(-lim, lim);
      // days without a weigh-in carry the trend; the weigh-in after them counts for each of them
      final a = 1 - math.pow(1 - trendAlpha, math.max(1, d - last!)).toDouble();
      trend += a * diff;
    }
    last = d;
    out.add(WeighIn(w.at, trend));
  }
  return out;
}

// ---------- what the last 21 days say ----------

/// The window's figures, or why there are none yet.
class EnergyWindow {
  /// Days and weigh-in days that counted (an outlier left out is not counted).
  final int loggedDays, weighDays, weighSpanDays;

  /// Mean of the logged days only.
  final double meanIntake;

  /// kg a day (minus = losing).
  final double slopeKgPerDay;

  /// Weight at the middle of the window, on the line.
  final double midKg;

  /// meanIntake - slope x 7700: what the logs say maintenance is.
  final double observedKcal;

  /// How unsure the observed figure is (kcal, one spread), from how far the weigh-ins sit off the line.
  final double noiseKcal;
  const EnergyWindow({required this.loggedDays, required this.weighDays, required this.weighSpanDays, required this.meanIntake, required this.slopeKgPerDay, required this.midKg, required this.observedKcal, required this.noiseKcal});

  /// % of body weight a week (minus = losing).
  double get pctPerWeek => midKg <= 0 ? 0 : slopeKgPerDay * 7 / midKg * 100;
}

class _Logs {
  final Map<int, double> intake = {}; // only days that count
  final Map<int, double> weight = {}; // one figure a day (the mean of that day's weigh-ins)
  _Logs(List<DayIntake> days, List<WeighIn> weighIns) {
    // a day given twice: the later one in the list counts
    final all = <int, DayIntake>{for (final d in days) dayNo(d.day): d};
    for (final e in all.entries) {
      if (e.value.counts) intake[e.key] = e.value.kcal;
    }
    final sum = <int, double>{}, n = <int, int>{};
    for (final w in weighIns) {
      if (!w.kg.isFinite || w.kg <= 0) continue;
      final d = dayNo(w.at);
      sum[d] = (sum[d] ?? 0) + w.kg;
      n[d] = (n[d] ?? 0) + 1;
    }
    for (final d in sum.keys) {
      weight[d] = sum[d]! / n[d]!;
    }
  }

  int? get firstDay {
    int? f;
    for (final d in intake.keys) {
      if (f == null || d < f) f = d;
    }
    return f;
  }

  /// Food: the 21 whole days before [today] (today is not over yet). Weigh-ins: those days and today.
  EnergyWindow? window(int today) {
    final from = today - windowDays;
    var kcal = 0.0, logged = 0;
    for (var d = from; d < today; d++) {
      final v = intake[d];
      if (v == null) continue;
      kcal += v;
      logged++;
    }
    var t = <int>[];
    final w = <double>[];
    for (var d = from; d <= today; d++) {
      final v = weight[d];
      if (v == null) continue;
      t.add(d);
      w.add(v);
    }
    if (logged < minLoggedDays || t.length < minWeighDays || t.last - t.first < minWeighSpanDays) return null;
    // a first line through the raw weigh-ins; one further from it than the clip is an outlier (a
    // typo, a scale on carpet): left out when enough weigh-ins remain, else pulled back to the clip
    final n = t.length;
    final b0 = _theilSen(t, w);
    final a0 = _median([for (var i = 0; i < n; i++) w[i] - b0 * t[i]]);
    final lim = math.min(clipKg, clipPart * _median(w));
    final keep = [for (var i = 0; i < n; i++) if ((w[i] - a0 - b0 * t[i]).abs() <= lim) i];
    final List<double> c;
    if (keep.length < n && keep.length >= minWeighDays && t[keep.last] - t[keep.first] >= minWeighSpanDays) {
      c = [for (final i in keep) w[i]];
      t = [for (final i in keep) t[i]];
    } else {
      c = [
        for (var i = 0; i < n; i++)
          () {
            final fit = a0 + b0 * t[i];
            return fit + (w[i] - fit).clamp(-lim, lim);
          }()
      ];
    }
    final slope = _theilSen(t, c);
    final a = _median([for (var i = 0; i < t.length; i++) c[i] - slope * t[i]]);
    final mid = from + windowDays / 2;
    // spread of the weigh-ins around the line (median distance x 1.4826 = one standard spread)
    final spread = 1.4826 * _median([for (var i = 0; i < t.length; i++) (c[i] - a - slope * t[i]).abs()]);
    final tm = t.reduce((x, y) => x + y) / t.length;
    final sxx = t.fold<double>(0, (s, x) => s + (x - tm) * (x - tm));
    final mean = kcal / logged;
    return EnergyWindow(
      loggedDays: logged,
      weighDays: t.length,
      weighSpanDays: t.last - t.first,
      meanIntake: mean,
      slopeKgPerDay: slope,
      midKg: a + slope * mid,
      observedKcal: mean - slope * kcalPerKg,
      noiseKcal: sxx <= 0 ? 0 : spread / math.sqrt(sxx) * kcalPerKg,
    );
  }
}

/// The last 21 days' figures as of [today]; null = not enough data yet (see the minimums above).
EnergyWindow? energyWindow(List<DayIntake> intake, List<WeighIn> weighIns, {required DateTime today}) => _Logs(intake, weighIns).window(dayNo(today));

// ---------- the estimate learnt from the logs ----------

/// The maintenance estimate from the logs. Keep it (toJson) and hand it back as `previous`.
class MaintenanceEstimate {
  final double kcal;

  /// The day ([dayNo]) of the last weekly update.
  final int day;

  /// How many weekly updates so far.
  final int updates;

  /// What the window said at the last update, and how unsure that was.
  final double observedKcal, noiseKcal;

  /// The logs and the weight gave a figure outside 1.1-2.5 x resting: it was held at that edge.
  final bool logsDisagree;
  const MaintenanceEstimate({required this.kcal, required this.day, required this.updates, required this.observedKcal, this.noiseKcal = 0, this.logsDisagree = false});

  DateTime get updated => dayOfNo(day);

  /// "likely lo-hi", rounded to 50: at least 100 either side.
  (int lo, int hi) get range {
    final r = math.max(100.0, noiseKcal.isFinite ? noiseKcal / 2 : 100.0).clamp(100.0, 400.0);
    return (((kcal - r) / 50).round() * 50, ((kcal + r) / 50).round() * 50);
  }

  /// "about 2,600 kcal (likely 2,450-2,750)", or the plain line when the logs and weight don't line up.
  String get words {
    if (logsDisagree) return 'Your logs and weight don\'t line up yet; check for missed foods or scale problems. Using about ${fmtKcal(roundKcal(kcal))} kcal for now.';
    final (lo, hi) = range;
    return 'about ${fmtKcal(roundKcal(kcal))} kcal (likely ${fmtKcal(lo)}-${fmtKcal(hi)})';
  }

  Map<String, dynamic> toJson() => {'kcal': kcal, 'day': day, 'n': updates, 'obs': observedKcal, 'noise': noiseKcal, if (logsDisagree) 'off': true};

  static MaintenanceEstimate? fromJson(Object? j) {
    if (j is! Map) return null;
    final kcal = j['kcal'], day = j['day'];
    if (kcal is! num || day is! num || !kcal.isFinite || kcal <= 0) return null;
    final n = j['n'], obs = j['obs'], noise = j['noise'];
    return MaintenanceEstimate(
      kcal: kcal.toDouble(),
      day: day.toInt(),
      updates: n is num ? n.toInt() : 1,
      observedKcal: obs is num ? obs.toDouble() : kcal.toDouble(),
      noiseKcal: noise is num ? noise.toDouble() : 0,
      logsDisagree: j['off'] == true,
    );
  }
}

MaintenanceEstimate? _step(_Logs logs, int today, double formulaKcal, double bmr, MaintenanceEstimate? previous) {
  if (previous != null && today - previous.day < 7) return previous;
  final w = logs.window(today);
  if (w == null) return previous;
  final obs = w.observedKcal.clamp(bmr * 1.1, bmr * 2.5).toDouble();
  final base = previous?.kcal ?? formulaKcal;
  final k = (previous?.updates ?? 0) < 4 ? 0.25 : 0.15;
  final move = (k * (obs - base)).clamp(-maxWeeklyMoveKcal, maxWeeklyMoveKcal);
  return MaintenanceEstimate(
    kcal: base + move,
    day: today,
    updates: (previous?.updates ?? 0) + 1,
    observedKcal: w.observedKcal,
    noiseKcal: w.noiseKcal,
    logsDisagree: obs != w.observedKcal,
  );
}

/// One step of the estimate, as of [today]. Call it as often as you like: it changes at most once
/// in 7 days, and then by at most 150 kcal.
///  - null: no estimate yet (not enough data and no [previous]): use the formula figure.
///  - [previous] comes back unchanged when a week has not passed or the window has too little data.
/// [formulaKcal] (resting x activity + training) is where the first step starts; [restingKcal] sets
/// the sanity range.
MaintenanceEstimate? adaptiveMaintenance(List<DayIntake> intake, List<WeighIn> weighIns, {required DateTime today, required double formulaKcal, required double restingKcal, MaintenanceEstimate? previous}) =>
    _step(_Logs(intake, weighIns), dayNo(today), formulaKcal, restingKcal, previous);

/// The same estimate with nothing kept between calls: walks the whole log from its first day to
/// [today], one step a week. The same logs always give the same figure.
MaintenanceEstimate? replayMaintenance(List<DayIntake> intake, List<WeighIn> weighIns, {required DateTime today, required double formulaKcal, required double restingKcal}) {
  final logs = _Logs(intake, weighIns);
  final first = logs.firstDay, end = dayNo(today);
  if (first == null) return null;
  MaintenanceEstimate? est;
  var d = first + minLoggedDays;
  while (d <= end) {
    final next = _step(logs, d, formulaKcal, restingKcal, est);
    if (!identical(next, est) && next != null) {
      est = next;
      d += 7;
    } else {
      d++;
    }
  }
  return est;
}

// ---------- goals ----------

enum MealGoal { lose, keep, gain }

const mealGoalLabel = {MealGoal.lose: 'Lose weight', MealGoal.keep: 'Keep my weight', MealGoal.gain: 'Gain weight'};

enum TrainingAge { beginner, intermediate, advanced }

/// From the profile's experience: 'new' | 'some' | 'years'.
TrainingAge trainingAgeOf(String? experience) => switch (experience) { 'new' => TrainingAge.beginner, 'years' => TrainingAge.advanced, _ => TrainingAge.intermediate };

/// The rates on offer (% of body weight a week) and the one picked at first.
({double min, double max, double normal}) rateRange(MealGoal goal, TrainingAge age) => switch ((goal, age)) {
      (MealGoal.keep, _) => (min: 0.0, max: 0.0, normal: 0.0),
      (MealGoal.lose, _) => (min: 0.25, max: 1.0, normal: 0.5),
      (MealGoal.gain, TrainingAge.beginner) => (min: 0.25, max: 0.5, normal: 0.35),
      (MealGoal.gain, TrainingAge.intermediate) => (min: 0.15, max: 0.35, normal: 0.25),
      (MealGoal.gain, TrainingAge.advanced) => (min: 0.1, max: 0.2, normal: 0.15),
    };

/// [ratePct] held inside the goal's range; null or not a number = the usual rate.
double clampRate(MealGoal goal, TrainingAge age, double? ratePct) {
  final r = rateRange(goal, age);
  if (ratePct == null || !ratePct.isFinite) return r.normal;
  return ratePct.abs().clamp(r.min, r.max).toDouble();
}

/// kcal a day that a rate (% of body weight a week) stands for.
double rateKcal(double ratePct, double kg) => ratePct / 100 * kg * kcalPerKg / 7;

/// "0.4 kg a week" / "0.9 lb a week" (stone users read pounds).
String rateWords(double ratePct, double kg, BodyUnit unit) => '${fmtBodyChange(ratePct.abs() / 100 * kg, unit)} a week';

// ---------- inputs ----------

/// Everything the maths needs about the person, in kg and cm. The UI fills it from the profile,
/// the newest weigh-in, the activity setting, the logged sessions and the estimate from the logs.
class NutritionInputs {
  final double? kg;
  final double? heightCm;
  final int? age;

  /// 'm' | 'f' | null (null = the average equation).
  final String? sex;

  /// Body fat %, only when the person knows it: switches the resting estimate to Katch-McArdle.
  final double? fatPct;
  final LifeActivity activity;
  final TrainingAge trainingAge;

  /// From [trainingKcal].
  final double trainingKcalPerDay;

  /// From [adaptiveMaintenance] / [replayMaintenance]; null = use the formula.
  final double? adaptiveKcal;

  /// The profile's careful mode: 'pregnant' | 'postpartum' | null.
  final String? pregnancy;

  /// 1-3 when pregnant and known.
  final int? trimester;
  final bool breastfeeding;

  /// Months since the birth, when known (breastfeeding: 0-6 and 7-12 differ).
  final int? monthsSinceBirth;

  /// The person's own protein pick in g/kg; held to the allowed range.
  final double? proteinPerKg;

  /// The newest logged body fat % (M5): only for the lean-mass protein while losing; the resting
  /// estimate stays as it is unless [fatPct] is fed in.
  final double? loggedFatPct;

  const NutritionInputs({
    this.kg,
    this.heightCm,
    this.age,
    this.sex,
    this.fatPct,
    this.activity = LifeActivity.sedentary,
    this.trainingAge = TrainingAge.intermediate,
    this.trainingKcalPerDay = 0,
    this.adaptiveKcal,
    this.pregnancy,
    this.trimester,
    this.breastfeeding = false,
    this.monthsSinceBirth,
    this.proteinPerKg,
    this.loggedFatPct,
  });

  /// From what the person typed in their own units: [weight] in [bodyUnit] (stone as a decimal,
  /// or use parseBody first), [height] in cm ([lenUnit] kg) or inches ([lenUnit] lb).
  factory NutritionInputs.inUnits({
    double? weight,
    BodyUnit bodyUnit = BodyUnit.kg,
    double? height,
    Unit lenUnit = Unit.kg,
    int? age,
    String? sex,
    double? fatPct,
    LifeActivity activity = LifeActivity.sedentary,
    TrainingAge trainingAge = TrainingAge.intermediate,
    double trainingKcalPerDay = 0,
    double? adaptiveKcal,
    String? pregnancy,
    int? trimester,
    bool breastfeeding = false,
    int? monthsSinceBirth,
    double? proteinPerKg,
  }) =>
      NutritionInputs(
        kg: weight == null ? null : fromBody(weight, bodyUnit),
        heightCm: height == null ? null : fromLen(height, lenUnit),
        age: age,
        sex: sex,
        fatPct: fatPct,
        activity: activity,
        trainingAge: trainingAge,
        trainingKcalPerDay: trainingKcalPerDay,
        adaptiveKcal: adaptiveKcal,
        pregnancy: pregnancy,
        trimester: trimester,
        breastfeeding: breastfeeding,
        monthsSinceBirth: monthsSinceBirth,
        proteinPerKg: proteinPerKg,
      );

  bool get careful => pregnancy == 'pregnant' || pregnancy == 'postpartum';
  bool get _kgOk => kg != null && kg!.isFinite && kg! >= 2 && kg! <= 400;
  bool get _heightOk => heightCm != null && heightCm!.isFinite && heightCm! >= 40 && heightCm! <= 250;
  bool get _ageOk => age != null && age! > 0 && age! <= 120;
  bool get _fatOk => fatPct != null && fatPct!.isFinite && fatPct! >= 3 && fatPct! <= 60;

  /// The body fat % for the lean-mass protein: [fatPct], else [loggedFatPct]; null when neither
  /// is a body fat % (3-60).
  double? get leanFatPct {
    for (final v in [fatPct, loggedFatPct]) {
      if (v != null && v.isFinite && v >= 3 && v <= 60) return v;
    }
    return null;
  }

  /// What is still to ask for: 'weight', 'height', 'age'.
  List<String> get missing => [if (!_kgOk) 'weight', if (!_heightOk) 'height', if (!_ageOk) 'age'];

  double? get bmi => _kgOk && _heightOk ? bmiOf(kg!, heightCm!) : null;

  /// Resting kcal a day: Katch-McArdle with a body fat %, else Mifflin-St Jeor. Null while
  /// something is [missing].
  double? get restingKcal {
    if (missing.isNotEmpty) return null;
    return _fatOk ? bmrKatch(kg!, fatPct!) : bmrMifflin(kg!, heightCm!, age!, sexEqOf(sex));
  }

  /// Resting x life outside the gym + training. Null while something is [missing].
  double? get formulaKcal {
    final r = restingKcal;
    return r == null ? null : r * activityFactor(activity) + math.max(0, trainingKcalPerDay.isFinite ? trainingKcalPerDay : 0);
  }

  /// kcal added in careful mode (research 5.2). Unknown trimester, or not breastfeeding: 0.
  int get carefulExtraKcal {
    if (pregnancy == 'pregnant') return switch (trimester) { 2 => 340, 3 => 452, _ => 0 };
    if (pregnancy == 'postpartum' && breastfeeding) {
      final m = monthsSinceBirth ?? 0;
      return m <= 6 ? 330 : (m <= 12 ? 400 : 0);
    }
    return 0;
  }
}

// ---------- targets ----------

enum TargetStatus {
  ok,

  /// Something to ask first: see [NutritionTargets.missing].
  needMore,
}

/// Which rule held the target back. [noDeficit]: "lose" with the floor at or above maintenance,
/// so the target is maintenance (no calorie gap is possible).
enum TargetLimit { none, floor, deficitCap, surplusCap, noDeficit }

class NutritionTargets {
  final TargetStatus status;
  final List<String> missing;

  /// The goal in use (a refused "lose" becomes keep) and its planned rate, % a week, never minus.
  final MealGoal goal;
  final double ratePct;

  /// kcal a day, rounded to 10; grams rounded to 5. Null unless [status] is ok.
  final int? kcal, proteinG, carbsG, fatG;
  final int? maintenanceKcal, restingKcal;

  /// The lowest day target the app sets ([kcalFloor], rounded up to 10): a rest day of a
  /// training-day split never goes under it.
  final int? floorKcal;

  /// The weight protein is counted on (see [proteinKg]), kg: the per-meal protein uses it.
  final double? proteinKgRef;

  /// The carb floor the macros kept, g (see [carbFloorG]): a rest day's carbs never go under it.
  final int? carbFloor;

  /// The maintenance figure came from the logs, not the formula.
  final bool adaptive;
  final TargetLimit limit;

  /// The rate the target stands for after floors and caps: % a week, minus = losing.
  final double plannedPctPerWeek;

  /// kcal added by careful mode (already inside [kcal]).
  final int extraKcal;
  final bool careful;

  /// "Lose" was asked for and refused (BMI under 18.5, or careful mode).
  final bool loseRefused;

  /// Plain lines to show with the targets.
  final List<String> notes;

  const NutritionTargets({
    required this.status,
    this.missing = const [],
    this.goal = MealGoal.keep,
    this.ratePct = 0,
    this.kcal,
    this.proteinG,
    this.carbsG,
    this.fatG,
    this.maintenanceKcal,
    this.restingKcal,
    this.floorKcal,
    this.proteinKgRef,
    this.carbFloor,
    this.adaptive = false,
    this.limit = TargetLimit.none,
    this.plannedPctPerWeek = 0,
    this.extraKcal = 0,
    this.careful = false,
    this.loseRefused = false,
    this.notes = const [],
  });

  bool get ok => status == TargetStatus.ok;

  /// Protein to aim for at each meal, g (rounded to 5), or null without targets. A plain fill on
  /// each meal header; never a "too much".
  int? get mealProteinG => ok && proteinKgRef != null ? mealProteinFor(proteinKgRef!) : null;
}

/// Protein per meal for a protein weight of [refKg] (see [proteinKg]): 0.4 g/kg, rounded to 5, at
/// least 10 g.
int mealProteinFor(double refKg) => refKg.isFinite && refKg > 0 ? math.max(10, _round5(mealProteinPerKg * refKg)) : 10;

int roundKcal(double v) => (v / 10).round() * 10;
int _round5(double v) => (v / 5).round() * 5;

/// "2,350".
String fmtKcal(int v) {
  final s = v.abs().toString();
  final b = StringBuffer(v < 0 ? '-' : '');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return b.toString();
}

/// The kcal floor: the higher of the resting estimate and 1200 (women) / 1500 (men) / 1350.
double kcalFloor(double restingKcal, SexEq sex) => math.max(restingKcal, switch (sex) { SexEq.female => 1200.0, SexEq.male => 1500.0, SexEq.average => 1350.0 });

/// Protein in g per kg for a goal: 1.8 keeping or gaining; losing 2.0, 2.2 above 0.5 % a week.
/// [own] (the person's pick) is held to 1.6-2.2 (2.0-2.2 losing; at most 2.0 in careful mode).
double proteinPerKgFor(MealGoal goal, double ratePct, {bool careful = false, double? own}) {
  final lo = goal == MealGoal.lose && !careful ? 2.0 : proteinMin;
  final hi = careful ? 2.0 : proteinMax;
  if (own != null && own.isFinite) return own.clamp(lo, hi).toDouble();
  if (goal == MealGoal.lose && !careful) return ratePct > 0.5 ? 2.2 : 2.0;
  return 1.8;
}

/// The weight protein is counted on: body weight, or the weight at BMI 25 when BMI is over 30.
double proteinKg(double kg, double heightCm) => bmiOf(kg, heightCm) > 30 ? 25 * math.pow(heightCm / 100, 2).toDouble() : kg;

/// The carb floor, g: 2 g/kg of the protein weight [ref] when [kcal] leave that much after
/// [proteinG] and the fat minimum [fatMinG]; less when they don't, never under 50 g (M5).
double carbFloorG(int kcal, double ref, double proteinG, double fatMinG) {
  final room = (kcal - 4 * proteinG - 9 * fatMinG) / 4;
  return math.max(minCarbsG, math.min(carbFloorPerKg * ref, room));
}

/// Grams for a kcal target: protein by body weight, fat 25 % of kcal (never under 0.6 g/kg nor
/// 20 % of kcal), carbs the rest. Grams are rounded to 5, so 4P + 4C + 9F is within 10 of [kcal].
/// [proteinG] (grams) replaces the g/kg rule when given (the lean-mass rule; still at least
/// 1.6 g/kg).
({int proteinG, int carbsG, int fatG}) macrosFor(int kcal, {required double kg, required double heightCm, required double proteinPerKg, double? proteinG}) {
  final ref = proteinKg(kg, heightCm);
  final pMin = proteinMin * ref;
  final fMin = math.max(fatMinPerKg * kg, fatMinPart * kcal / 9);
  var p = math.max(proteinG ?? proteinPerKg * ref, pMin);
  var f = math.max(fatDefaultPart * kcal / 9, fMin);
  // too little left for carbs: fat gives way first, down to its minimum, then protein down to 1.6 g/kg
  final cMin = carbFloorG(kcal, ref, p, fMin);
  if (kcal - 4 * p - 9 * f < 4 * cMin) f = math.max(fMin, (kcal - 4 * p - 4 * cMin) / 9);
  if (kcal - 4 * p - 9 * f < 0) p = math.max(pMin, (kcal - 9 * f) / 4);
  var pg = _round5(p), fg = _round5(f);
  if (pg < pMin - 1e-9) pg += 5;
  if (fg < fMin - 1e-9) fg += 5;
  final cg = _round5(math.max(0, (kcal - 4 * pg - 9 * fg) / 4));
  return (proteinG: pg, carbsG: cg, fatG: fg);
}

const _rangeWords = 'This app doesn\'t set goals in that range. Your target is set to keep your weight steady.';
const _carefulWords = 'General guide; your midwife or doctor may advise differently.';
const _carefulLoseWords = 'Gradual weight change after birth is common; ask your health visitor or doctor before aiming to lose.';
const _carefulGoalWords = 'While careful mode is on, the target stays at keeping your weight steady.';
const _noSexWords = 'No sex is set, so the estimate uses the middle of the two equations.';
const _noDeficitWords = 'No calorie gap is possible here: the lowest target this app sets is not below your maintenance estimate, so your target is set to maintenance.';

/// The plain line for a loss rate above 0.7 % a week (M5).
const fastLossWords = 'At this pace some muscle may go with the fat; a slower pace keeps more of it.';

/// The day's targets for [i] and a goal. [ratePct] is % of body weight a week (null = the usual
/// rate for the goal and training age); it is held inside the goal's range.
/// Every age gets numbers; careful mode and BMI under 18.5 refuse "lose".
NutritionTargets targetsFor(NutritionInputs i, MealGoal goal, {double? ratePct}) {
  if (i.missing.isNotEmpty) return NutritionTargets(status: TargetStatus.needMore, missing: i.missing, goal: goal);

  final kg = i.kg!, cm = i.heightCm!;
  final sex = sexEqOf(i.sex);
  final resting = i.restingKcal!;
  final notes = <String>[];
  final careful = i.careful;

  var g = goal;
  var loseRefused = false;
  if (careful) {
    if (goal == MealGoal.lose) {
      loseRefused = true;
      notes.add(i.pregnancy == 'postpartum' ? _carefulLoseWords : _carefulGoalWords);
    } else if (goal == MealGoal.gain) {
      notes.add(_carefulGoalWords);
    }
    g = MealGoal.keep;
  } else if (goal == MealGoal.lose && bmiOf(kg, cm) < loseBmiFloor) {
    loseRefused = true;
    g = MealGoal.keep;
    notes.add(_rangeWords);
  }
  final rate = clampRate(g, i.trainingAge, ratePct);

  // careful mode: weight is meant to change, so the logs' estimate would read it as overeating
  final a = i.adaptiveKcal;
  final useAdaptive = !careful && a != null && a.isFinite && a > 0;
  final tdee = useAdaptive ? a : i.formulaKcal!;
  final extra = careful ? i.carefulExtraKcal : 0;

  final floor = kcalFloor(resting, sex);
  var limit = TargetLimit.none;
  var target = tdee + extra + switch (g) { MealGoal.lose => -rateKcal(rate, kg), MealGoal.gain => rateKcal(rate, kg), MealGoal.keep => 0.0 };
  if (g == MealGoal.lose && target < tdee * (1 - maxDeficitPart)) {
    target = tdee * (1 - maxDeficitPart);
    limit = TargetLimit.deficitCap;
  }
  if (g == MealGoal.gain && target > tdee * (1 + maxSurplusPart)) {
    target = tdee * (1 + maxSurplusPart);
    limit = TargetLimit.surplusCap;
  }
  // "lose" with the floor at or above maintenance: the floor would be a surplus, so no gap is
  // possible and the target is maintenance (never under the resting estimate)
  final noDeficit = g == MealGoal.lose && floor >= tdee;
  int kcal;
  if (noDeficit) {
    limit = TargetLimit.noDeficit;
    kcal = roundKcal(math.max(tdee, resting));
    if (kcal < resting - 1e-9) kcal += 10;
  } else {
    if (target < floor) {
      target = floor;
      limit = TargetLimit.floor;
    }
    kcal = roundKcal(target);
    if (kcal < floor - 1e-9) kcal += 10; // rounding never takes it under the floor
  }
  if (careful && kcal < roundKcal(tdee)) kcal = roundKcal(tdee); // nor into a deficit in careful mode

  switch (limit) {
    case TargetLimit.noDeficit:
      notes.add(_noDeficitWords);
    case TargetLimit.floor:
      notes.add('We set your target to ${fmtKcal(kcal)} because going lower isn\'t something this app supports.${g == MealGoal.lose ? ' Your rate will be slower.' : ''}');
    case TargetLimit.deficitCap:
      notes.add('We set your target to ${fmtKcal(kcal)}: this app keeps the gap to a quarter of your maintenance estimate. Your rate will be slower.');
    case TargetLimit.surplusCap:
      notes.add('We set your target to ${fmtKcal(kcal)}: this app keeps the extra to a fifth of your maintenance estimate. Your rate will be slower.');
    case TargetLimit.none:
  }
  if (g == MealGoal.lose && rate > fastLossPct + 1e-9) notes.add(fastLossWords);
  if (careful) notes.add(_carefulWords);
  if (sex == SexEq.average && !(i._fatOk)) notes.add(_noSexWords);

  final ppk = proteinPerKgFor(g, rate, careful: careful, own: i.proteinPerKg);
  final ref = proteinKg(kg, cm);
  // losing with a body fat % known (not careful, no own pick): ~2.6 g per kg of lean mass, never
  // under the goal's rule, at most 2.4 g/kg of the protein weight
  final fat = i.leanFatPct;
  final lean = g == MealGoal.lose && !careful && i.proteinPerKg == null && fat != null
      ? math.min(leanProteinCapPerKg * ref, math.max(ppk * ref, leanProteinPerKg * kg * (1 - fat / 100)))
      : null;
  final m = macrosFor(kcal, kg: kg, heightCm: cm, proteinPerKg: ppk, proteinG: lean);
  final fMin = math.max(fatMinPerKg * kg, fatMinPart * kcal / 9);
  var floorKcal = roundKcal(floor);
  if (floorKcal < floor - 1e-9) floorKcal += 10;
  return NutritionTargets(
    status: TargetStatus.ok,
    goal: g,
    ratePct: rate,
    kcal: kcal,
    proteinG: m.proteinG,
    carbsG: m.carbsG,
    fatG: m.fatG,
    maintenanceKcal: roundKcal(tdee),
    restingKcal: roundKcal(resting),
    floorKcal: floorKcal,
    proteinKgRef: ref,
    carbFloor: carbFloorG(kcal, ref, m.proteinG.toDouble(), fMin).ceil(),
    adaptive: useAdaptive,
    limit: limit,
    plannedPctPerWeek: g == MealGoal.keep ? 0 : (kcal - extra - tdee) * 7 / kcalPerKg / kg * 100,
    extraKcal: extra,
    careful: careful,
    loseRefused: loseRefused,
    notes: notes,
  );
}

// ---------- training-day / rest-day targets (M5) ----------

/// The training-day and rest-day numbers for targets [t] with [trainDays] plan days a week, or null
/// (no targets, careful mode, no plan days or every day one, or no room for a split).
/// Training days get [splitGapPart] of the day's kcal more than rest days, all of it carbs;
/// protein and fat stay. The week's total stays the day target x 7 (within rounding), so the
/// estimate from the logs stays valid. A rest day never goes under [NutritionTargets.floorKcal]
/// nor its carbs under [NutritionTargets.carbFloor]; a training day's carbs stay within the
/// target limit (1,000 g).
({int trainKcal, int trainCarbs, int restKcal, int restCarbs})? daySplitFor(NutritionTargets t, int trainDays) {
  if (!t.ok || t.careful || trainDays < 1 || trainDays > 6) return null;
  final base = t.kcal!, carbs = t.carbsG!;
  final n = trainDays, r = 7 - n;
  final floorKcal = t.floorKcal ?? 0, carbFloor = t.carbFloor ?? minCarbsG.ceil();
  // the rest-day drop: its share of the gap, held by the floor, the carb floor and the 1,000 g limit
  final drop = [splitGapPart * base * n / 7, (base - floorKcal).toDouble(), 4.0 * (carbs - carbFloor), 4.0 * (1000 - carbs) * n / r].reduce(math.min);
  final restDrop = (drop / 10).floor() * 10; // to 10, rounded down: never under the floors
  if (restDrop < 10) return null;
  final trainAdd = roundKcal(restDrop * r / n); // n x add = r x drop: the week stays the same
  if (trainAdd < 10) return null;
  var restCarbs = _round5(carbs - restDrop / 4);
  if (restCarbs < carbFloor) restCarbs += 5;
  final trainCarbs = math.min(1000, _round5(carbs + trainAdd / 4));
  return (trainKcal: base + trainAdd, trainCarbs: trainCarbs, restKcal: base - restDrop, restCarbs: restCarbs);
}

/// Words for a day's kind: "a training day" / "a rest day".
String dayKindWords(String? kind) => switch (kind) { 'train' => 'a training day', 'rest' => 'a rest day', _ => '' };

// ---------- on track ----------

enum OnTrackState {
  /// Careful mode or no targets: nothing is judged; [OnTrack.words] may be empty.
  notShown,
  notEnoughData,
  onTrack,
  slower,
  faster,

  /// Keeping: the weight is edging up / down.
  edgingUp,
  edgingDown,

  /// The weight is on plan though the logged food is far from the target.
  logsDisagree,
}

class OnTrack {
  final OnTrackState state;

  /// Plain words for the person. Never a judgement, never a medical claim.
  final String words;

  /// The trend's rate, % of body weight a week (minus = losing): the gauge's needle.
  final double? actualPctPerWeek;

  /// The plan's rate, the same way round: the gauge's goal mark.
  final double plannedPctPerWeek;

  /// A new target to offer with one tap (only when it differs from the one in use).
  final int? suggestedKcal;
  const OnTrack(this.state, this.words, {this.actualPctPerWeek, this.plannedPctPerWeek = 0, this.suggestedKcal});
}

/// Half-width of "on track", % a week: 0.15; 0.1 for keep and for an advanced gain.
double onTrackBand(MealGoal goal, TrainingAge age) => goal == MealGoal.keep || (goal == MealGoal.gain && age == TrainingAge.advanced) ? 0.1 : 0.15;

const _notEnoughWords = 'Keep logging. We\'ll show how you\'re doing after about two weeks of entries and a few weigh-ins.';

/// How the last 21 days sit against the plan.
///  - [targets]: fresh from [targetsFor] (with the newest estimate from the logs).
///  - [window]: from [energyWindow]; null = not enough data.
///  - [currentKcal]: the target the person is on now; when the fresh one differs by 50 kcal or
///    more and the weight is off the plan, the words offer it.
///  - [hideNumbers]: the "hide numbers" mode: the same words without any figure.
OnTrack onTrack({required NutritionTargets targets, required TrainingAge trainingAge, EnergyWindow? window, int? currentKcal, bool hideNumbers = false}) {
  if (!targets.ok || targets.careful) return const OnTrack(OnTrackState.notShown, '');
  final plan = targets.plannedPctPerWeek;
  if (window == null) return OnTrack(OnTrackState.notEnoughData, _notEnoughWords, plannedPctPerWeek: plan);

  final actual = window.pctPerWeek;
  final band = onTrackBand(targets.goal, trainingAge);
  final off = actual - plan;
  final fresh = targets.kcal!;
  final now = currentKcal ?? fresh;
  final suggest = (fresh - now).abs() >= 50 ? fresh : null;
  String offer(String lead) {
    if (suggest == null) return '$lead The estimate keeps adjusting as you log.';
    if (hideNumbers) return '$lead A new suggested target is ready if you want it.';
    return '$lead Your new suggested target is ${fmtKcal(suggest)} (was ${fmtKcal(now)}).';
  }

  OnTrack out(OnTrackState s, String words, {bool withSuggest = true}) => OnTrack(s, words, actualPctPerWeek: actual, plannedPctPerWeek: plan, suggestedKcal: withSuggest ? suggest : null);

  if (off.abs() <= band) {
    final gap = window.meanIntake - now;
    if (gap.abs() > 0.15 * now) {
      return out(
          OnTrackState.logsDisagree,
          gap < 0
              ? 'Your weight is on plan even though logged food is below target. Some foods may not be logged; that\'s fine, the estimate adjusts.'
              : 'Your weight is on plan even though logged food is above target. Your body may be using more than the first estimate; the estimate adjusts.');
    }
    return out(OnTrackState.onTrack, 'Right where you planned. Nothing to change.', withSuggest: false);
  }
  switch (targets.goal) {
    case MealGoal.keep:
      return off > 0
          ? out(OnTrackState.edgingUp, offer('Your weight is edging up while the plan is to hold steady.'))
          : out(OnTrackState.edgingDown, offer('Your weight is edging down while the plan is to hold steady.'));
    case MealGoal.lose:
      // plan is minus: above it = losing more slowly (or not at all)
      return off > 0
          ? out(OnTrackState.slower, offer(actual > band ? 'Your weight is moving up while the plan is to lose slowly.' : 'Your weight is changing more slowly than planned.'))
          : out(OnTrackState.faster, offer('Your weight is changing faster than planned. A bit more food would bring you back to your chosen pace.'));
    case MealGoal.gain:
      return off < 0
          ? out(OnTrackState.slower, offer(actual < -band ? 'Your weight is moving down while the plan is to gain slowly.' : 'Your weight is changing more slowly than planned.'))
          : out(OnTrackState.faster, offer('Your weight is changing faster than planned. A bit less food would bring you back to your chosen pace.'));
  }
}
