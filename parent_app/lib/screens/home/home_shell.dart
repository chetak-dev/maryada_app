import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/urgent_alerts.dart';
import '../../theme/tokens.dart';
import '../../widgets/responsive.dart';
import '../alerts/alerts_screen.dart';
import '../controls/controls_screen.dart';
import '../dashboard/dashboard_screen.dart';
import '../more/more_screen.dart';

/// The signed-in root: Home, Alerts, Controls and More. Phones get a
/// bottom bar; wider screens a side rail. Each tab keeps its own state.
class HomeShell extends StatefulWidget {
  const HomeShell({super.key, this.uid});

  final String? uid;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  static const _alertsTab = 1;

  static const _destinations = [
    (Icons.home_outlined, Icons.home_rounded, 'Home', AppColors.primary),
    (Icons.notifications_none_rounded, Icons.notifications_rounded, 'Alerts', AppColors.danger),
    (Icons.tune_outlined, Icons.tune_rounded, 'Controls', AppColors.warning),
    (Icons.menu_rounded, Icons.menu_open_rounded, 'More', Color(0xFF7C3AED)),
  ];

  // One navigator per tab, so pages opened inside a tab keep the bottom bar.
  final _navKeys = List.generate(4, (_) => GlobalKey<NavigatorState>());
  late final List<Widget> _tabs = [
    _tab(0, DashboardScreen(uid: widget.uid, onOpenAlerts: () => _select(_alertsTab))),
    _tab(1, AlertsScreen(uid: widget.uid)),
    _tab(2, ControlsScreen(uid: widget.uid)),
    _tab(3, MoreScreen(uid: widget.uid)),
  ];

  Widget _tab(int i, Widget root) => Navigator(
        key: _navKeys[i],
        onGenerateRoute: (settings) => MaterialPageRoute(settings: settings, builder: (_) => root),
      );

  @override
  void initState() {
    super.initState();
    final uid = widget.uid;
    if (uid != null) UrgentAlerts.instance.start(uid);
    UrgentAlerts.instance.openAlerts.addListener(_showAlerts);
  }

  @override
  void dispose() {
    UrgentAlerts.instance.openAlerts.removeListener(_showAlerts);
    UrgentAlerts.instance.stop();
    super.dispose();
  }

  void _showAlerts() => _select(_alertsTab);

  void _select(int i) {
    // Tapping the open tab again returns to its first page.
    if (i == _index) _navKeys[i].currentState?.popUntil((r) => r.isFirst);
    setState(() => _index = i);
    if (i == _alertsTab) UrgentAlerts.instance.markViewed();
  }

  void _back() {
    final nav = _navKeys[_index].currentState;
    if (nav != null && nav.canPop()) {
      nav.maybePop();
    } else if (_index != 0) {
      _select(0);
    } else {
      SystemNavigator.pop();
    }
  }

  Widget _icon(int i, IconData icon, {Color? color}) {
    final glyph = Icon(icon, color: color);
    if (i != _alertsTab) return glyph;
    return ValueListenableBuilder<int>(
      valueListenable: UrgentAlerts.instance.unread,
      builder: (context, unread, _) => Badge(
        isLabelVisible: unread > 0,
        label: Text(unread > 99 ? '99+' : '$unread'),
        child: glyph,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final body = PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: IndexedStack(index: _index, children: _tabs),
    );
    final accent = _destinations[_index].$4;
    if (Breakpoints.isMedium(context)) {
      return Scaffold(
        body: Row(children: [
          NavigationRail(
            selectedIndex: _index,
            onDestinationSelected: _select,
            indicatorColor: accent.withValues(alpha: 0.15),
            selectedLabelTextStyle: TextStyle(color: accent, fontWeight: FontWeight.w700),
            extended: Breakpoints.isExpanded(context),
            labelType: Breakpoints.isExpanded(context)
                ? NavigationRailLabelType.none
                : NavigationRailLabelType.all,
            destinations: [
              for (final (i, (icon, selected, label, color)) in _destinations.indexed)
                NavigationRailDestination(
                  icon: _icon(i, icon),
                  selectedIcon: _icon(i, selected, color: color),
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
      bottomNavigationBar: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: AppColors.borderOf(context))),
        ),
        child: NavigationBarTheme(
          data: NavigationBarTheme.of(context).copyWith(
            indicatorColor: accent.withValues(alpha: 0.15),
            labelTextStyle: WidgetStateProperty.resolveWith((states) => TextStyle(
                  fontSize: 12,
                  fontWeight: states.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w600,
                  color: states.contains(WidgetState.selected) ? accent : AppColors.textMuted,
                )),
          ),
          child: NavigationBar(
            selectedIndex: _index,
            onDestinationSelected: _select,
            destinations: [
              for (final (i, (icon, selected, label, color)) in _destinations.indexed)
                NavigationDestination(
                  icon: _icon(i, icon),
                  selectedIcon: _icon(i, selected, color: color),
                  label: label,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
