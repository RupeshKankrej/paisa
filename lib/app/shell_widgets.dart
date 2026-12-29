import 'dart:math';
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/money.dart';
import '../core/theme/motion.dart';
import '../core/theme/tokens.dart';
import '../data/providers.dart';
import '../features/expenses/transaction_sheet.dart';
import '../features/settings/account_picker.dart';
import 'glass.dart';

const _navHeight = 64.0;
const _navGap = 8.0;

/// App bar for a tab: settings button on the left, then the account the tab
/// shows, or a title.
AppBar tabAppBar({
  Widget title = const AccountSwitcher(),
  List<Widget>? actions,
  Widget? flexibleSpace,
}) => AppBar(
  flexibleSpace: flexibleSpace,
  leading: const _SettingsButton(),
  leadingWidth: 64,
  title: title,
  actions: actions,
);

/// App bar for a tab whose page scrolls under it, month dropdown in the page.
/// [top] is the page's colour at its very top, where that is not the background.
AppBar floatingTabAppBar({Color? top}) =>
    tabAppBar(flexibleSpace: _TopFade(top));

/// Fades a list out under the clock and settings button once it is scrolled.
class _TopFade extends StatefulWidget {
  const _TopFade(this.top);

  final Color? top;

  @override
  State<_TopFade> createState() => _TopFadeState();
}

class _TopFadeState extends State<_TopFade> {
  static const _appears = 40.0;

  /// About the Activity header's height, over which its colour reaches the
  /// background's.
  static const _headerHeight = 420.0;

  ScrollNotificationObserverState? _observer;
  var _offset = 0.0;

  void _onScroll(ScrollNotification scroll) {
    if (scroll.metrics.axis != Axis.vertical || scroll.depth != 0) return;
    final offset = scroll.metrics.pixels.clamp(0.0, _headerHeight);
    if (offset != _offset) setState(() => _offset = offset);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _observer?.removeListener(_onScroll);
    _observer = ScrollNotificationObserver.maybeOf(context)
      ?..addListener(_onScroll);
  }

  @override
  void dispose() {
    _observer?.removeListener(_onScroll);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bg = context.palette.bg;
    final color = Color.lerp(
      widget.top ?? bg,
      bg,
      _offset / _headerHeight,
    )!.withValues(alpha: (_offset / _appears).clamp(0.0, 1.0));
    return IgnorePointer(
      child: DecoratedBox(
        key: const Key('top-fade'),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            stops: const [0.55, 1],
            colors: [color, color.withValues(alpha: 0)],
          ),
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

/// Where a page under [floatingTabAppBar] starts, measured from a context above
/// its Scaffold, which has not yet added the bar to the insets.
double belowFloatingBar(BuildContext context) =>
    MediaQuery.paddingOf(context).top + kToolbarHeight;

/// List bottom padding that clears the pill nav and the FAB above it.
EdgeInsets listClearance(BuildContext context) =>
    EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom + 88);

class _SettingsButton extends StatelessWidget {
  const _SettingsButton();

  @override
  Widget build(BuildContext context) => StayPut(
    child: Center(
      child: GlassSurface(
        borderRadius: BorderRadius.circular(AppRadii.round),
        child: IconButton(
          tooltip: 'Settings',
          icon: Icon(Icons.settings, color: context.palette.textPrimary),
          onPressed: () => context.push('/settings'),
        ),
      ),
    ),
  );
}

/// The round add button every tab shows, lifted clear of the pill nav.
class AddFab extends ConsumerStatefulWidget {
  const AddFab({super.key});

  @override
  ConsumerState<AddFab> createState() => _AddFabState();
}

class _AddFabState extends ConsumerState<AddFab> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Reading the view does not subscribe to it, and the first frame on a phone
  // can have no safe area yet, which left the button under the pill.
  @override
  void didChangeMetrics() => setState(() {});

  @override
  Widget build(BuildContext context) => StayPut(
    child: AnimatedSlide(
      // Down past the pill nav and off the screen.
      offset: Offset(0, ref.watch(fabTuckedProvider) ? 1.2 : 0),
      duration: context.motion(),
      curve: Curves.easeOut,
      child: Padding(
        // A Scaffold strips safe-area insets from its FAB, so ask the view. Less 16,
        // the margin the Scaffold already leaves below a FAB.
        padding: EdgeInsets.only(
          bottom:
              max(
                MediaQueryData.fromView(View.of(context)).viewPadding.bottom,
                _navGap,
              ) +
              _navHeight +
              12 -
              16,
        ),
        child: GlassSurface(
          borderRadius: BorderRadius.circular(AppRadii.round),
          color: context.palette.accent,
          opacity: 0.78,
          child: FloatingActionButton(
            heroTag: null, // one per tab, all alive in the shell's IndexedStack
            tooltip: 'Add transaction',
            backgroundColor: Colors.transparent,
            elevation: 0,
            highlightElevation: 0,
            onPressed: () {
              HapticFeedback.lightImpact();
              openTransactionSheet(context, ref);
            },
            child: const Icon(Icons.add),
          ),
        ),
      ),
    ),
  );
}

/// The large amount under a month dropdown. Long amounts shrink to fit.
class HeroAmount extends StatelessWidget {
  const HeroAmount(this.paise, {super.key});

