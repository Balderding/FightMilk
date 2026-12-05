import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// How the rest-end notification alerts (from the app's sound and Vibrate switches).
class RestAlert {
  final bool sound, vibrate, strong;
  const RestAlert({this.sound = false, this.vibrate = true, this.strong = true});

  /// A channel's sound and vibration are fixed once Android has it, so each mix gets its own
  /// channel. The old 'rest_timer' channel is removed at start ([Notifier.oldChannels]).
  String get channel => 'rest_end_${sound ? 'sound' : 'quiet'}_${!vibrate ? 'still' : strong ? 'strong' : 'buzz'}';

  String get channelName {
    final how = [if (sound) 'sound', if (vibrate) strong ? 'strong buzz' : 'buzz'];
    return 'Rest over (${how.isEmpty ? 'silent' : how.join(' + ')})';
  }

  /// Off/on timings in ms: the same as the in-app buzzes (app_state.dart strongPattern).
  List<int> get pattern => strong ? const [0, 500, 250, 500, 250, 500] : const [0, 250];

  NotificationDetails get details => NotificationDetails(
        android: AndroidNotificationDetails(
          channel,
          channelName,
          channelDescription: 'Tells you when your rest between sets is over',
          importance: Importance.high,
          priority: Priority.high,
          enableVibration: vibrate,
          vibrationPattern: vibrate ? Int64List.fromList(pattern) : null,
          playSound: sound,
          category: AndroidNotificationCategory.alarm,
          actions: restOverActions, // #5: +30 s, Open
        ),
      );

  Map<String, dynamic> toJson() => {'sound': sound, 'vibrate': vibrate, 'strong': strong};
  static RestAlert fromJson(Map<String, dynamic> j) => RestAlert(sound: j['sound'] == true, vibrate: j['vibrate'] != false, strong: j['strong'] != false);
}

/// #5: the rest notification's buttons. +30 s and Skip rest work without opening the app (the
/// phone runs [restActionInBackground]); Open opens it. None of them ever logs a set.
const restAdd = 'rest_add30', restSkip = 'rest_skip', restOpen = 'rest_open';

/// While resting: +30 s, Skip rest, Open.
const restingActions = [
  AndroidNotificationAction(restAdd, '+30 s', cancelNotification: false),
  AndroidNotificationAction(restSkip, 'Skip rest'),
  AndroidNotificationAction(restOpen, 'Open', showsUserInterface: true),
];

/// When the rest is over: 30 seconds more, or Open.
const restOverActions = [
  AndroidNotificationAction(restAdd, '+30 s'),
  AndroidNotificationAction(restOpen, 'Open', showsUserInterface: true),
];

/// The file a notification button leaves for the app: {"session", "end"} (+30 s) or
/// {"session", "skip": true}. The app takes it when it comes back or starts ([takeRestCommand]).
const restCommandFile = 'rest_cmd.json';

/// What a rest button does, worked out from the notification's [payload] (its JSON: end in ms,
/// next, dir, session, alert) at [now]: the new end for +30 s (30 s after the old end, or after
/// now when the rest is already over), or null for Skip rest. Pure, so it can be tested.
DateTime? restAfterAction(String action, Map<String, dynamic> payload, DateTime now) {
  if (action != restAdd) return null;
  final end = DateTime.fromMillisecondsSinceEpoch((payload['end'] as num?)?.toInt() ?? now.millisecondsSinceEpoch);
  return (end.isAfter(now) ? end : now).add(const Duration(seconds: 30));
}

/// #5: a +30 s or Skip rest tap with the app in the background or closed. Runs in its own small
/// Dart runtime (no app state there): it moves the notifications itself and leaves the change in
/// [restCommandFile] for the app.
@pragma('vm:entry-point')
Future<void> restActionInBackground(NotificationResponse r) async {
  final id = r.actionId;
  if (id != restAdd && id != restSkip) return;
  try {
    final payload = jsonDecode(r.payload ?? '{}') as Map<String, dynamic>;
    final dir = payload['dir'] as String?;
    if (dir == null) return;
    final now = DateTime.now();
    final end = restAfterAction(id!, payload, now);
    await File('$dir/$restCommandFile').writeAsString(jsonEncode({'session': payload['session'], if (end != null) 'end': end.millisecondsSinceEpoch else 'skip': true, 'at': now.millisecondsSinceEpoch}));
    final n = Notifier();
    await n.init(background: true);
    if (end == null) {
      await n.cancel();
      await n.cancelOngoing();
      return;
    }
    final alert = RestAlert.fromJson((payload['alert'] as Map?)?.cast<String, dynamic>() ?? const {});
    await n.restDone(end.difference(now), alert, {...payload, 'end': end.millisecondsSinceEpoch});
    await n.restOngoing(end, (payload['next'] as String?) ?? '', {...payload, 'end': end.millisecondsSinceEpoch});
  } catch (_) {} // a button that fails changes nothing; the rest ends as it would have
}

