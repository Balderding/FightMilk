import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show LicenseEntryWithLineBreaks, LicenseRegistry, kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart' show getDatabasesPath;

import 'data/recovery.dart';
import 'meals/food.dart' show FoodList;
import 'meals/ui/meal_plan_screen.dart' show MealRailItem, MealsTab;
import 'meals/ui/meal_ui.dart' show bindMealApp, showMealsTab;
import 'services/crash_log.dart';
import 'ui/recovery_screen.dart';

import 'ui/app_state.dart';
import 'domain/plan_share.dart' show linkPrefix, readSharedPlan;
import 'ui/history_screen.dart';
import 'ui/log_screen.dart' show LogScreen, openWorkoutWithin;
import 'ui/plan_receive.dart';
import 'ui/plan_screen.dart';
import 'ui/progress_screen.dart';
import 'ui/settings_screen.dart';
import 'ui/shortcuts.dart';
import 'ui/setup_screen.dart';
import 'ui/theme.dart';
import 'ui/today_screen.dart';
import 'ui/wide_layout.dart';
import 'ui/widgets.dart' show toast;
import 'ui/import_screen.dart';
import 'domain/import.dart' show looksLikeCsv, readImport;

/// The Meals tab's page id (see page() in the home): ids 0-4 are the older tabs.
const mealsTabId = 5;

/// The bottom bar, left to right, as page ids: Meals sits before Settings.
const barOrder = [0, 1, 2, 3, mealsTabId, 4];

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // the local crash log (F430): only error types and where they happened, on this phone
  try {
    CrashLog.install(CrashLog(File('${(await getApplicationSupportDirectory()).path}${Platform.pathSeparator}crash_log.json')));
  } catch (_) {}
  // F413: llama.cpp is native code, so Flutter does not list it by itself
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(['llama.cpp (on-phone AI engine)'], await rootBundle.loadString('assets/licenses/llama.cpp.txt'));
    yield const LicenseEntryWithLineBreaks(['LFM models (Liquid AI)'], 'The on-phone LFM models are not part of the app. They are made by Liquid AI under the LFM Open License and are downloaded from Hugging Face only when you ask; their licence is shown on the model page there.');
    // Meal Plan: the bundled food list (assets/foods.json.gz, built by tools/gen_foods.py)
    yield const LicenseEntryWithLineBreaks(['Food data (USDA FoodData Central)'], '${FoodList.attribution}\n\nThe bundled food list comes from USDA FoodData Central, Food and Nutrient Database for Dietary Studies (FNDDS) 2021-2023, by the U.S. Department of Agriculture, Agricultural Research Service. It is in the public domain (CC0 1.0): https://fdc.nal.usda.gov/. Names are shortened for search; the numbers are from USDA.');
  });
  AppState.clearShared(olderThan: const Duration(hours: 1)); // files shared over an hour ago are no longer needed (review 5, P1-2)
  runApp(const WorkoutApp());
}

class WorkoutApp extends StatefulWidget {
  /// How the app's data is opened (tests give their own).
  final Future<AppState> Function() loader;
  const WorkoutApp({super.key, this.loader = AppState.load});
  @override
  State<WorkoutApp> createState() => _WorkoutAppState();
}

class _WorkoutAppState extends State<WorkoutApp> {
  // held here so "Try again" can start it again (the recovery screen, F431)
  late Future<AppState> _load = _start();
  bool _forced = false;

  // C15: a theme change redraws every screen at once, the one you are on included
  @override
  void initState() {
    super.initState();
    currentPalette.addListener(_themeChanged);
  }

  @override
  void dispose() {
    currentPalette.removeListener(_themeChanged);
    super.dispose();
  }