  final int paise;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: CountUpMoney(
        paise,
        style: Theme.of(context).textTheme.displayLarge,
      ),
    ),
  );
}

/// An amount that counts to its new value when it changes (SPEC 5.15).
class CountUpMoney extends StatelessWidget {
  const CountUpMoney(this.paise, {super.key, this.style});

  final int paise;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<int>(
    tween: IntTween(end: paise),
    duration: context.motion(),
    curve: Curves.easeOut,
    builder: (context, value, _) => Text(Money.format(value), style: style),
  );
}

/// A small count or percentage beside an amount.
class Pill extends StatelessWidget {
  const Pill(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: context.palette.surfaceRaised,
      borderRadius: BorderRadius.circular(AppRadii.chip),
    ),
    child: Text(text, style: Theme.of(context).textTheme.bodySmall),
  );
}

/// Rows in one rounded card with hairlines between them.
class GroupedCard extends StatelessWidget {
  const GroupedCard({
    super.key,
    required this.children,
    this.margin = const EdgeInsets.symmetric(horizontal: 16),
  });

  final List<Widget> children;
  final EdgeInsets margin;

  @override
  Widget build(BuildContext context) => Card(
    margin: margin,
    child: Column(
      children: [
        for (final (i, child) in children.indexed) ...[
          if (i > 0) const Divider(),
          child,
        ],
      ],
    ),
  );
}

/// The last row of a card, which adds to it.
class AddRow extends StatelessWidget {
  const AddRow(this.label, {super.key, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: context.palette.surfaceRaised,
        borderRadius: BorderRadius.circular(AppRadii.chip),
      ),
      child: const Icon(Icons.add),
    ),
    title: Text(label, style: TextStyle(color: context.palette.textSecondary)),
    onTap: onTap,
  );
}

/// A row's name with its amounts at the end. At large text sizes the amounts go
/// under the name, as side by side they leave it no room. In a ListTile this is
/// the title: a trailing widget is never let grow past 56 points.
class NameAndAmounts extends StatelessWidget {
  const NameAndAmounts({super.key, required this.name, required this.amounts});

  final Widget name;
  final Widget amounts;

  @override
  Widget build(BuildContext context) => largeText(context)
      ? Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 4,
          children: [
            name,
            Align(alignment: Alignment.centerRight, child: amounts),
          ],
        )
      : Row(
          spacing: 16,
          children: [
            Expanded(child: name),
            amounts,
          ],
        );
}

/// Two or three lines of a row, each with its own figure at the end, so a wide
/// caption takes no room from the name. At large text sizes the figures go
/// under the lines.
class PairedLines extends StatelessWidget {
  const PairedLines({super.key, required this.lines, required this.figures});

  final List<Widget> lines;
  final List<Widget> figures;

