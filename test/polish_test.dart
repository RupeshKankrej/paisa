import 'package:drift/drift.dart' show DatabaseConnection, Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/app/amount_keypad.dart';
import 'package:paisa/app/router.dart';
import 'package:paisa/app/shell_widgets.dart';
import 'package:paisa/core/month_key.dart';
import 'package:paisa/core/theme/app_theme.dart';
import 'package:paisa/core/theme/tokens.dart';
import 'package:paisa/data/database.dart';
import 'package:paisa/data/providers.dart';
import 'package:paisa/domain/models.dart';
import 'package:paisa/features/expenses/expenses_screen.dart';
import 'package:paisa/main.dart';

const small = Size(375, 667), iphone15 = Size(393, 852);

/// WCAG contrast ratio of two opaque colours.
double contrast(Color a, Color b) {
  final (x, y) = (a.computeLuminance() + 0.05, b.computeLuminance() + 0.05);
  return x > y ? x / y : y / x;
}

void main() {
  late AppDatabase db;
  final start = MonthKey.start(MonthKey.of(DateTime.now()));

  setUp(() {
    router.go('/expenses');
    db = AppDatabase(
      DatabaseConnection(
        NativeDatabase.memory(),
        closeStreamsSynchronously: true,
      ),
    );
  });
  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> add(int paise, {int? category = 2, int hour = 9}) =>
      db.addTransaction(
        TransactionsCompanion.insert(
          type: TransactionType.debit,
          amountPaise: paise,
          occurredAt: start.add(Duration(hours: hour)),
          source: TransactionSource.manual,
          categoryId: Value(category),
        ),
      );

  Future<void> pumpApp(
    WidgetTester tester, {
    Size size = iphone15,
    double text = 1,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          inboxDrainProvider.overrideWithValue(() async {}),
          widgetPublisherProvider.overrideWithValue((_) async {}),
          categoriesPublisherProvider.overrideWithValue((_) async {}),
        ],
        child: const PaisaApp(),
      ),
    );
    await settle(tester);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }

  Future<void> tab(WidgetTester tester, String label) async {
    await tester.tap(
      find.descendant(of: find.byType(PillNavBar), matching: find.text(label)),
    );
    await settle(tester);
  }

  final fab = find.byType(FloatingActionButton);

  testWidgets('the + button leaves as a list scrolls down and comes back', (
    tester,
  ) async {
    for (var i = 0; i < 20; i++) {
      await add(1000 + i);
    }
    await pumpApp(tester);
    final rest = tester.getCenter(fab);
    final screen = tester.getSize(find.byType(PaisaApp)).height;

    await tester.drag(find.byType(ExpensesScreen), const Offset(0, -300));
    await settle(tester);
    expect(tester.getTopLeft(fab).dy, greaterThanOrEqualTo(screen));

    await tester.drag(find.byType(ExpensesScreen), const Offset(0, 60));
    await settle(tester);
    expect(tester.getCenter(fab), rest);

    // Back at the top without a scroll up, as when the list is reset.
    final list = find.descendant(
      of: find.byType(ExpensesScreen),
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(list.first).position;
    final finger = await tester.startGesture(const Offset(200, 500));
    await finger.moveBy(const Offset(0, -100));
    await tester.pump();
    position.correctPixels(0);
    await finger.up();
    await settle(tester);
    expect(tester.getCenter(fab), rest);

    // A month with nothing to scroll could never bring it back.
    await tester.drag(find.byType(ExpensesScreen), const Offset(0, -300));
    await settle(tester);
    ProviderScope.containerOf(tester.element(find.byType(ExpensesScreen)))
        .read(pickedMonthProvider.notifier)
        .state = MonthKey.shift(
      MonthKey.of(start),
      -1,
    );
    await settle(tester);
    expect(tester.getCenter(fab), rest);

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('a tab opened by a link has its + button', (tester) async {
    for (var i = 0; i < 20; i++) {
      await add(1000 + i);
    }
    await pumpApp(tester);
    final rest = tester.getCenter(fab);
    await tester.drag(find.byType(ExpensesScreen), const Offset(0, -300));
    await settle(tester);
    router.go('/budget');
    await settle(tester);
    expect(tester.getCenter(fab), rest);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('the last row can be scrolled clear of the + button', (
    tester,
  ) async {
    for (var i = 0; i < 20; i++) {
      await add(1000 + i, hour: i + 1);
    }
    await pumpApp(tester);
    final rest = tester.getTopLeft(fab).dy;
    await tester.drag(find.byType(ExpensesScreen), const Offset(0, -5000));
    await settle(tester);
    expect(
      tester.getBottomLeft(find.byType(TransactionTile).last).dy,
      lessThanOrEqualTo(rest),
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('a scrolled list fades out under the clock', (tester) async {
    for (var i = 0; i < 20; i++) {
      await add(1000 + i);
    }
    await pumpApp(tester);
    double alpha() {
      final box = tester.widget<DecoratedBox>(
        find.byKey(const Key('top-fade')),
      );
      final gradient = (box.decoration as BoxDecoration).gradient!;
      return gradient.colors.first.a;
    }

    expect(alpha(), 0, reason: 'the header is untouched at rest');
    await tester.drag(find.byType(ExpensesScreen), const Offset(0, -300));
    await settle(tester);
    expect(alpha(), 1);
    expect(
      tester.getSize(find.byKey(const Key('top-fade'))).height,
      greaterThanOrEqualTo(kToolbarHeight),
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('the Budget ring is whole where the page scrolls', (
    tester,
  ) async {
    for (var id = 1; id < 6; id++) {
      await db.setBudget(1, id, null, 1000);
    }
    await pumpApp(tester, size: small);
    await tab(tester, 'Budget');
    final ring = tester.getRect(find.byKey(const Key('salary-left-ring')));
    final list = tester.getRect(
      find.ancestor(
        of: find.byKey(const Key('salary-left-ring')),
        matching: find.byType(ListView),
      ),
    );
    // Half of the 24-point stroke is drawn outside the box.
    expect(ring.top - 12, greaterThanOrEqualTo(list.top));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  testWidgets('a small iPhone shows the category strip in the add sheet', (
    tester,
  ) async {
    await pumpApp(tester, size: small);
    await tester.tap(fab);
    await settle(tester);
    final keypad = tester.getRect(find.byType(AmountKeypad));
    expect(find.text('🏠  Housing').hitTestable(), findsOneWidget);
    expect(
      tester.getBottomLeft(find.text('🏠  Housing')).dy,
      lessThan(keypad.top),
    );
    expect(find.text('Note').hitTestable(), findsOneWidget);
    expect(keypad.bottom, lessThanOrEqualTo(small.height));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });

  for (final (name, size) in [('small', small), ('iPhone 15', iphone15)]) {
    // 1.35 is the largest of iOS's normal text sizes. An overflow fails a test.
    testWidgets('large text fits on a $name screen', (tester) async {
      await db.setSalary(1, null, 10000000);
      await db.setBudget(1, 1, null, 2500000);
      await add(1234567);
      await add(120050, category: null);
      await pumpApp(tester, size: size, text: 1.35);
      for (final label in ['Summary', 'Budget', 'Analytics', 'Activity']) {
        await tab(tester, label);
      }
      await tester.tap(find.text('All categories'));
      await settle(tester);
      await tester.tap(find.byTooltip('Edit categories'));
      await settle(tester);
      await tester.tap(find.text('Housing').last);
      await settle(tester);
      await tester.tap(find.text('Delete'));
      await settle(tester);
      expect(find.text('Cancel').hitTestable(), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
  }

  testWidgets('VoiceOver can name Backspace, and keys are buttons', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              KeypadAmount('12', onChanged: (_) {}),
              AmountKeypad(onKey: (_) {}, onSubmit: () {}),
            ],
          ),
        ),
      ),
    );
    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
    expect(
      tester.getSemantics(find.bySemanticsLabel('Backspace')),
      isSemantics(isButton: true, hasTapAction: true, hasLongPressAction: true),
    );
    expect(
      tester.getSemantics(find.bySemanticsLabel('Decimal point')),
      isSemantics(isButton: true, hasTapAction: true),
    );
    handle.dispose();
  });

  testWidgets('swipe-back works under Reduce Motion', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => const Text('Second')),
            ),
            child: const Text('First'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('First'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      tester.getTopLeft(find.text('Second')).dx,
      0,
      reason: 'the page does not slide in',
    );
    await tester.pumpAndSettle();

    await tester.dragFrom(const Offset(5, 300), const Offset(600, 0));
    await tester.pumpAndSettle();
    expect(find.text('Second'), findsNothing);
    expect(find.text('First'), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });

  test('the clock is dark on the light theme and light on the dark one', () {
    Brightness? clock(Brightness theme) =>
        appTheme(theme).appBarTheme.systemOverlayStyle?.statusBarIconBrightness;
    expect(clock(Brightness.light), Brightness.dark);
    expect(clock(Brightness.dark), Brightness.light);
  });

  test('income and over-budget text is readable in both themes', () {
    for (final p in [AppPalette.dark, AppPalette.light]) {
      for (final text in [p.income, p.debit, p.textSecondary]) {
        for (final behind in [p.bg, p.surface]) {
          expect(contrast(text, behind), greaterThanOrEqualTo(4.5));
        }
      }
    }
    expect(contrast(Colors.white, AppColors.delete), greaterThan(4.5));
  });
}
