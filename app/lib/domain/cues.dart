import 'units.dart';

/// Spoken cues in a workout (F370): short plain sentences for the phone's own offline voice.
/// The texts are English, so an English voice is picked (services/voice.dart).

/// "80 kilos" / "175 pounds".
String spokenWeight(String w, Unit u) => '$w ${u == Unit.kg ? 'kilos' : 'pounds'}';

/// "Bench press. Set 3 of 4, 80 kilos, 8 reps." [name] is said only when it is a new exercise.
String setCue({String? name, required int setNo, required int sets, String? weight, required String reps, bool timed = false}) {
  final unit = timed ? 'seconds' : (reps == '1' ? 'rep' : 'reps');
  return '${name == null ? '' : '$name. '}Set $setNo of $sets${weight == null ? '' : ', $weight'}, $reps $unit.';
}

/// Said when the rest runs out: what comes next.
String restOverCue(String next) => next.isEmpty ? 'Rest over.' : 'Rest over. $next';

const thirtyLeftCue = '30 seconds left.';
const workoutDoneCue = 'Workout done. Well done.';

/// The "30 seconds left" cue: once, as the timer passes 30 s, and only on a rest longer than 45 s
/// (on a short rest it would be said almost straight after the set).
bool sayThirtyNow(Duration left, Duration total) => total.inSeconds > 45 && left.inMilliseconds > 29500 && left.inMilliseconds <= 30000;
