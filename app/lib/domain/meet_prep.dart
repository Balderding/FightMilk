import 'program.dart';
import 'programs.dart';
import 'units.dart';

/// Count back from a meet date (wave 2 B13): an opt-in program built for the weeks left, with a
/// strength block, a peaking block, a taper and the meet week, plus attempt picks.
///
/// Counting back from the meet:
/// - meet week: light openers early in the week, then rest until the meet;
/// - taper (1 week): a heavy single at about 90%, little else;
/// - peak (up to 3 weeks): heavy triples, doubles and singles, 85% climbing to 95%;
/// - strength (the weeks before): sets of 6 to 4 at 70-82.5%, a little heavier each week.
/// Percentages are of the 1-rep max (the program asks for it, or works it out from a recent set).
/// Our own layout in the common peaking style; not any named program.

const meetLifts = ['back_squat', 'bench_press', 'deadlift'];

/// Weeks a meet program can have: fewer than 3 is too close to peak, more than 16 is too far.
const meetMinWeeks = 3, meetMaxWeeks = 16;

/// Whole weeks from [today] to the [meet] day (the meet's own week counts).
int weeksToMeet(DateTime today, DateTime meet) {
  final a = DateTime(today.year, today.month, today.day), b = DateTime(meet.year, meet.month, meet.day);
  final days = b.difference(a).inDays;
  return days < 0 ? 0 : days ~/ 7 + 1;
}

/// What each week is, first week first: 'strength', 'peak', 'taper', 'meet'. A meet under 3
/// weeks away gets only its last weeks (2: taper and meet week; 1 or a past date: the meet week),
/// so the meet week always lands on the meet (wave 3 A: before, the 95% single fell in the real
/// meet week and the openers a week after it).
List<String> meetPhases(int weeks) {
  final n = weeks.clamp(meetMinWeeks, meetMaxWeeks);
  final peak = (n - 2).clamp(1, 3);
  final all = [for (var i = 0; i < n - 2 - peak; i++) 'strength', for (var i = 0; i < peak; i++) 'peak', 'taper', 'meet'];
  return weeks < meetMinWeeks ? all.sublist(meetMinWeeks - weeks.clamp(1, meetMinWeeks)) : all;
}

const meetPhaseLabel = {
  'strength': 'Strength: sets of 6 to 4, a little heavier each week',
  'peak': 'Peak: heavy triples, doubles and singles',
  'taper': 'Taper: one heavy single, little else',
  'meet': 'Meet week: light openers, then rest',
};

/// The sets of the main lifts in one week: (heavy day, light day) for squat/bench, one for the
/// deadlift. [i] counts the weeks of this phase from 0, [of] how many it has.
({String heavy, String light, String dead}) _week(String phase, int i, int of) {
  switch (phase) {
    case 'strength':
      // 6s, then 5s, then 4s across the block; +2.5% a week, the last strength week at most 82.5%
      final third = of <= 1 ? 2 : (i * 3 ~/ of);
      final reps = 6 - third;
      final pct = 70 + 2.5 * (i < 5 ? i : 5); // climbs to 82.5% and stays there (it fell back to 72.5% after 6 weeks)
      final p = pct + (third * 2.5);
      return (heavy: '4x$reps@${_n(p.clamp(70, 82.5))}', light: '3x$reps@${_n((p - 10).clamp(60, 72.5))}', dead: '3x${reps - 1}@${_n(p.clamp(70, 82.5))}');
    case 'peak':
      // the last peak week is the heaviest: a single at 95%
      final k = of - 1 - i; // 0 = the week before the taper
      return switch (k) {
        0 => (heavy: '1x2@87.5 1x1@92.5 1x1@95', light: '2x3@75', dead: '1x2@85 1x1@92.5'),
        1 => (heavy: '1x3@85 2x2@90', light: '3x3@75', dead: '2x2@87.5'),
        _ => (heavy: '3x3@85', light: '3x4@72.5', dead: '2x3@82.5'),
      };
    case 'taper':
      return (heavy: '1x3@75 1x1@90 2x2@80', light: '2x3@65', dead: '1x2@75 1x1@87.5');
    default: // meet week: the openers, light
      return (heavy: '1x3@60 1x2@70 1x1@85', light: '', dead: '1x2@60 1x1@80');
  }
}

String _n(num v) => v == v.roundToDouble() ? '${v.round()}' : '$v';

/// The program for a meet [weeks] weeks away (3 days a week).
ProgramTemplate meetTemplate(int weeks) {
  final phases = meetPhases(weeks);
  final out = <List<TDay>>[];
  for (var w = 0; w < phases.length; w++) {
    final ph = phases[w];
    final i = phases.sublist(0, w).where((x) => x == ph).length, of = phases.where((x) => x == ph).length;
    final s = _week(ph, i, of);
    final acc = ph == 'strength';
    if (ph == 'meet') {
      out.add([
        TDay('Openers', [TItem('back_squat', s.heavy), TItem('bench_press', s.heavy), TItem('deadlift', s.dead)]),
        TDay('Loosen up', [TItem('bench_press', '2x3@55', tier: 'L', tmOf: 'bench_press')]),
      ]);
      continue;
    }
    out.add([
      TDay('Squat + bench', [TItem('back_squat', s.heavy), TItem('bench_press', s.light, tier: 'L', tmOf: 'bench_press'), if (acc) const TItem('barbell_row', '3x8-10')]),
      TDay('Deadlift + bench', [TItem('deadlift', s.dead), TItem('bench_press', s.heavy), if (acc) const TItem('pull_up', '3x6-10')]),
      if (ph != 'taper') TDay('Light squat + bench', [TItem('back_squat', s.light, tier: 'L', tmOf: 'back_squat'), TItem('bench_press', s.light, tier: 'L', tmOf: 'bench_press'), if (acc) const TItem('romanian_deadlift', '3x8')]),
    ]);
  }
  return ProgramTemplate(
    id: 'meet_prep',
    tmBasis: '1rm',
    name: 'Meet prep (${phases.length} weeks)',
    group: 'Powerlifting blocks',
    about: 'Counts back from your meet: ${phases.where((x) => x == 'strength').length} strength, ${phases.where((x) => x == 'peak').length} peak, 1 taper week and the meet week. Squat, bench and deadlift three days a week.',
    who: 'Lifters with a powerlifting meet or a test day on the calendar.',
    length: '${phases.length} weeks to the meet',
    level: 1,
    goals: const {'powerlifting', 'strength'},
    weeks: out,
    rules: const {'back_squat': LiftRule(kind: 'tm', inc: 1), 'bench_press': LiftRule(kind: 'tm', inc: 1), 'deadlift': LiftRule(kind: 'tm', inc: 1)},
    credit: 'Our own layout in the usual peaking style.',
  );
}

/// The three attempts from a 1-rep max: an opener you could triple on a bad day (about 91%), a
/// second near your best (about 96%) and a third just over it (about 101%). Rounded down to the
/// 2.5 kg a meet loads (the third rounded to the nearest), in kg.
({double opener, double second, double third}) attemptPicks(double max) {
  double down(double v) => (v / 2.5).floorToDouble() * 2.5;
  double near(double v) => (v / 2.5).roundToDouble() * 2.5;
  return (opener: down(max * 0.91), second: down(max * 0.96), third: near(max * 1.01));
}

/// "Opener 140 · second 147.5 · third 155 kg".
String attemptsText(double max, Unit u) {
  final a = attemptPicks(max);
  return 'Opener ${fmtWeight(a.opener, u)} · second ${fmtWeight(a.second, u)} · third ${fmtWeight(a.third, u)} ${unitLabel(u)}';
}