/// The rest timer's "time's up" buzz, scheduled with the system so it fires with the screen off.
class Notifier {
  final _p = FlutterLocalNotificationsPlugin();
  bool _ready = false;
  bool _asked = false;

  /// [background]: started by a notification button ([restActionInBackground]); no channel work.
  Future<void> init({bool background = false}) async {
    try {
      tzdata.initializeTimeZones();
      await _p.initialize(
        settings: const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
        onDidReceiveBackgroundNotificationResponse: restActionInBackground,
      );
      _ready = true;
    } catch (_) {
      _ready = false;
    }
    if (!background) await removeOldChannels();
  }

  /// Channels no longer used: 'rest_timer' had its sound fixed in, so 0.10.0 moved the rest end to
  /// the rest_end_* channels. Removed on every start (the user said yes, 12-03); a no-op once gone.
  static const oldChannels = ['rest_timer'];

  Future<void> removeOldChannels() async {
    if (!_ready) return;
    for (final id in oldChannels) {
      try {
        await _android?.deleteNotificationChannel(channelId: id);
      } catch (_) {}
    }
  }

  AndroidFlutterLocalNotificationsPlugin? get _android => _p.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();

  /// Asks once (Android 13+) for permission to show the buzz.
  Future<void> askOnce() async {
    if (!_ready || _asked) return;
    _asked = true;
    try {
      await _android?.requestNotificationsPermission();
    } catch (_) {}
  }

  /// [payload]: what the buttons need (#5; [restPayload]).
  Future<void> restDone(Duration after, [RestAlert alert = const RestAlert(), Map<String, dynamic>? payload]) async {
    if (!_ready) return;
    final details = alert.details;
    await cancel();
    final when = tz.TZDateTime.now(tz.UTC).add(after);
    final pl = payload == null ? null : jsonEncode(payload);
    try {
      await _p.zonedSchedule(id: 1, scheduledDate: when, notificationDetails: details, androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle, title: 'Rest over', body: 'Time for your next set', payload: pl);
    } catch (_) {
      try {
        await _p.zonedSchedule(id: 1, scheduledDate: when, notificationDetails: details, androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle, title: 'Rest over', body: 'Time for your next set', payload: pl);
      } catch (_) {}
    }
  }

  /// The JSON the rest buttons need (#5): the end, the next exercise, where to leave the change
  /// ([dir]), the workout and how the alert sounds.
  static Map<String, dynamic> restPayload({required DateTime end, required String next, required String dir, required String? session, required RestAlert alert}) =>
      {'end': end.millisecondsSinceEpoch, 'next': next, 'dir': dir, 'session': session, 'alert': alert.toJson()};

  /// The ongoing "Resting" notice, with its buttons (#5).
  @visibleForTesting
  static AndroidNotificationDetails restingDetails(DateTime end) => AndroidNotificationDetails(
        'rest_live',
        'Rest countdown',
        channelDescription: 'A quiet countdown while you rest with the app closed',
        importance: Importance.low,
        priority: Priority.low,
        ongoing: true,
        onlyAlertOnce: true,
        showWhen: true,
        when: end.millisecondsSinceEpoch,
        usesChronometer: true,
        chronometerCountDown: true,
        timeoutAfter: end.difference(DateTime.now()).inMilliseconds.clamp(1000, 3600000),
        visibility: NotificationVisibility.public,
        category: AndroidNotificationCategory.stopwatch,
        actions: restingActions,
      );

  /// While resting with the app in the background: an ongoing notice with a live countdown
  /// (Android draws the clock itself; nothing runs in the app). Gone when the app comes back.
  Future<void> restOngoing(DateTime end, String next, [Map<String, dynamic>? payload]) async {
    if (!_ready) return;
    try {
      await _p.show(
        id: 2,
        title: 'Resting',
        body: next.isEmpty ? 'Your next set is up when the clock hits zero' : 'Next: $next',
        notificationDetails: NotificationDetails(android: restingDetails(end)),
        payload: payload == null ? null : jsonEncode(payload),
      );
    } catch (_) {}
  }

  /// C22: the quiet "workout running" notice: the set up now and its target, a clock since the
  /// start, and a tap that opens the app. Low importance: no sound, no buzz, no pop-up.
  /// [started]: the clock's base, with paused time already left out; while [paused] the clock
  /// stands still (no chronometer, no time), as the app's own clock does (wave 3 A).
  @visibleForTesting
  static AndroidNotificationDetails workoutDetails(DateTime started, {bool paused = false}) => AndroidNotificationDetails(
        'workout_live',
        'Workout running',
        channelDescription: 'Your current set and its target while a workout runs and the app is in the background',
        importance: Importance.low,
        priority: Priority.low,
        ongoing: true,
        onlyAlertOnce: true,
        playSound: false,
        enableVibration: false,
        showWhen: !paused,
        when: started.millisecondsSinceEpoch,
        usesChronometer: !paused,
        visibility: NotificationVisibility.public,
        category: AndroidNotificationCategory.progress,
        styleInformation: const BigTextStyleInformation(''),
      );