  @override
  Widget build(BuildContext context) => largeText(context)
      ? NameAndAmounts(
          name: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 2,
            children: lines,
          ),
          amounts: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            spacing: 2,
            children: figures,
          ),
        )
      : Column(
          spacing: 2,
          children: [
            for (final (i, line) in lines.indexed)
              Row(
                spacing: 8,
                children: [
                  Expanded(child: line),
                  ?figures.elementAtOrNull(i),
                ],
              ),
          ],
        );
}

/// One of a few choices, outlined when it is the one.
class ChoiceTile extends StatelessWidget {
  const ChoiceTile({
    super.key,
    required this.label,
    required this.detail,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final String detail;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    child: Material(
      color: context.palette.surfaceRaised,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.chip),
        side: selected
            ? BorderSide(color: context.palette.textPrimary, width: 2)
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 2,
            children: [
              Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(detail, style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Whether the text size is past iOS's normal steps, where a row laid out for
/// one line runs out of width.
bool largeText(BuildContext context) =>
    MediaQuery.textScalerOf(context).scale(1) > 1.2;

/// Axis labels and calendar cells sit in fixed space, so they grow only a little.
TextScaler chartTextScaler(BuildContext context) =>
    MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.2);

typedef PillNavItem = ({IconData icon, IconData selectedIcon, String label});

/// The floating bottom nav (SPEC 5.12). Its selector is a lens that lifts out of
/// the bar while it travels, follows a drag along the bar and springs to a tab
/// (SPEC 5.15).
class PillNavBar extends StatefulWidget {
  const PillNavBar({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onSelected,
  });

  final List<PillNavItem> items;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  State<PillNavBar> createState() => _PillNavBarState();
}

class _PillNavBarState extends State<PillNavBar> with TickerProviderStateMixin {
  static const _inset = 14.0; // the selector overhangs its tab at the ends
  static const _padding = 4.0;

  // Quick and with no bounce: reference 27 crosses a tab in about 100 ms.
  static const _spring = SpringDescription(
    mass: 1,
    stiffness: 420,
    damping: 40,
  );

  /// The selector's position in tabs, so 1.5 is halfway from the second to the third.
  late final _position = AnimationController.unbounded(
    vsync: this,
    value: widget.selectedIndex.toDouble(),
  );

  // Up at once, down slowly: the lens clears into the pill after it has arrived.
  late final _lift = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 90),
    reverseDuration: const Duration(milliseconds: 280),
  );

  // A finger on it swells it past the bar; a tap stays level with the bar.
  late final _hold = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 120),
  );
  late int _target;
  var _dragging = false;
  var _slot = 1.0;

  @override
  void initState() {
    super.initState();
    _target = widget.selectedIndex;
    _position.addListener(() {
      if (!_dragging &&
          _lift.status != AnimationStatus.reverse &&
          (_position.value - _target).abs() < 0.04) {
        _lift.reverse();
      }
    });
  }

  @override
  void didUpdateWidget(PillNavBar old) {
    super.didUpdateWidget(old);
    if (widget.selectedIndex != _target && !_dragging) {
      _glideTo(widget.selectedIndex);
    }
  }

  @override
  void dispose() {
    _position.dispose();
    _lift.dispose();
    _hold.dispose();
    super.dispose();
  }

  void _glideTo(int index, {double velocity = 0}) {
    _target = index;
    if (context.reduceMotion) {
      _position.value = index.toDouble();
      _lift.value = 0;
      return;
    }
    _lift.forward();
    _position.animateWith(
      SpringSimulation(_spring, _position.value, index.toDouble(), velocity),
    );
  }

  void _dragStart(DragStartDetails _) {
    _dragging = true;
    _position.stop();
    _lift.forward();
    _hold.forward();
  }

  void _dragUpdate(DragUpdateDetails details) {
    _position.value = (_position.value + details.delta.dx / _slot).clamp(
      -0.25,
      widget.items.length - 0.75,
    );
  }

  void _dragEnd(DragEndDetails details) {
    _dragging = false;
    _hold.reverse();
    final velocity = details.velocity.pixelsPerSecond.dx / _slot;
    // A flick carries on to where it would land, as a scroll does.
    final index = (_position.value + velocity * 0.12).round().clamp(
      0,
      widget.items.length - 1,
    );
    _glideTo(index, velocity: velocity);
    if (index != widget.selectedIndex) widget.onSelected(index);
  }

