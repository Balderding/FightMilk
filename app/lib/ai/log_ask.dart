import '../ui/app_state.dart';
import 'log_query.dart';
import 'meal_tools.dart';
import 'meet_tools.dart';

/// Ask your log (wave 3 D2), wired to the app: the rule reader first; when it cannot read the
/// question and the on-phone model is installed and chosen, the model picks one read-only tool
/// (locked by a grammar). The database gives the numbers. The on-phone model may then word the
/// answer; its wording is used only when every number in it comes from the database answer.
/// A cloud AI is never asked here: nothing leaves the phone. (Asked through the usual Ask AI
/// path, a cloud AI can answer with an ASK line; the app then looks it up on the phone and shows
/// the result, which is not sent back.)

/// The on-phone model is chosen, on, and downloaded.
bool phoneModelReady(AppState s) => s.settings.aiOn && s.settings.ai.isOnDevice && s.models.isReady(s.phoneModel);

/// The answer to a question about the log, or null when it is not one this can answer.
/// [now] for tests.
Future<LogAnswer?> answerLogQuestion(AppState s, String question, {DateTime? now}) async {
  final at = now ?? DateTime.now();
  // Meal Plan: food questions ("protein yesterday?", "average kcal this week") from the diary,
  // only while the Meal Plan is on (off: the question goes on as before)
  final food = s.settings.mealsOn ? parseFoodQuestion(question, at) : null;
  if (food != null) return foodLookUp(s, food, now: at);
  // wave 3 F3: Meet Day look-ups ("next attempt", "warm-up times for bench") from the saved day
  final meet = parseMeetQuestion(question);
  if (meet != null) return meetLookUp(s, meet.$1, meet.$2, now: at);
  final logged = await s.repo.loggedExercises();
  var q = parseLogQuestion(question, s.lib, s.unit, at, logged: logged);
  final phone = phoneModelReady(s);
  if (q == null && phone && looksLikeLogQuestion(question)) {
    try {
      final line = await s.aiSend(AiRequest('this phone', logPickPrompt(), question.trim(), AiTask.tools, grammar: logGrammar(logged)));
      q = parseAskLine(line.split('\n').first, s.lib, s.unit, at);
    } catch (_) {
      q = null; // the model could not help: the question goes on as before
    }
  }
  if (q == null) return null;
  final a = await runLogQuery(s.repo.db, q, s.lib, s.unit, at);
  if (!phone) return a;
  try {
    final w = (await s.aiSend(AiRequest('this phone', logWordPrompt, a.text, AiTask.guide))).trim();
    if (numbersFromFacts(w, a.text) && w.length < 400) return LogAnswer(w, a.lookedFor, a.workouts);
  } catch (_) {}
  return a;
}

/// Runs the ASK lines in an AI's reply (read only, on the phone) and returns the reply without
/// them, and the answers.
Future<(String, List<LogAnswer>)> runAskLines(AppState s, String reply, {DateTime? now}) async {
  final at = now ?? DateTime.now();
  final keep = <String>[];
  final out = <LogAnswer>[];
  for (final l in reply.replaceAll('\r', '').split('\n')) {
    if (!RegExp(r'^\s*ASK:', caseSensitive: false).hasMatch(l)) {
      keep.add(l);
      continue;
    }
    final f = parseFoodAsk(l, at); // Meal Plan
    if (f != null) {
      out.add(await foodLookUp(s, f, now: at));
      continue;
    }
    final m = parseMeetAsk(l); // wave 3 F3
    if (m != null) {
      out.add(await meetLookUp(s, m.$1, m.$2, now: at));
      continue;
    }
    final q = parseAskLine(l, s.lib, s.unit, at);
    out.add(q == null ? LogAnswer('The AI asked for a look-up the app does not know: ${l.trim()}', '') : await runLogQuery(s.repo.db, q, s.lib, s.unit, at));
  }
  return (keep.join('\n'), out);
}