  void _themeChanged() {
    if (!mounted) return;
    void redraw() {
      if (!mounted) return;
      setState(() {});
      redrawAll(context as Element);
    }

    // never mark widgets while a frame is being built
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => redraw());
    } else {
      redraw();
    }
  }

  Future<AppState> _start() async {
    try {
      // a DEBUG build started with --dart-define=FM_FORCE_RECOVERY=true shows the recovery screen
      // on the real data file once, to check "Save a copy" on a phone; release builds never do
      if (kDebugMode && const bool.fromEnvironment('FM_FORCE_RECOVERY') && !_forced) {
        _forced = true;
        throw StartFailure(p.join(await getDatabasesPath(), 'workout.db'), Exception('started with FM_FORCE_RECOVERY for a check'));
      }
      return await widget.loader();
    } catch (e, st) {
      await CrashLog.current?.record(e is StartFailure ? e.error : e, st);
      rethrow;
    }
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'FightMilk',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        home: FutureBuilder<AppState>(
          future: _load,
          builder: (c, snap) {
            if (snap.hasError) {
              final e = snap.error;
              return RecoveryScreen(
                key: ObjectKey(e),
                failure: e is StartFailure ? e : StartFailure('', e ?? 'unknown'),
                onRetry: () {
                  final next = _start();
                  setState(() {
                    _load = next;
                  });
                },
              );
            }
            if (!snap.hasData) return const Scaffold(body: Center(child: CircularProgressIndicator()));
            return Home(s: snap.data!);
          },
        ),
      );
}

