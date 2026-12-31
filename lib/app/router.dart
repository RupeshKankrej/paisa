import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/theme/motion.dart';
import '../data/providers.dart';
import '../features/budgets/budget_screen.dart';
import '../features/budgets/categories_screen.dart';
import '../features/dashboards/dashboards_screen.dart';
import '../features/expenses/expenses_screen.dart';
import '../features/settings/accounts_screen.dart';
import '../features/settings/settings_screen.dart';
import 'shell_widgets.dart';

final router = GoRouter(
  initialLocation: '/expenses',
  redirect: (context, state) => widgetLink(state.uri),
  routes: [
    StatefulShellRoute(
      builder: (context, state, shell) => _TabShell(shell: shell),
      navigatorContainerBuilder: (context, shell, children) =>
          _SlidingTabs(index: shell.currentIndex, children: children),
      branches: [
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/expenses',
              builder: (context, state) => ExpensesScreen(
                addRequest: state.uri.queryParameters['add'],
                addIncome: state.uri.queryParameters['type'] == 'income',
                addCategory: int.tryParse(
                  state.uri.queryParameters['category'] ?? '',
                ),
              ),
            ),
          ],
        ),
        _tab('/categories', const CategoriesScreen()),
        StatefulShellBranch(
          routes: [
            GoRoute(
              path: '/budget',
              builder: (context, state) => BudgetScreen(
                buyRequest: state.uri.queryParameters['buy'],
                buyWish: int.tryParse(state.uri.queryParameters['id'] ?? ''),
              ),
            ),
          ],
        ),
        _tab('/dashboards', const DashboardsScreen()),
        _tab('/accounts', const AccountsScreen()),
      ],
    ),
    GoRoute(
      path: '/settings',
      builder: (context, state) => const SettingsScreen(),
    ),
  ],
);

/// Where a widget tap goes (SPEC 6), and the buying check from its shortcut or a
/// reminder (SPEC 5.31). Each link that opens a sheet gets a new value, so a
/// second tap opens it again.
String? widgetLink(Uri uri) {
  if (uri.scheme != 'paisa') return null;
  String sheet(String path, String request) => Uri(
    path: path,
    queryParameters: {
      ...uri.queryParameters,
      request: '${DateTime.now().microsecondsSinceEpoch}',
    },
  ).toString();
  return switch (uri.host) {
    'add' => sheet('/expenses', 'add'),
    'buy' => sheet('/budget', 'buy'),
    'budget' => '/budget',
    'dashboards' => '/dashboards',
    _ => '/expenses',
  };
}

StatefulShellBranch _tab(String path, Widget screen) => StatefulShellBranch(
  routes: [GoRoute(path: path, builder: (context, state) => screen)],
);

const _navItems = <PillNavItem>[
  (
    icon: Icons.receipt_long_outlined,
    selectedIcon: Icons.receipt_long,
    label: 'Activity',
  ),
  (
    icon: Icons.pie_chart_outline,
    selectedIcon: Icons.pie_chart,
    label: 'Summary',
  ),
  (
    icon: Icons.account_balance_wallet_outlined,
    selectedIcon: Icons.account_balance_wallet,
    label: 'Budget',
  ),
  (
    icon: Icons.bar_chart_outlined,
    selectedIcon: Icons.bar_chart,
    label: 'Analytics',
  ),
  (
    icon: Icons.account_balance_outlined,
    selectedIcon: Icons.account_balance,
    label: 'Accounts',
  ),
];

class _TabShell extends ConsumerWidget {
  const _TabShell({required this.shell});

