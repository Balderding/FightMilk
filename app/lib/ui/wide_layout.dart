import 'package:flutter/material.dart';

import 'theme.dart';

/// C19: tablets and unfolded phones. From [railWidth] the tabs move from the bottom bar to a
/// rail on the left; from [twoPaneWidth] a second page sits beside the first (its own switch in
/// Settings → Display). Phones keep the bottom bar exactly as before.
const railWidth = 600.0;
const twoPaneWidth = 840.0;

/// The five tabs: (icon, selected icon, name). The bottom bar and the rail both use them.
const homeTabs = <(IconData, IconData, String)>[
  (Icons.today_outlined, Icons.today, 'Today'),
  (Icons.view_list_outlined, Icons.view_list, 'Plan'),
  (Icons.history, Icons.history, 'History'),
  (Icons.show_chart, Icons.show_chart, 'Progress'),
  (Icons.settings_outlined, Icons.settings, 'Settings'),
];

/// The page shown beside a tab until you pick another: Today and Plan go together, and
/// History and Progress; Settings has Today beside it.
int besideOf(int tab) => const [1, 0, 3, 2, 0][tab];

/// The page beside [tab]: the one picked, unless it is the tab itself.
int besideFor(int tab, int? picked) => picked != null && picked != tab ? picked : besideOf(tab);

/// The wide layout: the rail, the page, and on wide enough screens the page beside it.
class WideHome extends StatelessWidget {
  final int tab;
  final int beside;
  final bool twoPanes; // the setting; the screen must also be [twoPaneWidth] wide
  final Widget Function(int) page;
  final ValueChanged<int> onTab;
  final ValueChanged<int> onBeside;
  final Widget? railTrailing; // below the tabs: the Meal Plan while it is on
  const WideHome({super.key, required this.tab, required this.beside, required this.twoPanes, required this.page, required this.onTab, required this.onBeside, this.railTrailing});

  @override
  Widget build(BuildContext context) {
    final wide = twoPanes && MediaQuery.sizeOf(context).width >= twoPaneWidth;
    return Scaffold(
      body: Row(children: [
        SafeArea(
          right: false,
          child: NavigationRail(
            key: const Key('homeRail'),
            backgroundColor: C.card,
            indicatorColor: C.teal.withValues(alpha: .22),
            selectedIndex: tab,
            onDestinationSelected: onTab,
            labelType: NavigationRailLabelType.all,
            trailing: railTrailing,
            destinations: [for (final (i, si, l) in homeTabs) NavigationRailDestination(icon: Icon(i), selectedIcon: Icon(si), label: Text(l))],
          ),
        ),
        VerticalDivider(width: 1, color: C.grid),
        Expanded(child: KeyedSubtree(key: ValueKey('page$tab'), child: page(tab))),
        if (wide) ...[
          VerticalDivider(width: 1, color: C.grid),
          Expanded(
            child: Column(children: [
              SafeArea(bottom: false, left: false, child: _BesidePicker(tab: tab, beside: beside, onBeside: onBeside)),
              Expanded(child: KeyedSubtree(key: ValueKey('beside$beside'), child: page(beside))),
            ]),
          ),
        ],
      ]),
    );
  }
}

/// "Beside: Plan ▾" at the top of the second page: one tap to choose what it shows.
class _BesidePicker extends StatelessWidget {
  final int tab, beside;
  final ValueChanged<int> onBeside;
  const _BesidePicker({required this.tab, required this.beside, required this.onBeside});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 4, 8, 0),
        child: Row(children: [
          Text('Beside:', style: TextStyle(color: C.dim)),
          PopupMenuButton<int>(
            key: const Key('besidePicker'),
            tooltip: 'Choose the page beside',
            initialValue: beside,
            onSelected: onBeside,
            itemBuilder: (_) => [
              for (var i = 0; i < homeTabs.length; i++)
                if (i != tab) PopupMenuItem(value: i, child: Text(homeTabs[i].$3)),
            ],
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Text(homeTabs[beside].$3, style: TextStyle(color: C.teal, fontWeight: FontWeight.w700)),
                Icon(Icons.arrow_drop_down, color: C.teal),
              ]),
            ),
          ),
        ]),
      );
}