class Home extends StatefulWidget {
  final AppState s;
  const Home({super.key, required this.s});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> with WidgetsBindingObserver {
  int tab = 0;
  int? beside; // C19: the page picked to sit beside the tab on a wide screen

  static const _incoming = MethodChannel('workout/incoming');
  bool _reading = false;

  // the end of a rest is announced on every tab, not only on the workout screen (0.9.9 bug 2)
  late final Timer _restTick = Timer.periodic(const Duration(milliseconds: 500), (_) => widget.s.restAlertTick());

  @override
  void initState() {
    super.initState();
    // the Meal Plan screens open without passing the app around; the Food today card and the
    // tablet rail switch to the Meals tab instead of pushing a second Meal Plan page
    bindMealApp(widget.s, showTab: _showMeals);
    _restTick; // start it
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _openRunning();
      _checkIncoming();
      widget.s.dailyBackup().ignore();
    });
  }

  /// #17: a workout left running opens straight away when the app starts (its own switch in
  /// Settings → Workout). Only one from the last 12 hours: an old one waits on Today to be finished.
  void _openRunning() {
    final s = widget.s, x = s.session;
    if (!s.settings.openWorkout || x == null || x.finished != null || s.plan == null) return;
    if (DateTime.now().difference(x.started) > openWorkoutWithin) return;
    Navigator.push(context, MaterialPageRoute(builder: (_) => LogScreen(s: s)));
  }

  /// A plan someone sent opens here: checked and shown before anything is saved (batch 20).
  /// A fightmilk:// link the app doesn't know opens nothing.
  Future<void> _checkIncoming() async {
    if (_reading || widget.s.plan == null) return; // after setup; Android keeps the intent until then
    _reading = true;
    try {
      final got = await _incoming.invokeMapMethod<String, String>('take');
      if (got == null || !mounted) return;
      final kind = got['kind'] ?? '', text = got['text'] ?? '', type = got['type'] ?? '';
      final csvType = type.contains('csv');
      if (kind == 'too_big') {
        toast(context, csvType ? 'That file is too big to import (over 8 MB).' : 'That file is too big to be a plan (over 1 MB).');
        return;
      }
      if (kind == 'too_slow') {
        toast(context, 'That file took too long to read. Try saving it to the phone first.');
        return;
      }
      if (kind != 'ok' || text.isEmpty) return;
      if (type == 'shortcut') {
        // an app shortcut or the Quick Settings tile (batch 23): only opens a screen
        if (shortcutPlaces.contains(text)) await openShortcut(context, widget.s, text, (i) => setState(() => tab = i));
        return;
      }
      // a link (or an NFC sticker) that only opens a screen (F354, F356)
      final link = readLink(text);
      if (link != null) {
        await openShortcut(context, widget.s, link.go, (i) => setState(() => tab = i), kg: link.kg, fromLink: true, odd: link.odd);
        return;
      }
      if (text.startsWith('fightmilk:') && !text.startsWith(linkPrefix)) return;
      // a history file goes to the import, a plan to the plan reader (review 6 P2-5): by its type,
      // else by its header; a table the importer can't read but the plan reader can is a plan
      if (csvType || looksLikeCsv(text)) {
        final r = readImport(text, appUnit: widget.s.unit);
        if (r.ok || !readSharedPlan(text, widget.s.lib).ok) {
          await Navigator.push(context, MaterialPageRoute(builder: (_) => ImportScreen(s: widget.s, text: text)));
          return;
        }
      }
      await receivePlan(context, widget.s, text);
    } catch (_) {
      // no channel (tests, desktop): nothing to read
    } finally {
      _reading = false;
    }
  }

  /// The Meals tab (from the Food today card or the tablet rail).
  void _showMeals() {
    if (mounted) setState(() => tab = mealsTabId);
  }

  @override
  void dispose() {
    if (showMealsTab == _showMeals) showMealsTab = null;
    _restTick.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) widget.s.appPaused();
    if (state == AppLifecycleState.resumed) {
      widget.s.appResumed();
      _checkIncoming();
      widget.s.dailyBackup().ignore(); // a day old: the daily automatic backup (F339)
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.s,
        builder: (c, _) {
          final s = widget.s;
          if (s.profile == null || s.plan == null) return SetupScreen(s: s, firstRun: true);
          // page ids: 0 Today, 1 Plan, 2 History, 3 Progress, 4 Settings, 5 Meals (ids stay fixed for
          // shortcuts; the bottom bar shows Meals before Settings)
          Widget page(int i) => switch (i) { 0 => TodayScreen(s: s), 1 => PlanScreen(s: s), 2 => HistoryScreen(s: s), 3 => ProgressScreen(s: s), 5 => MealsTab(s: s), _ => SettingsScreen(s: s) };
          // C19: tablets and unfolded phones get a rail and, wide enough, a second page
          if (MediaQuery.sizeOf(c).width >= railWidth) {
            // the rail has the five tabs; Meals sits below them (MealRailItem) and shows in the
            // first pane in place of the rail's tab (the rail's own index stays 0-4)
            final meals = tab == mealsTabId && s.settings.mealsOn;
            final wideTab = tab == mealsTabId ? 0 : tab;
            return WideHome(
              tab: wideTab,
              beside: besideFor(wideTab, beside),
              twoPanes: s.settings.twoPane,
              page: (i) => meals && i == wideTab ? MealsTab(s: s) : page(i),
              onTab: (i) => setState(() => tab = i),
              onBeside: (i) => setState(() => beside = i),
              railTrailing: s.settings.mealsOn ? MealRailItem(s: s, selected: meals) : null,
            );
          }
          return Scaffold(
            body: page(tab),
            bottomNavigationBar: NavigationBar(
              selectedIndex: barOrder.indexOf(tab).clamp(0, barOrder.length - 1),
              onDestinationSelected: (i) => setState(() => tab = barOrder[i]),
              destinations: const [
                NavigationDestination(icon: Icon(Icons.today_outlined), selectedIcon: Icon(Icons.today), label: 'Today'),
                NavigationDestination(icon: Icon(Icons.view_list_outlined), selectedIcon: Icon(Icons.view_list), label: 'Plan'),
                NavigationDestination(icon: Icon(Icons.history), label: 'History'),
                NavigationDestination(icon: Icon(Icons.show_chart), label: 'Progress'),
                NavigationDestination(key: Key('navMeals'), icon: Icon(Icons.restaurant_outlined), selectedIcon: Icon(Icons.restaurant), label: 'Meals'),
                NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: 'Settings'),
              ],
            ),
          );
        },
      );
}