  final StatefulNavigationShell shell;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void tuck(bool value) => ref.read(fabTuckedProvider.notifier).state = value;
    // No tab has a text field of its own; the keyboard only comes with sheets
    // and dialogs on the root navigator, which read the inset themselves. So
    // the tabs ignore it, and the + button stays put under an open sheet.
    return Scaffold(
      extendBody: true, // lists scroll under the floating pill
      resizeToAvoidBottomInset: false,
      // The Builder's context has the bottom padding extendBody adds for the pill.
      body: Builder(
        builder: (context) => MediaQuery.removeViewInsets(
          context: context,
          removeBottom: true,
          // The + button moves aside while a list is scrolled down.
          child: NotificationListener<UserScrollNotification>(
            onNotification: (scroll) {
              final list = scroll.metrics;
              // A page sliding away can still be moving under the finger.
              final tab = scroll.context
                  ?.getInheritedWidgetOfExactType<TabScope>();
              if (list.axis != Axis.vertical || !(tab?.active ?? true)) {
                return false;
              }
              switch (scroll.direction) {
                case ScrollDirection.reverse:
                  tuck(list.maxScrollExtent > 0);
                case ScrollDirection.forward:
                  tuck(false);
                case ScrollDirection.idle:
                  // At rest at its top, a list always has the button.
                  if (list.pixels <= list.minScrollExtent) tuck(false);
              }
              return false;
            },
            // A list that no longer scrolls could never bring it back.
            child: NotificationListener<ScrollMetricsNotification>(
              onNotification: (scroll) {
                if (scroll.metrics.axis == Axis.vertical &&
                    scroll.metrics.maxScrollExtent <= 0) {
                  tuck(false);
                }
                return false;
              },
              child: shell,
            ),
          ),
        ),
      ),
      bottomNavigationBar: PillNavBar(
        items: _navItems,
        selectedIndex: shell.currentIndex,
        onSelected: (index) =>
            shell.goBranch(index, initialLocation: index == shell.currentIndex),
      ),
    );
  }
}

/// The tabs, kept alive as in an IndexedStack. Changing tab slides the old page
/// out and the new one in from the side it lies on (SPEC 5.15, reference 27).
class _SlidingTabs extends ConsumerStatefulWidget {
  const _SlidingTabs({required this.index, required this.children});

  final int index;
  final List<Widget> children;

  @override
  ConsumerState<_SlidingTabs> createState() => _SlidingTabsState();
}

class _SlidingTabsState extends ConsumerState<_SlidingTabs>
    with SingleTickerProviderStateMixin {
  late final _slide = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
    value: 1,
  )..addListener(_syncShifts);
  late final _eased = _slide.drive(CurveTween(curve: Curves.easeOutCubic));
  late final _shifts = [for (final _ in widget.children) ValueNotifier(0.0)];
  late final _entries = List.filled(widget.children.length, 0);
  late int _from = widget.index;

  /// Where a page sits now, in screen widths from its place.
  double _offset(int i) {
    final direction = widget.index > _from ? 1.0 : -1.0;
    if (i == widget.index) return direction * (1 - _eased.value);
    if (i == _from) return -direction * _eased.value;
    return 0;
  }

  void _syncShifts() {
    final width = MediaQuery.sizeOf(context).width;
    for (final (i, shift) in _shifts.indexed) {
      shift.value = _offset(i) * width;
    }
  }

  @override
  void didUpdateWidget(_SlidingTabs old) {
    super.didUpdateWidget(old);
    if (widget.index == old.index) return;
    _from = old.index;
    _entries[widget.index]++;
    // Every tab opens with its + button; a provider cannot change mid-build.
    Future.microtask(() {
      if (mounted) ref.read(fabTuckedProvider.notifier).state = false;
    });
    if (context.reduceMotion) {
      _slide.value = 1;
    } else {
      _slide.forward(from: 0);
    }
    _syncShifts();
  }

  @override
  void dispose() {
    _slide.dispose();
    for (final shift in _shifts) {
      shift.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _slide,
    builder: (context, _) => Stack(
      fit: StackFit.expand,
      children: [
        for (final (i, child) in widget.children.indexed) _branch(i, child),
      ],
    ),
  );

  Widget _branch(int i, Widget child) {
    final visible = i == widget.index || (i == _from && _slide.isAnimating);
    return TickerMode(
      enabled: visible,
      child: Offstage(
        offstage: !visible,
        child: RepaintBoundary(
          child: FractionalTranslation(
            translation: Offset(visible ? _offset(i) : 0, 0),
            child: TabScope(
              active: i == widget.index,
              entries: _entries[i],
              shift: _shifts[i],
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
