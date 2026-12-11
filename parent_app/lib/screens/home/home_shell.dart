import 'package:flutter/material.dart';

import '../../widgets/responsive.dart';
import '../alerts/alerts_screen.dart';
import '../dashboard/dashboard_screen.dart';

/// The signed-in root: Home dashboard and Alerts feed. Phones get a bottom bar;
/// wider screens a side rail. Each tab keeps its own state via [IndexedStack].
class HomeShell extends StatefulWidget {
  const HomeShell({super.key, this.uid});

  final String? uid;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;

  static const _destinations = [
    (Icons.home_outlined, Icons.home_rounded, 'Home'),
    (Icons.notifications_none_rounded, Icons.notifications_rounded, 'Alerts'),
  ];

  @override
  Widget build(BuildContext context) {
    final tabs = [
      DashboardScreen(uid: widget.uid),
      AlertsScreen(uid: widget.uid),
    ];
    final body = IndexedStack(index: _index, children: tabs);
    if (Breakpoints.isMedium(context)) {
      return Scaffold(
        body: Row(children: [
          NavigationRail(
            selectedIndex: _index,
            onDestinationSelected: (i) => setState(() => _index = i),
            extended: Breakpoints.isExpanded(context),
            labelType: Breakpoints.isExpanded(context)
                ? NavigationRailLabelType.none
                : NavigationRailLabelType.all,
            destinations: [
              for (final (icon, selected, label) in _destinations)
                NavigationRailDestination(
                  icon: Icon(icon),
                  selectedIcon: Icon(selected),
                  label: Text(label),
                ),
            ],
          ),
          const VerticalDivider(width: 1),
          Expanded(child: body),
        ]),
      );
    }
    return Scaffold(
      body: body,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: [
          for (final (icon, selected, label) in _destinations)
            NavigationDestination(
              icon: Icon(icon),
              selectedIcon: Icon(selected),
              label: label,
            ),
        ],
      ),
    );
  }
}
