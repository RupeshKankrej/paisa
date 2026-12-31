import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app/glass.dart';
import 'app/router.dart';
import 'core/theme/app_theme.dart';
import 'data/insights.dart';
import 'data/price_updates.dart';
import 'data/providers.dart';
import 'features/insights/review_screen.dart';

void main() {
  runApp(const ProviderScope(child: PaisaApp()));
}

class PaisaApp extends ConsumerStatefulWidget {
  const PaisaApp({super.key});

  @override
  ConsumerState<PaisaApp> createState() => _PaisaAppState();
}

class _PaisaAppState extends ConsumerState<PaisaApp> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        _drainInbox();
        _refreshPrices();
        ref.invalidate(widgetSummaryProvider);
        ref.invalidate(nowProvider);
        // Also when they are the same: iOS may allow them only since now.
        _setReminders(ref.read(remindersJsonProvider));
        ref.invalidate(glassProvider);
      },
    );
    _drainInbox();
    _refreshPrices();
    ref.listenManual(widgetSummaryProvider, (_, json) {
      if (json == null) return;
      ref
          .read(widgetPublisherProvider)(json)
          .catchError(
            (Object e) => debugPrint('Widget update failed: ${e.runtimeType}'),
          );
    }, fireImmediately: true);
    ref.listenManual(categoriesJsonProvider, (_, json) {
      if (json == null) return;
      ref
          .read(categoriesPublisherProvider)(json)
          .catchError(
            (Object e) =>
                debugPrint('Categories write failed: ${e.runtimeType}'),
          );
    }, fireImmediately: true);
    ref.listenManual(
      remindersJsonProvider,
      (_, json) => _setReminders(json),
      fireImmediately: true,
    );
    ref.listenManual(newPeriodProvider, (_, period) {
      if (period == null) return;
      _startPeriod(period.key, period.review).catchError(
        (Object e) => debugPrint('Month review failed: ${e.runtimeType}'),
      );
    }, fireImmediately: true);
  }

  // Noted before it is shown, so a review comes once whatever becomes of it.
  Future<void> _startPeriod(String key, String? review) async {
    await ref.read(databaseProvider).setSetting(seenPeriodKey, key);
    final context = router.routerDelegate.navigatorKey.currentContext;
    if (review != null && context != null && context.mounted) {
      openReview(context, review);
    }
  }

  void _setReminders(String? json) {
    if (json == null) return;
    ref
        .read(remindersPublisherProvider)(json)
        .catchError(
          (Object e) => debugPrint('Reminders failed: ${e.runtimeType}'),
        );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  // Does nothing unless the user turned automatic prices on (SPEC 5.23).
  void _refreshPrices() => ref
      .read(priceUpdatesProvider.notifier)
      .refreshIfDue()
      .catchError(
        (Object e) => debugPrint('Price refresh failed: ${e.runtimeType}'),
      );

  // Only the type is logged: database errors can quote bank messages. Unacked
  // lines stay in the inbox and are retried on the next resume.
  void _drainInbox() => ref
      .read(inboxDrainProvider)()
      .catchError(
        (Object e) => debugPrint('Inbox ingest failed: ${e.runtimeType}'),
      );

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title: 'Paisa',
      theme: appTheme(Brightness.light),
      darkTheme: appTheme(),
      themeMode: ref.watch(themeModeProvider).value ?? ThemeMode.system,
      routerConfig: router,
    );
  }
}