  void _dragCancel() {
    _dragging = false;
    _hold.reverse();
    _glideTo(widget.selectedIndex);
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    final reduced = context.reduceMotion;
    return SafeArea(
      minimum: const EdgeInsets.fromLTRB(16, 0, 16, _navGap),
      child: SizedBox(
        height: _navHeight,
        child: LayoutBuilder(
          builder: (context, constraints) {
            _slot = (constraints.maxWidth - _inset * 2) / items.length;
            return GestureDetector(
              onHorizontalDragStart: reduced ? null : _dragStart,
              onHorizontalDragUpdate: reduced ? null : _dragUpdate,
              onHorizontalDragEnd: reduced ? null : _dragEnd,
              onHorizontalDragCancel: reduced ? null : _dragCancel,
              child: AnimatedBuilder(
                animation: Listenable.merge([_position, _lift, _hold]),
                builder: (context, _) {
                  final lift = Curves.easeOut.transform(_lift.value);
                  final hold = Curves.easeOut.transform(_hold.value);
                  final center = _inset + _slot * (_position.value + 0.5);
                  // It stretches along its travel and thins, like a drop.
                  final stretch = (_position.velocity.abs() * 0.015).clamp(
                    0.0,
                    0.12,
                  );
                  final restHeight = _navHeight - _padding * 2;
                  final liftedHeight = lerpDouble(
                    _navHeight * 1.03,
                    _navHeight * 1.22,
                    hold,
                  )!;
                  final width =
                      lerpDouble(_slot * 1.2, _slot * 1.5, lift)! *
                      (1 + stretch);
                  final height =
                      lerpDouble(restHeight, liftedHeight, lift)! *
                      (1 - stretch / 2);
                  Positioned place(Widget child) => Positioned(
                    left: center - width / 2,
                    top: (_navHeight - height) / 2,
                    width: width,
                    height: height,
                    child: IgnorePointer(child: child),
                  );
                  final lit = _position.value.round();
                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(
                        // The whole bar swells a little as the lens lifts.
                        child: Transform.scale(
                          scaleX: 1 + 0.02 * lift,
                          child: GlassSurface(
                            borderRadius: BorderRadius.circular(AppRadii.round),
                            // Flat, plain surface would match the cards and the
                            // pill would vanish.
                            color: context.palette.surfaceRaised,
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: [
                                place(
                                  DecoratedBox(
                                    key: const Key('nav-pill'),
                                    decoration: BoxDecoration(
                                      color: context.palette.bg.withValues(
                                        alpha: 0.85 * (1 - lift),
                                      ),
                                      borderRadius: BorderRadius.circular(
                                        AppRadii.round,
                                      ),
                                    ),
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: _inset,
                                    vertical: _padding,
                                  ),
                                  child: Row(
                                    children: [
                                      for (final (i, item) in items.indexed)
                                        Expanded(
                                          child: _PillNavButton(
                                            item: item,
                                            selected: i == widget.selectedIndex,
                                            lit: i == lit,
                                            onTap: () => widget.onSelected(i),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      // Above the bar, so it bends the icons and overhangs.
                      if (lift > 0) place(GlassLens(strength: lift)),
                    ],
                  );
                },
              ),
            );
          },
        ),
      ),
    );
  }
}

class _PillNavButton extends StatelessWidget {
  const _PillNavButton({
    required this.item,
    required this.selected,
    required this.lit,
    required this.onTap,
  });

  final PillNavItem item;
  final bool selected;

  /// Under the selector now, which during a drag is not yet [selected].
  final bool lit;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = lit
        ? context.palette.textPrimary
        : context.palette.textSecondary;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: Colors.transparent, // the selector sits behind
        borderRadius: BorderRadius.circular(AppRadii.round),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(lit ? item.selectedIcon : item.icon, color: color, size: 24),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  item.label,
                  // Fixed, as in an iOS tab bar: larger labels run off the pill.
                  textScaler: TextScaler.noScaling,
                  style: TextStyle(
                    color: color,
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
