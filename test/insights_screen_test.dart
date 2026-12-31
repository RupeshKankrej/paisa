import 'dart:io';

import 'package:drift/drift.dart'
    show DatabaseConnection, Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/app/router.dart';
import 'package:paisa/data/database.dart';
import 'package:paisa/data/insights.dart';
import 'package:paisa/data/providers.dart';
import 'package:paisa/domain/models.dart';
import 'package:paisa/features/insights/insights_screen.dart';
import 'package:paisa/features/insights/review_screen.dart';
import 'package:paisa/features/settings/data_transfer.dart';
import 'package:paisa/main.dart';

/// Insights and the month review (SPEC 5.35) on screen. Every name and amount
/// is invented.
void main() {
  // prepareRestore opens a second database on purpose, on its own file.
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late AppDatabase db;
  // Day 16 of the 31 from 28 December.
  final today = DateTime(2027, 1, 12, 9);
  const food = 2, groceries = 3, savings = 2;

  // As wide as on a phone, which the tests' own font is not.
  setUpAll(() async {
    final fonts = Directory(
      '${Platform.environment['FLUTTER_ROOT']}'
      '/bin/cache/artifacts/material_fonts',
    );
    for (final (family, files) in [
      ('Roboto', ['Regular', 'Medium', 'Bold'].map((w) => 'Roboto-$w.ttf')),
      ('MaterialIcons', ['MaterialIcons-Regular.otf']),
    ]) {
      final loader = FontLoader(family);
      for (final file in files) {
        final bytes = File('${fonts.path}/$file').readAsBytesSync();
        loader.addFont(Future.value(ByteData.sublistView(bytes)));
      }
      await loader.load();
    }
  });

  setUp(() {
    db = AppDatabase(
      DatabaseConnection(
        NativeDatabase.memory(),
        closeStreamsSynchronously: true,
      ),
    );
  });
  tearDown(() => db.close());

  Future<int> spend(int rupees, DateTime at, {int? category, String? name}) =>
      db.addTransaction(
        TransactionsCompanion.insert(
          type: TransactionType.debit,
          amountPaise: rupees * 100,
          occurredAt: at,
          source: TransactionSource.manual,
          categoryId: Value(category),
          counterparty: Value(name),
        ),
      );

  /// Salary 50,000. Each period from 28 September: Food 6,000, Groceries 4,000
  /// and Rent 20,000, so 20,000 left, less 5,000 to savings in December's.
  /// From 28 December: Food 8,000, Groceries 1,000, Rent 22,000, ten of 200 and
  /// 2,000 invested, so 15,000 left.
  Future<void> months({bool october = true}) => db.transaction(() async {
    await db.setSalaryDay(28);
    await db.setSalary(1, null, 5000000);
    await db.saveAccount(
      name: 'Rainy day',
      kind: AccountKind.savings,
      emoji: '🏦',
      color: 1,
      last4: null,
    );
    await db.saveBill(
      BillsCompanion.insert(
        accountId: 1,
        name: 'Rent',
        emoji: '🏠',
        amountPaise: 2000000,
        dueDay: 5,
        startsOn: DateTime(2026, 10),
      ),
    );
    for (final (month, day, rent, onFood, onGroceries) in [
      if (october) ('2026-10', DateTime(2026, 9, 28), 20000, 6000, 4000),
      ('2026-11', DateTime(2026, 10, 28), 20000, 6000, 4000),
      ('2026-12', DateTime(2026, 11, 28), 20000, 6000, 4000),
      ('2027-01', DateTime(2026, 12, 28), 22000, 8000, 1000),
    ]) {
      await spend(onFood, day, category: food, name: 'Food of $month');
      await spend(onGroceries, day, category: groceries);
      final paid = await spend(rent, day.add(const Duration(days: 7)));
      await db.linkPayment(1, month, paid, byUser: true);
    }
    await db.addTransfer(
      TransfersCompanion.insert(
        fromAccount: 1,
        toAccount: savings,
        amountPaise: 500000,
        occurredAt: DateTime(2026, 12, 10),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await spend(200, DateTime(2027, 1, 2), name: 'Tea $i');
    }
    final fund = await db.addHolding(
      name: 'Sample fund',
      kind: HoldingKind.fund,
      code: null,
    );
    await db.saveTrade(
      TradesCompanion.insert(
        holdingId: fund,
        type: TradeType.buy,
        unitsE4: 100000,
        amountPaise: 200000,
        occurredAt: DateTime(2027, 1, 3),
        accountId: const Value(1),
      ),
    );
  });

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> pump(
    WidgetTester tester, {
    String month = '2027-01',
    DateTime? now,
  }) async {
    tester.view.physicalSize = const Size(600, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    router.go('/categories');
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(), // a new opening of the app, not a rebuild
        overrides: [
          databaseProvider.overrideWithValue(db),
          nowProvider.overrideWithValue(now ?? today),
          pickedMonthProvider.overrideWith((ref) => month),
          inboxDrainProvider.overrideWithValue(() async {}),
          widgetPublisherProvider.overrideWithValue((_) async {}),
          categoriesPublisherProvider.overrideWithValue((_) async {}),
          remindersPublisherProvider.overrideWithValue((_) async {}),
        ],
        child: const PaisaApp(),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await settle(tester);
  }

  final card = find.byKey(const Key('insight-card'));
  final page = find.byType(InsightsScreen);
  Finder on(Finder parent, String text) => find.descendant(
    of: parent,
    matching: find.textContaining(text, findRichText: true),
  );
  Finder inPage(String text) => on(page, text);
  List<String> titles(WidgetTester tester) => [
    for (final tile in tester.widgetList<InsightTile>(find.byType(InsightTile)))
      tile.words.title,
  ];

  Future<void> hide(WidgetTester tester, String title) => tap(
    tester,
    find.descendant(
      of: find.ancestor(
        of: find.text(title),
        matching: find.byType(InsightTile),
      ),
      matching: find.text('Not useful'),
    ),
  );

  /// The insights on their page, all reached by hiding the ones before them.
  Future<void> openPage(WidgetTester tester) async {
    await pump(tester);
    await tap(tester, card);
    expect(page, findsOneWidget);
  }

  testWidgets('the card has the first insight and how many there are', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await months();
      await db.setBudget(1, food, null, 1000000);
    });
    await pump(tester);
    expect(on(card, 'may pass its limit'), findsOneWidget);
    expect(on(card, '4 insights'), findsOneWidget);
    await tap(tester, card);
    expect(titles(tester), [
      'Food may pass its limit',
      'Food is above usual',
      'Rent went up',
      'Well done: Groceries is below usual',
    ]);
    // 8,000 in 16 days is 15,500 in 31; 2,000 for 16 days is 125 a day.
    expect(
      inPage('₹8,000 so far. At this pace it is about ₹15,500'),
      findsOneWidget,
    );
    expect(inPage('Keep it under ₹125 a day.'), findsOneWidget);
    expect(inPage('₹8,000 by day 16, usually about ₹6,000.'), findsOneWidget);
    expect(
      inPage('₹22,000, ₹2,000 more than the ₹20,000 before.'),
      findsOneWidget,
    );
    expect(inPage('₹1,000 by day 16, usually about ₹4,000.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('"Not useful" hides a kind, and it can be brought back', (
    tester,
  ) async {
    await tester.runAsync(months);
    await openPage(tester);
    expect(titles(tester), [
      'Food is above usual',
      'Rent went up',
      '10 small expenses add up',
      'Well done: Groceries is below usual',
    ]);
    await hide(tester, 'Food is above usual');
    await tap(tester, find.byTooltip('Not useful'));
    expect(titles(tester), [
      'Rent went up',
      '10 small expenses add up',
      'You could save ₹7,500 more a month',
    ]);
    expect(
      await tester.runAsync(() => db.setting(hiddenInsightsKey)),
      'aboveUsual,wellDone',
    );
    await tap(tester, find.text('Bring back').first);
    expect(titles(tester).first, 'Food is above usual');
    await tap(tester, find.text('Bring back'));
    expect(titles(tester), hasLength(4));
    expect(find.text('Bring back'), findsNothing);
    expect(await tester.runAsync(() => db.setting(hiddenInsightsKey)), isNull);
  });

  testWidgets('no card for another month, a new user or an empty account', (
    tester,
  ) async {
    await tester.runAsync(months);
    await pump(tester, month: '2026-12');
    expect(card, findsNothing);
    await tester.runAsync(() => db.setCurrentAccount(savings));
    await pump(tester);
    expect(card, findsNothing);
  });

  testWidgets('with two full periods only a limit and a bill can appear', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await months(october: false);
      await db.setBudget(1, food, null, 1000000);
      await db.setSetting(investMonthlyKey, '500000');
    });
    await openPage(tester);
    expect(titles(tester), ['Food may pass its limit', 'Rent went up']);
  });

  group('what an insight offers:', () {
    final sheet = find.byType(BottomSheet);

    testWidgets('its expenses, only those in the sum', (tester) async {
      await tester.runAsync(months);
      await openPage(tester);
      await tap(tester, find.text('See its expenses'));
      expect(on(sheet, 'Food of 2027-01'), findsOneWidget);
      expect(on(sheet, 'Food of 2026-12'), findsNothing);
      expect(on(sheet, '28 Dec'), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const Key('day-total'))).data,
        '-₹8,000.00',
      );
      await tap(tester, find.byTooltip('Close'));
      await tap(tester, find.text('See them'));
      expect(on(sheet, 'Tea '), findsNWidgets(10));
    });

    testWidgets('the bill, starting on the new amount', (tester) async {
      await tester.runAsync(months);
      await openPage(tester);
      await tap(tester, find.text('Change the bill'));
      expect(
        find.descendant(of: sheet, matching: find.text('22000')),
        findsOneWidget,
      );
      await tap(tester, find.widgetWithText(FilledButton, 'Save'));
      final bill = await tester.runAsync(() => db.select(db.bills).getSingle());
      expect(bill!.amountPaise, 2200000);
      expect(titles(tester), isNot(contains('Rent went up')));
    });

    testWidgets('the limit of the current month', (tester) async {
      await tester.runAsync(() async {
        await months();
        await db.setBudget(1, food, null, 1000000);
      });
      await openPage(tester);
      await tap(tester, find.text('See the limit'));
      expect(on(sheet, 'Food monthly budget'), findsOneWidget);
      expect(on(sheet, 'January only'), findsOneWidget);
    });

    Future<void> saveMore(WidgetTester tester) async {
      await tester.runAsync(
        () => db.setSetting(hiddenInsightsKey, 'aboveUsual,billUp,smallOnes'),
      );
      await openPage(tester);
      // 20,000, 20,000 and 15,000 were left.
      expect(inPage('At least ₹15,000 was left'), findsOneWidget);
    }

    testWidgets('a transfer, filled in', (tester) async {
      await tester.runAsync(months);
      await saveMore(tester);
      await tap(tester, find.text('Transfer to Rainy day'));
      expect(on(sheet, '₹7,500'), findsOneWidget);
      await tap(tester, find.byKey(const Key('key-save')));
      final saved = await tester.runAsync(() => db.select(db.transfers).get());
      expect(
        (saved!.last.fromAccount, saved.last.toAccount, saved.last.amountPaise),
        (1, savings, 750000),
      );
    });

    testWidgets('a larger plan for a goal', (tester) async {
      await tester.runAsync(() async {
        await months();
        await db.saveGoal(
          GoalsCompanion.insert(
            accountId: savings,
            fromAccountId: 1,
            name: 'New laptop',
            emoji: '💻',
            color: 1,
            targetPaise: 6000000,
            startPaise: 100000,
            plannedPaise: 200000,
          ),
        );
      });
      await saveMore(tester);
      await tap(tester, find.text('Plan more for New laptop'));
      await tap(tester, find.widgetWithText(FilledButton, 'Save'));
      final goal = await tester.runAsync(() => db.select(db.goals).getSingle());
      expect(goal!.plannedPaise, 950000);
    });

    testWidgets('an investment the user picks, with no amount', (tester) async {
      await tester.runAsync(() async {
        await months();
        await db.setSetting(
          hiddenInsightsKey,
          'aboveUsual,billUp,smallOnes,saveMore',
        );
      });
      await pump(tester);
      // Only once the user has set an amount.
      expect(on(card, '1 insight'), findsOneWidget);
      await tap(tester, card);
      await tap(tester, find.text('To invest every month'));
      await tester.enterText(find.byType(TextFormField), '5000');
      await tap(tester, find.text('Save'));
      expect(titles(tester).first, '₹3,000 left to invest');
      expect(inPage('₹2,000 of the ₹5,000 you set'), findsOneWidget);
      expect(inPage('Sample fund'), findsNothing);
      await tap(tester, find.text('Add an investment'));
      await tap(tester, find.text('Sample fund'));
      expect(on(sheet, 'Amount paid'), findsOneWidget);
      expect(on(sheet, '3,000'), findsNothing);
    });
  });

  group('the month review', () {
    final review = find.byType(ReviewScreen);
    Future<String?> seen(WidgetTester tester) =>
        tester.runAsync<String?>(() => db.setting(seenPeriodKey));

    testWidgets('comes once in each new period', (tester) async {
      await tester.runAsync(months);
      // The first time, Paisa only notes the period.
      await pump(tester, now: DateTime(2027, 1, 27, 23));
      expect(review, findsNothing);
      expect(await seen(tester), '2027-01');
      await pump(tester, now: DateTime(2027, 1, 28));
      expect(review, findsOneWidget);
      expect(on(review, 'January 2027'), findsOneWidget);
      expect(await seen(tester), '2027-02');
      await tap(tester, find.byType(BackButton));
      expect(review, findsNothing);
      await pump(tester, now: DateTime(2027, 1, 28, 1));
      expect(review, findsNothing);
      await pump(tester, now: DateTime(2027, 2, 27));
      expect(review, findsNothing);
      // Nothing was entered in February's.
      await pump(tester, now: DateTime(2027, 2, 28));
      expect(review, findsNothing);
      expect(await seen(tester), '2027-03');
    });

    testWidgets('waits for a sheet to close', (tester) async {
      await tester.runAsync(() async {
        await months();
        await db.setSetting(seenPeriodKey, '2026-12');
      });
      await pump(tester, now: DateTime(2026, 12, 27));
      expect(review, findsNothing);
      final scope = ProviderScope.containerOf(
        tester.element(find.byType(PaisaApp)),
      );
      scope.read(transactionSheetOpenProvider.notifier).state = true;
      await tester.runAsync(() => db.setSetting(seenPeriodKey, '2026-11'));
      await settle(tester);
      expect(review, findsNothing);
      scope.read(transactionSheetOpenProvider.notifier).state = false;
      await settle(tester);
      expect(review, findsOneWidget);
    });

    testWidgets('another salary day never brings an earlier one', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await months();
        await db.setSetting(seenPeriodKey, '2027-02');
      });
      await pump(tester);
      expect(review, findsNothing);
      expect(await seen(tester), '2027-01');
    });

    testWidgets('has the figures worked by hand, and one thing to try', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await months();
        await db.setSetting(seenPeriodKey, '2027-01');
        for (final (name, state, decided) in [
          ('Drone', WishState.skipped, DateTime(2027, 1, 10)),
          ('Tent', WishState.skipped, DateTime(2027, 1, 27, 20)),
          ('Kite', WishState.skipped, DateTime(2027, 1, 28)),
          ('Lamp', WishState.bought, DateTime(2027, 1, 10)),
        ]) {
          await db.saveWish(
            WishesCompanion.insert(
              accountId: 1,
              name: name,
              emoji: '🛍️',
              pricePaise: 400000,
              state: Value(state),
              decidedAt: Value(decided),
            ),
          );
        }
      });
      await pump(tester, now: DateTime(2027, 1, 28, 8));
      // 50,000 less 33,000 spent and 2,000 invested.
      expect(on(review, '₹15,000.00'), findsOneWidget);
      expect(on(review, '₹50,000.00'), findsOneWidget);
      expect(on(review, '₹33,000.00'), findsOneWidget);
      expect(on(review, '₹2,000.00'), findsOneWidget);
      expect(on(review, 'Transferred'), findsNothing);
      expect(on(review, '₹2,000 more than December'), findsOneWidget);
      expect(on(review, '₹6,000 → ₹8,000'), findsOneWidget);
      expect(on(review, '₹3,000 less than December'), findsOneWidget);
      expect(on(review, 'Drone'), findsOneWidget);
      expect(on(review, 'Tent'), findsOneWidget);
      expect(on(review, 'Kite'), findsNothing);
      expect(on(review, 'Lamp'), findsNothing);
      expect(on(review, '₹8,000.00'), findsOneWidget); // both together
      // 20,000, 15,000 and 15,000 were left.
      expect(on(review, 'save ₹7,500 more'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tap(tester, find.text('Do this'));
      expect(on(find.byType(BottomSheet), '₹7,500'), findsOneWidget);
    });

    testWidgets('tries Above usual next, then Limit', (tester) async {
      await tester.runAsync(() async {
        await months();
        await db.setBudget(1, food, null, 700000);
        await db.setSetting(hiddenInsightsKey, 'saveMore');
        await db.setSetting(seenPeriodKey, '2027-01');
      });
      await pump(tester, now: DateTime(2027, 1, 28));
      expect(on(review, 'Food was above usual'), findsOneWidget);
      expect(on(review, '₹8,000, usually about ₹6,000.'), findsOneWidget);
      await tester.runAsync(
        () => db.setSetting(hiddenInsightsKey, 'saveMore,aboveUsual'),
      );
      await settle(tester);
      expect(
        on(review, '₹8,000 spent, ₹1,000 more than its limit of ₹7,000.'),
        findsOneWidget,
      );
      await tester.runAsync(
        () => db.setSetting(hiddenInsightsKey, 'saveMore,aboveUsual,limit'),
      );
      await settle(tester);
      expect(find.text('Do this'), findsNothing);
    });

    testWidgets('earlier ones are behind the clock, worked out again', (
      tester,
    ) async {
      await tester.runAsync(months);
      await openPage(tester);
      await tap(tester, find.byTooltip('Month reviews'));
      expect(find.text('January 2027'), findsNothing); // not over yet
      expect(find.text('October 2026'), findsOneWidget);
      await tap(tester, find.text('December 2026'));
      expect(on(review, '₹15,000.00'), findsOneWidget);
      expect(on(review, '₹5,000.00'), findsOneWidget); // transferred out
      await tester.runAsync(() => spend(1000, DateTime(2026, 12, 1)));
      await settle(tester);
      expect(on(review, '₹14,000.00'), findsOneWidget);
    });
  });

  test('a backup carries the settings, and an older one is without', () async {
    final dir = Directory.systemTemp.createTempSync('paisa_insights');
    addTearDown(() => dir.deleteSync(recursive: true));
    Future<List<String?>> settings() async => [
      for (final key in [hiddenInsightsKey, investMonthlyKey, seenPeriodKey])
        await db.setting(key),
    ];
    Future<void> restore(String name) async {
      await prepareRestore(
        '${dir.path}/$name',
        '${dir.path}/work',
        db.schemaVersion,
      );
      await applyRestore(db, '${dir.path}/work');
    }

    await writeBackup(db, '${dir.path}/before');
    await db.setSetting(hiddenInsightsKey, 'saveMore');
    await db.setSetting(investMonthlyKey, '500000');
    await db.setSetting(seenPeriodKey, '2027-01');
    await writeBackup(db, '${dir.path}/after');
    await restore('before');
    expect(await settings(), [null, null, null]);
    await restore('after');
    expect(await settings(), ['saveMore', '500000', '2027-01']);
  });

  testWidgets('Settings leads there, also with nothing to show', (
    tester,
  ) async {
    await pump(tester);
    expect(card, findsNothing);
    await tap(tester, find.byTooltip('Settings').hitTestable());
    await tap(tester, find.text('Insights'));
    expect(find.text('Nothing stands out right now.'), findsOneWidget);
    await tap(tester, find.byTooltip('Month reviews'));
    expect(find.text('No finished month yet'), findsOneWidget);
  });

  for (final (brightness, size, scale) in [
    (Brightness.dark, const Size(393, 852), 1.0),
    (Brightness.light, const Size(375, 667), 1.35),
  ]) {
    testWidgets('fits a phone in ${brightness.name} at ${scale}x text', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await months();
        await db.setBudget(1, food, null, 1000000);
        await db.setSetting(appearanceKey, brightness.name);
      });
      await pump(tester);
      tester.view.physicalSize = size;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      openInsights(tester.element(card));
      await settle(tester);
      openReview(tester.element(page), '2026-12');
      await settle(tester);
      await tester.drag(find.byType(ListView).last, const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