  Future<void> workoutOngoing(String title, String body, DateTime started, {bool paused = false}) async {
    if (!_ready) return;
    try {
      await _p.show(id: 3, title: title, body: body, notificationDetails: NotificationDetails(android: workoutDetails(started, paused: paused)));
    } catch (_) {}
  }

  Future<void> cancelWorkout() async {
    if (!_ready) return;
    try {
      await _p.cancel(id: 3);
    } catch (_) {}
  }

  Future<void> cancelOngoing() async {
    if (!_ready) return;
    try {
      await _p.cancel(id: 2);
    } catch (_) {}
  }

  static const _remind = NotificationDetails(
    android: AndroidNotificationDetails('reminders', 'Training reminders', channelDescription: 'Reminds you on your training days', importance: Importance.defaultImportance,
        visibility: NotificationVisibility.private), // lock screen shows only the app name
  );

  /// Reminders for the next 2 weeks on the chosen weekdays (1 = Monday) at [minutes] after midnight,
  /// local time. Re-made every time the app opens, so they keep rolling forward.
  Future<void> scheduleReminders(Set<int> weekdays, int minutes, String dayName) async {
    if (!_ready) return;
    for (var i = 0; i < 14; i++) {
      try {
        await _p.cancel(id: 100 + i);
      } catch (_) {}
    }
    if (weekdays.isEmpty) return;
    final now = DateTime.now();
    for (var i = 0; i < 14; i++) {
      final d = DateTime(now.year, now.month, now.day + i, minutes ~/ 60, minutes % 60);
      if (!weekdays.contains(d.weekday) || !d.isAfter(now)) continue;
      try {
        await _p.zonedSchedule(
          id: 100 + i,
          scheduledDate: tz.TZDateTime.from(d.toUtc(), tz.UTC),
          notificationDetails: _remind,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          title: 'Hey, time to train!',
          body: 'Next up: $dayName. Open the app and start the workout.',
        );
      } catch (_) {}
    }
  }

  /// Its own channel, so Android can turn the weigh-in reminder off alone (review 4, P3-N23).
  static const _weigh = NotificationDetails(
    android: AndroidNotificationDetails('weigh_in', 'Weigh-in reminder', channelDescription: 'A morning reminder to weigh in', importance: Importance.defaultImportance,
        visibility: NotificationVisibility.private),
  );

  /// Whether Android lets FightMilk show notifications (null: unknown).
  Future<bool?> enabled() async {
    if (!_ready) return null;
    try {
      return await _android?.areNotificationsEnabled();
    } catch (_) {
      return null;
    }
  }

  /// A morning weigh-in reminder for the next 2 weeks (F303); [minutes] < 0 = off. [skipToday]:
  /// already weighed in today, so today's reminder is left out (P3-N23).
  Future<void> scheduleWeighIn(int minutes, {bool skipToday = false}) async {
    if (!_ready) return;
    for (var i = 0; i < 14; i++) {
      try {
        await _p.cancel(id: 200 + i);
      } catch (_) {}
    }
    if (minutes < 0) return;
    final now = DateTime.now();
    for (var i = 0; i < 14; i++) {
      final d = DateTime(now.year, now.month, now.day + i, minutes ~/ 60, minutes % 60);
      if (!d.isAfter(now) || (i == 0 && skipToday)) continue;
      try {
        await _p.zonedSchedule(
          id: 200 + i,
          scheduledDate: tz.TZDateTime.from(d.toUtc(), tz.UTC),
          notificationDetails: _weigh,
          androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
          title: 'Morning weigh-in',
          body: 'Before breakfast is best. Tap to open FightMilk and weigh in.',
        );
      } catch (_) {}
    }
  }

  /// Its own channel, so Android can turn it off alone (research 3 #5).
  static const _while = NotificationDetails(
    android: AndroidNotificationDetails('been_a_while', 'Been a while', channelDescription: 'One quiet note when you have not trained for 10 days (off unless you turn it on)',
        importance: Importance.defaultImportance, visibility: NotificationVisibility.private),
  );

  /// The one "been a while" notification (research 3 #5) at [at], made on the phone (no server);
  /// null = none. Re-made after every workout and when the app opens.
  Future<void> scheduleBeenAWhile(DateTime? at) async {
    if (!_ready) return;
    try {
      await _p.cancel(id: 300);
    } catch (_) {}
    if (at == null || !at.isAfter(DateTime.now())) return;
    try {
      await _p.zonedSchedule(
        id: 300,
        scheduledDate: tz.TZDateTime.from(at.toUtc(), tz.UTC),
        notificationDetails: _while,
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        title: 'Been a while',
        body: 'It is 10 days since your last workout. Even a short one today gets you going again.',
      );
    } catch (_) {}
  }

  /// Every notification and reminder this app has scheduled.
  Future<void> cancelAll() async {
    if (!_ready) return;
    try {
      await _p.cancelAll();
    } catch (_) {}
  }

  Future<void> cancel() async {
    if (!_ready) return;
    try {
      await _p.cancel(id: 1);
    } catch (_) {}
  }
}
