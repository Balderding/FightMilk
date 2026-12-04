import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

import 'exercise.dart';
import 'gym.dart';

/// The exercise library: the bundled list plus anything a signed pack added.
class Library {
  final List<Exercise> all;
  final Map<String, Exercise> _byId;

  Library(List<Exercise> list)
      : all = List.unmodifiable(list),
        _byId = {for (final e in list) e.id: e};

  factory Library.fromJsonString(String s) {
    final j = jsonDecode(s) as Map<String, dynamic>;
    return Library([for (final e in j['exercises'] as List) Exercise.fromJson(e as Map<String, dynamic>)]);
  }

  static Future<Library> load() async => Library.fromJsonString(await rootBundle.loadString('assets/exercises.json'));

  /// A new library with [extra] added; an extra with an existing id replaces it.
  Library merged(List<Exercise> extra) {
    final m = Map<String, Exercise>.from(_byId);
    for (final e in extra) {
      m[e.id] = e;
    }
    return Library(m.values.toList());
  }

  Exercise? byId(String id) => _byId[id];

  /// An id, or an exercise name typed the way people (or chat apps) write it.
  Exercise? find(String s) {
    final t = s.trim();
    final exact = _byId[t] ?? _byId[t.toLowerCase()];
    if (exact != null) return exact;
    String norm(String x) => x.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
    final n = norm(t);
    if (n.isEmpty) return null;
    for (final e in all) {
      if (norm(e.name) == n || norm(e.id) == n) return e;
    }
    return null;
  }

  /// Bodyweight work is assumed possible in any gym.
  /// Exercises you hid (never in plans, swaps or the picker's gym list) and favourites (first).
  final Set<String> hidden = {};

  /// Left out for now whatever the gym has (F237: pregnant or after a birth).
  Set<String> caution = const {};
  final Set<String> favs = {};

  /// With [items] (a gym profile) the gym's real equipment decides; without, the 8 kinds do.
  /// Cardio machines (C17) are never picked for plans, swaps or programs; they are added by hand.
  bool usable(Exercise e, Set<Equipment> have, Set<Joint> avoid, {Set<String>? items}) =>
      !e.cardio &&
      !hidden.contains(e.id) && !caution.contains(e.id) && (items != null ? gymAllows(e, items) : (have.contains(e.equipment) || e.equipment == Equipment.bodyweight)) && e.joints.intersection(avoid).isEmpty;

  List<Exercise> available(Set<Equipment> have, Set<Joint> avoid, {Set<String>? items}) => [for (final e in all) if (usable(e, have, avoid, items: items)) e];

  /// Other exercises for the same muscles that this gym has. Ones that avoid sore joints come first.
  List<Exercise> swapsFor(Exercise e, Set<Equipment> have, Set<Joint> avoid, {Set<String>? items}) => [
        for (final x in all)
          if (x.swap == e.swap && x.id != e.id && usable(x, have, avoid, items: items)) x
      ];

  /// Finds exercises by every word typed, in any order: in the name, its other names (what
  /// gyms and other apps call it), a muscle, or the equipment. "machine chest fly" finds the pec
  /// deck.
  List<Exercise> search(String q) {
    final words = q.trim().toLowerCase().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    if (words.isEmpty) return all;
    return [
      for (final e in all)
        if (words.every((w) => _searchText(e).contains(w))) e
    ];
  }

  String _searchText(Exercise e) => '${e.name.toLowerCase()} ${otherNames[e.id] ?? ''} ${e.primary.join(' ')} ${e.equipment.name}';

  /// Other names people use for some exercises (shown nowhere; only searched).
  static const otherNames = {
    'pec_deck': 'chest fly machine chest fly butterfly pec fly pec deck fly',
    'reverse_pec_deck': 'reverse fly rear delt fly rear fly machine fly reverse pec deck rear delt machine',
    'cable_fly': 'chest fly cable crossover',
    'db_fly': 'chest fly',
    'band_fly': 'chest fly',
    'cable_rear_delt_fly': 'reverse fly rear fly',
    'db_rear_delt_fly': 'reverse fly rear fly',
    'chest_supported_rear_fly': 'reverse fly rear delt fly',
    'machine_front_raise': 'front delt raise machine',
    'machine_wrist_curl': 'forearm machine grip machine',
    'machine_reverse_curl': 'overhand curl machine forearm curl',
    'belt_squat_split_squat': 'machine lunge belt squat lunge',
    'smith_reverse_lunge': 'machine lunge',
    'smith_bulgarian_split_squat': 'machine split squat',
    'machine_neck_flexion': 'neck machine 4 way neck front neck',
    'machine_neck_extension': 'neck machine 4 way neck back neck',
    'machine_neck_side': 'neck machine 4 way neck lateral neck',
    'machine_back_extension': 'lower back machine seated back extension',
    'machine_torso_rotation': 'rotary torso oblique machine twist machine',
    'multi_hip_kickback': 'hip extension machine',
    'multi_hip_abduction': 'standing abduction machine',
    'multi_hip_adduction': 'standing adduction machine inner thigh',
    'machine_biceps_curl': 'curl machine arm curl machine',
    'machine_low_row': 'low row plate loaded row',
    'iso_lateral_pulldown': 'plate loaded pulldown front pulldown',
    'decline_machine_press': 'decline chest press machine',
    'machine_fly_single': 'one arm pec deck one arm chest fly',
    'machine_reverse_fly_single': 'one arm reverse pec deck one arm rear delt fly',
    'single_arm_cable_fly': 'one arm cable fly',
    'seated_cable_fly': 'chest fly',
    'incline_cable_fly': 'upper chest fly',
    'reverse_grip_pulldown': 'underhand pulldown supinated pulldown',
    'wide_grip_pullup': 'wide pull up',
    'kroc_row': 'heavy dumbbell row',
    'cable_y_raise': 'y raise',
    'lu_raise': 'lateral raise to overhead',
    'landmine_lateral_raise': 'landmine raise',
    'db_rear_delt_row': 'rear delt row wide row',
    'cable_preacher_curl': 'preacher curl',
    'overhead_cable_curl': 'high cable curl double biceps curl',
    'cross_body_hammer_curl': 'hammer curl',
    'reverse_ez_curl': 'reverse curl ez',
    'ez_overhead_extension': 'french press overhead triceps',
    'cross_body_cable_extension': 'cross cable extension',
    'diamond_pushup': 'triangle push up close push up',
    'ffe_split_squat': 'elevated split squat',
    'spanish_squat': 'band squat knee',
    'cyclist_squat': 'heels elevated squat',
    'landmine_squat': 'landmine goblet squat',
    'cable_rdl': 'cable rdl',
    'b_stance_rdl': 'staggered rdl kickstand rdl',
    'b_stance_hip_thrust': 'staggered hip thrust kickstand hip thrust',
    'single_leg_lying_curl': 'one leg curl',
    'cable_reverse_crunch': 'reverse crunch',
    'hanging_knee_raise': 'knee raise',
    'v_up': 'jackknife',
    'oblique_crunch': 'side crunch',
    'yates_row': 'yates row',
  };
}
