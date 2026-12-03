import 'methods.dart';
import 'program.dart';

/// #5 (2026-12-03): one per-lift "How the weight goes up" choice in place of the 15 ways plus the
/// separate "Lift rule" sheet. Nothing new is stored: a way is still a method id in the per-lift
/// scheme (no entry = the default), and a rule is still the plan's program rule for that lift.
/// The ids here only name those stored values: 'default', a method id, or 'rule:' and the rule kind.

/// The rule kinds offered in the picker; 'ladder' only shows for a lift that already has one
/// (a ladder needs its list of exercises, which only programs set).
const wayRuleKinds = ['double', 'linear', 'tm', 'stage', 'script'];

/// Rule kinds whose details must be filled in before they work (stages, the rule's lines).
const wayRuleNeedsDetails = {'stage', 'script'};

/// The names of the rule kinds, written so none clashes with a way's name.
const ruleKindNames = {
  'double': 'Steady, my own steps',
  'linear': 'Every workout, my own steps',
  'tm': 'Training max',
  'stage': 'Stages',
  'ladder': 'Ladder to a harder exercise',
  'script': 'My own rule',
};

bool isRuleWay(String id) => id.startsWith('rule:');
String ruleKindOf(String id) => id.substring(5);

/// The lift's choice as stored: its program rule ([stored]) wins, then its own way ([scheme]).
String wayOf({LiftRule? stored, String? scheme}) => stored != null ? 'rule:${stored.kind}' : (scheme ?? 'default');

/// The choices for one lift. Simple mode (#6): the default and the three simple ways, no rules.
/// The [current] choice always shows, so nothing picked before is hidden.
List<String> wayChoices({required bool simple, required String current}) {
  final cur = isRuleWay(current) ? null : current;
  final l = <String>[
    'default',
    ...methodChoices(simple: simple, current: cur == 'default' ? null : cur),
    if (!simple) for (final k in wayRuleKinds) 'rule:$k',
  ];
  if (!l.contains(current)) l.add(current);
  return l;
}

/// The pill's name. [defaultMethod]: the default way from Settings → Progression.
String wayLabel(String id, {required String defaultMethod}) {
  if (id == 'default') return 'The default (${methodById[defaultMethod]?.name ?? 'Steady'})';
  if (isRuleWay(id)) return ruleKindNames[ruleKindOf(id)] ?? ruleKindOf(id);
  return methodById[id]?.name ?? id;
}

/// The line under the pills.
String wayAbout(String id) {
  if (id == 'default') return 'Uses the default from Settings → Progression.';
  if (isRuleWay(id)) {
    final k = ruleKindOf(id);
    return '${ruleKinds[k] ?? ''}. Its steps, misses and reset are set in Rule settings.';
  }
  return methodById[id]?.about ?? '';
}
