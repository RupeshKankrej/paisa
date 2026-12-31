import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart'
    show
        DatabaseConnection,
        OpeningDetails,
        QueryExecutor,
        QueryExecutorUser,
        Value,
        driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/app/router.dart';
import 'package:paisa/app/shell_widgets.dart';
import 'package:paisa/data/database.dart';
import 'package:paisa/data/ledger.dart';
import 'package:paisa/data/price_updates.dart';
import 'package:paisa/data/providers.dart';
import 'package:paisa/domain/budget.dart' show sumPaise;
import 'package:paisa/domain/models.dart';
import 'package:paisa/features/bills/plan_screen.dart';
import 'package:paisa/features/events/event_screen.dart';
import 'package:paisa/features/ingest/ingest.dart';
import 'package:paisa/features/settings/data_transfer.dart';
import 'package:paisa/main.dart';

import 'sync_records_test.dart' show expectRecorded;

/// A database the Phase 14 app wrote, with sample rows.
final _schema5 = File('test/fixtures/schema_5.sql').readAsStringSync();

/// The same after the first Phase 15 build, with a savings account added.
final _schema6 = File('test/fixtures/schema_6.sql').readAsStringSync();

/// After the build with separate accounts, which is on the iPhone.
final _schema7 = File('test/fixtures/schema_7.sql').readAsStringSync();

/// After the Phase 16 build, which is on the iPhone.
final _schema8 = File('test/fixtures/schema_8.sql').readAsStringSync();

/// After the Phase 17 build, which is on the iPhone.
final _schema9 = File('test/fixtures/schema_9.sql').readAsStringSync();

/// After the Phase 18 build, which is on the iPhone. It has read bank messages:
/// one plain, one the user edited, one deleted, one marked as a transfer and one
/// that no format reads.
final _schema10 = File('test/fixtures/schema_10.sql').readAsStringSync();

/// After the Phase 19 build, which is on the iPhone. The same data, which that
/// build showed as Phase 18 did.
final _schema11 = File('test/fixtures/schema_11.sql').readAsStringSync();

/// After the Phase 25 build, which is on the iPhone. Bills were added, paid,
/// skipped and archived, and a transfer and a purchase each hold a row that had
/// paid one.
final _schema12 = File('test/fixtures/schema_12.sql').readAsStringSync();

/// After the Phase 26 build, which is on the iPhone. The same, with three trips:
/// one running, one ended, and one a savings account pays for. A transfer holds
/// a row that was in a trip.
final _schema13 = File('test/fixtures/schema_13.sql').readAsStringSync();

/// After the Phase 28 build, which is on the iPhone. The same, with one thing on
/// the waiting list and one skipped.
final _schema14 = File('test/fixtures/schema_14.sql').readAsStringSync();

/// After the Phase 31 build, which is on the iPhone. The same, with rows in every
/// table: goals, one of them fed by a transfer, a category and a sender of the
/// user's own, and two built-in categories they edited.
final _schema15 = File('test/fixtures/schema_15.sql').readAsStringSync();

/// What that build showed for its savings account. Recorded by running it.
const _savingsBefore = <String, List<String>>{
  'Activity 2026-11': [
    '₹1,665.00',
    '₹888',
    '+₹555',
    '+₹555',
    '₹888',
    '₹888',
    '₹777',
    '₹777',
  ],
  'Budget 2026-11': ['₹1,665.00', '₹4,223.00 left', 'of ₹5,000.00'],
  'Activity 2026-10': ['₹666.00', '₹666', '₹666', '₹666'],
  'Budget 2026-10': ['₹666.00', '₹5,000.00 left', 'of ₹5,000.00'],
};

/// Every amount the Phase 16 build showed for schema_8.sql, by current account.
/// Recorded by running it. The savings account's Analytics is left out, as its
/// chart axes cannot be told from its amounts.
const _phase16 = <int, Map<String, List<String>>>{
  1: {
    'Activity 2026-11': [
      '₹30,549.25',
      '+₹500',
      '+₹500',
      '₹450',
      '₹450',
      '-₹20,000',
      '₹5,099.25',
      '₹999',
      '₹4,100.25',
      '₹25,000',
      '₹25,000',
      '+₹1,00,000',
      '+₹1,00,000',
    ],
    'Summary 2026-11': [
      '₹30,549.25',
      'Over salary by ₹20,549.25',
      '₹20,000.00 transferred out',
      'Category limits add up to ₹31,000.00, more than the salary by ₹1,000.00.',
      '₹450.00',
      '1.47%',
      'of ₹26,000.00',
      '₹25,000.00',
      '81.84%',
      'of ₹4,000.00',
      '₹4,100.25',
      '13.42%',
      'of ₹1,000.00',
      '₹999.00',
      '3.27%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
    ],
    'Budget 2026-11': [
      '-₹20,549.25',
      'of ₹30,000.00',
      'Over salary by ₹20,549.25',
      '₹20,000.00 transferred out',
      '₹1,000.00 left',
      'of ₹26,000.00',
      '₹1.00 left',
      'of ₹1,000.00',
      '-₹100.25 left',
      'of ₹4,000.00',
    ],
    'Analytics 2026-11': [
      '₹1,00,500.00',
      '₹30,549.25',
      '₹69,950.75',
      'Average ₹1,018.31 a day',
      'Over salary by ₹549.25',
      'The outer edge is total spend, ₹30,549.25. The thin ring is the salary, ₹30,000.00.',
      'Limit ₹26,000.00 · Spent ₹25,000.00 · Remaining ₹1,000.00',
      'Limit ₹1,000.00 · Spent ₹999.00 · Remaining ₹1.00',
      'Limit ₹4,000.00 · Spent ₹4,100.25 · Remaining -₹100.25',
      'Spent ₹450.00',
    ],
    'Activity 2026-10': [
      '₹27,465.50',
      '+₹1,500.75',
      '₹2,465.50',
      '₹120',
      '₹2,345.50',
      '₹25,000',
      '₹25,000',
      '+₹1,00,000',
      '+₹1,00,000',
    ],
    'Summary 2026-10': [
      '₹27,465.50',
      '₹74,035.25 left of ₹1,00,000.00',
      '₹1,500.75 transferred in',
      '₹120.00',
      '0.44%',
      'of ₹26,000.00',
      '₹25,000.00',
      '91.02%',
      '₹2,345.50',
      '8.54%',
      'of ₹4,000.00',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
    ],
    'Budget 2026-10': [
      '₹74,035.25',
      'of ₹1,00,000.00',
      '₹1,500.75 transferred in',
      '₹1,000.00 left',
      'of ₹26,000.00',
      '₹4,000.00 left',
      'of ₹4,000.00',
    ],
    'Analytics 2026-10': [
      '₹1,00,000.00',
      '₹27,465.50',
      '₹72,534.50',
      'Average ₹885.98 a day',
      'Limit ₹26,000.00 · Spent ₹25,000.00 · Remaining ₹1,000.00',
      'Limit ₹4,000.00 · Spent ₹0.00 · Remaining ₹4,000.00',
      '₹70,000.00',
      'Spent ₹120.00',
      'No limit · Spent ₹2,345.50',
    ],
    'Accounts': [
      '₹1,66,723.25',
      '₹66,723.25 in savings + ₹1,00,000.00 left this month',
      '₹1,00,000.00',
      '₹66,723.25',
    ],
    'Entries': [
      '₹66,723.25',
      '+₹555',
      '₹66,723.25',
      '₹888',
      '₹66,168.25',
      '+₹20,000',
      '₹67,056.25',
      '₹777',
      '₹47,056.25',
      '-₹1,500.75',
      '₹47,833.25',
      '₹666',
      '₹49,334',
      '₹50,000',
    ],
  },
  2: {
    'Activity 2026-11': [
      '₹1,665.00',
      '₹888',
      '+₹555',
      '+₹555',
      '₹888',
      '₹888',
      '₹777',
      '₹777',
      '+₹20,000',
    ],
    'Summary 2026-11': [
      '₹1,665.00',
      '₹888.00',
      '53.33%',
      'of ₹5,000.00',
      '₹777.00',
      '46.67%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
    ],
    'Budget 2026-11': [
      '₹66,723.25',
      '₹1,665.00',
      '₹4,223.00 left',
      'of ₹5,000.00',
    ],
    'Activity 2026-10': ['₹666.00', '₹666', '-₹1,500.75', '₹666', '₹666'],
    'Summary 2026-10': [
      '₹666.00',
      '₹666.00',
      '100.00%',
      'of ₹5,000.00',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
      '₹0.00',
      '0.00%',
    ],
    'Budget 2026-10': [
      '₹66,723.25',
      '₹666.00',
      '₹5,000.00 left',
      'of ₹5,000.00',
    ],
    'Accounts': [
      '₹1,66,723.25',
      '₹66,723.25 in savings + ₹1,00,000.00 left this month',
      '₹1,00,000.00',
      '₹66,723.25',
    ],
    'Entries': [
      '₹66,723.25',
      '+₹555',
      '₹66,723.25',
      '₹888',
      '₹66,168.25',
      '+₹20,000',
      '₹67,056.25',
      '₹777',
      '₹47,056.25',
      '-₹1,500.75',
      '₹47,833.25',
      '₹666',
      '₹49,334',
      '₹50,000',
    ],
  },
};

/// Every amount the Phase 14 app (schema 5) showed for that database on each
/// tab, for November and then October 2026. Recorded by running this test on it.
const _before = <String, List<String>>{
  'Activity 2026-11': [
    '₹30,549.25',
    '+₹500',
    '+₹500',
    '₹450',
    '₹450',
    '₹5,099.25',
    '₹999',
    '₹4,100.25',
    '₹25,000',
    '₹25,000',
    '+₹1,00,000',
    '+₹1,00,000',
  ],
  'Summary 2026-11': [
    '₹30,549.25',
    'Over salary by ₹549.25',
    'Category limits add up to ₹31,000.00, more than the salary by ₹1,000.00.',
    '₹450.00',
    '1.47%',
    'of ₹26,000.00',
    '₹25,000.00',
    '81.84%',
    'of ₹4,000.00',
    '₹4,100.25',
    '13.42%',
    'of ₹1,000.00',
    '₹999.00',
    '3.27%',
    '₹0.00',
    '0.00%',
    '₹0.00',
    '0.00%',
    '₹0.00',
    '0.00%',
    '₹0.00',
    '0.00%',
    '₹0.00',
    '0.00%',
    '₹0.00',
    '0.00%',
    '₹0.00',
    '0.00%',
    '₹0.00',
    '0.00%',
    '₹0.00',
    '0.00%',
    '₹0.00',
    '0.00%',
  ],
  'Budget 2026-11': [
    '-₹549.25',
    'of ₹30,000.00',
    'Over salary by ₹549.25',
    '₹1,000.00 left',
    'of ₹26,000.00',
    '₹1.00 left',
    'of ₹1,000.00',
    '-₹100.25 left',
    'of ₹4,000.00',
  ],
  'Analytics 2026-11': [
    '₹1,00,500.00',
    '₹30,549.25',
    '₹69,950.75',
    'Average ₹1,018.31 a day',
    'Over salary by ₹549.25',
    'The outer edge is total spend, ₹30,549.25. The thin ring is the salary, ₹30,000.00.',
    'Limit ₹26,000.00 · Spent ₹25,000.00 · Remaining ₹1,000.00',
    'Limit ₹1,000.00 · Spent ₹999.00 · Remaining ₹1.00',
    'Limit ₹4,000.00 · Spent ₹4,100.25 · Remaining -₹100.25',
    'Spent ₹450.00',
  ],
  'Activity 2026-10': [
    '₹27,465.50',
    '₹2,465.50',
    '₹120',
    '₹2,345.50',
    '₹25,000',
    '₹25,000',
    '+₹1,00,000',
    '+₹1,00,000',
  ],
  'Summary 2026-10': [
    '₹27,465.50',
    '₹72,534.50 left of ₹1,00,000.00',
    '₹120.00',
    '0.44%',
    'of ₹26,000.00',
    '₹25,000.00',
    '91.02%',
    '₹2,345.50',
    '8.54%',
    'of ₹4,000.00',
    '₹0.00',
    '0.00%',
    '₹0.00',
    '0.00%',
    '₹0.00',
    '0.00%',
    '₹0.00',
    '0.00%',
    '₹0.00',
    '0.00%',
    '₹0.00',
    '0.00%',
    '₹0.00',
    '0.00%',
    '₹0.00',
    '0.00%',
    '₹0.00',
    '0.00%',
    '₹0.00',
    '0.00%',
    '₹0.00',
    '0.00%',
  ],
  'Budget 2026-10': [
    '₹72,534.50',
    'of ₹1,00,000.00',
    '₹1,000.00 left',
    'of ₹26,000.00',
    '₹4,000.00 left',
    'of ₹4,000.00',
  ],
  'Analytics 2026-10': [
    '₹1,00,000.00',
    '₹27,465.50',
    '₹72,534.50',
    'Average ₹885.98 a day',
    'Limit ₹26,000.00 · Spent ₹25,000.00 · Remaining ₹1,000.00',
    'Limit ₹4,000.00 · Spent ₹0.00 · Remaining ₹4,000.00',
    '₹70,000.00',
    'Spent ₹120.00',
    'No limit · Spent ₹2,345.50',
  ],
};

void main() {
  // prepareRestore opens a second database on purpose, on its own file.
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late AppDatabase db;

  AppDatabase opened(String sql) => AppDatabase(
    DatabaseConnection(
      NativeDatabase.memory(setup: (raw) => raw.execute(sql)),
      closeStreamsSynchronously: true,
    ),
  );

  setUp(() {
    router.go('/expenses');
    db = opened(_schema5);
  });
  tearDown(() => db.close());

  List<String> shown(WidgetTester tester, {required bool newCards}) => [
    for (final text in tester.widgetList<Text>(
      // Nor the forecast and the insights, which older versions did not have.
      find.byElementPredicate(
        (e) =>
            e.widget is Text &&
            (newCards ||
                e.findAncestorWidgetOfExactType<Card>()?.key !=
                        const Key('forecast-card') &&
                    e.findAncestorWidgetOfExactType<GroupedCard>()?.key !=
                        const Key('insight-card')),
      ),
    ))
      // Not the chart axes (₹50k, ₹0): their window moves with today's date.
      if (text.data case final data?
          when data.contains(RegExp(r'₹|%')) &&
              !data.contains(RegExp(r'^-?₹([\d.]+[kL]|0)$|^\d+%$')))
        data,
  ];

  /// Every amount on the four tabs, for November and then October 2026, then with
  /// [openSavings] on the Accounts tab and in the savings account's entries.
  Future<Map<String, List<String>>> amountsOf(
    WidgetTester tester,
    AppDatabase db, {
    bool openSavings = false,
    bool openHoldings = false,
    DateTime? now,
    int trips = 0,
    bool newCards = false,
  }) async {
    Future<void> settle() async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pumpAndSettle();
    }

    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(430, 5000); // builds every list item
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          if (now != null) nowProvider.overrideWithValue(now),
          inboxDrainProvider.overrideWithValue(() async {}),
          widgetPublisherProvider.overrideWithValue((_) async {}),
          categoriesPublisherProvider.overrideWithValue((_) async {}),
        ],
        child: const PaisaApp(),
      ),
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    });
    await settle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(PaisaApp)),
    );
    final seen = <String, List<String>>{};
    for (final month in ['2026-11', '2026-10']) {
      container.read(pickedMonthProvider.notifier).state = month;
      for (final card in ['income', 'left', 'calendar', 'dayWise', 'pie']) {
        container.read(cardMonthProvider(card).notifier).state = month;
      }
      for (final tab in ['Activity', 'Summary', 'Budget', 'Analytics']) {
        await tester.tap(
          find.descendant(
            of: find.byType(PillNavBar),
            matching: find.text(tab),
          ),
        );
        await settle();
        seen['$tab $month'] = shown(tester, newCards: newCards);
      }
    }
    if (!openSavings) return seen;
    // Neither is about the month that was picked.
    for (final (name, tap) in [
      (
        'Accounts',
        find.descendant(
          of: find.byType(PillNavBar),
          matching: find.text('Accounts'),
        ),
      ),
      ('Entries', find.text('Rainy day')),
      if (openHoldings) ...[
        ('Back', find.byType(BackButton)),
        ('Funds', find.text('Mutual funds')),
        ('Fund', find.text('Sample Index Fund')),
      ],
    ]) {
      await tester.tap(tap);
      await settle();
      seen[name] = shown(tester, newCards: newCards);
    }
    if (now != null) {
      openPlan(tester.element(find.byType(Scaffold).last), 1);
      await settle();
      seen['Plan'] = shown(tester, newCards: newCards);
    }
    for (var id = 1; id <= trips; id++) {
      openEvent(tester.element(find.byType(Scaffold).last), id);
      await settle();
      seen['Trip $id'] = shown(tester, newCards: newCards);
    }
    return seen;
  }

  testWidgets('every total on every tab is what schema 5 showed', (
    tester,
  ) async {
    expect(await amountsOf(tester, db), _before);
  });

  // The phone has schema 6. Its second account's rows were in these totals.
  testWidgets('from schema 6, the first account has only its own amounts', (
    tester,
  ) async {
    final v6 = opened(_schema6);
    addTearDown(v6.close);
    expect(await amountsOf(tester, v6), _before);
  });

  testWidgets('from schema 6, the second account has only its own', (
    tester,
  ) async {
    final v6 = opened(_schema6);
    addTearDown(v6.close);
    await v6.setCurrentAccount(2);
    final seen = await amountsOf(tester, v6);
    expect(seen['Activity 2026-11'], [
      '₹1,665.00', // 777 + 888
      '₹888', // the chart's top
      '+₹555',
      '+₹555',
      '₹888',
      '₹888',
      '₹777',
      '₹777',
    ]);
    expect(seen['Budget 2026-11'], ['₹1,665.00']); // no limits, no salary
    expect(seen['Budget 2026-10'], ['₹666.00']);
    final theirs = RegExp('salary|30,000|26,000|25,000|1,00,|30,549|4,100');
    for (final MapEntry(key: tab, value: amounts) in seen.entries) {
      expect(amounts.where((a) => a.contains(theirs)), isEmpty, reason: tab);
    }
  });

  // The phone has schema 7.
  for (final (account, before) in [(1, _before), (2, _savingsBefore)]) {
    testWidgets('from schema 7, account $account shows what it did', (
      tester,
    ) async {
      final v7 = opened(_schema7);
      addTearDown(v7.close);
      await v7.setCurrentAccount(account);
      final seen = await amountsOf(tester, v7);
      for (final tab in before.keys) {
        expect(seen[tab], before[tab], reason: tab);
      }
    });
  }

  // The phone has schema 8.
  for (final account in [1, 2]) {
    testWidgets('from schema 8, account $account shows what it did', (
      tester,
    ) async {
      final v8 = opened(_schema8);
      addTearDown(v8.close);
      await v8.setCurrentAccount(account);
      final seen = await amountsOf(tester, v8, openSavings: true);
      for (final MapEntry(key: tab, value: before)
          in _phase16[account]!.entries) {
        expect(seen[tab], before, reason: tab);
      }
    });
  }

  // The phone has schema 9. What it showed was recorded by running that build.
  final phase17 = jsonDecode(
    File('test/fixtures/schema_9_shown.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  for (final account in [1, 2]) {
    testWidgets('from schema 9, account $account shows what it did', (
      tester,
    ) async {
      final v9 = opened(_schema9);
      addTearDown(v9.close);
      await v9.setCurrentAccount(account);
      expect(
        await amountsOf(tester, v9, openSavings: true, openHoldings: true),
        phase17['$account'],
      );
    });
  }

  // Recorded in the same way. The phone has schema 11.
  final phase18 = jsonDecode(
    File('test/fixtures/schema_10_shown.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  for (final (schema, sql, account) in [
    for (final account in [1, 2]) ...[
      (10, _schema10, account),
      (11, _schema11, account),
    ],
  ]) {
    testWidgets('from schema $schema, account $account shows what it did', (
      tester,
    ) async {
      final old = opened(sql);
      addTearDown(old.close);
      await old.setCurrentAccount(account);
      expect(
        await amountsOf(tester, old, openSavings: true, openHoldings: true),
        phase18['$account'],
      );
    });
  }

  // Recorded in the same way, on 20 November 2026 as Paisa sees it. The phone
  // has schema 12.
  final phase25 = jsonDecode(
    File('test/fixtures/schema_12_shown.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  for (final account in [1, 2]) {
    testWidgets('from schema 12, account $account shows what it did', (
      tester,
    ) async {
      final old = opened(_schema12);
      addTearDown(old.close);
      await old.setCurrentAccount(account);
      expect(
        await amountsOf(
          tester,
          old,
          openSavings: true,
          openHoldings: true,
          now: DateTime(2026, 11, 20, 9),
        ),
        phase25['$account'],
      );
    });
  }

  // Recorded in the same way. The Phase 28 build, whose schema 14 is on the
  // phone, showed the same amounts.
  final phase26 = jsonDecode(
    File('test/fixtures/schema_13_shown.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  for (final (schema, sql, account) in [
    for (final account in [1, 2]) ...[
      (13, _schema13, account),
      (14, _schema14, account),
    ],
  ]) {
    testWidgets('from schema $schema, account $account shows what it did', (
      tester,
    ) async {
      final old = opened(sql);
      addTearDown(old.close);
      await old.setCurrentAccount(account);
      expect(
        await amountsOf(
          tester,
          old,
          openSavings: true,
          openHoldings: true,
          now: DateTime(2026, 11, 20, 9),
          trips: 3,
        ),
        phase26['$account'],
      );
    });
  }

  // Recorded in the same way, with the forecast and the insights. The phone has
  // schema 15.
  final phase31 = jsonDecode(
    File('test/fixtures/schema_15_shown.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  for (final account in [1, 2]) {
    testWidgets('from schema 15, account $account shows what it did', (
      tester,
    ) async {
      final old = opened(_schema15);
      addTearDown(old.close);
      await old.setCurrentAccount(account);
      expect(
        await amountsOf(
          tester,
          old,
          openSavings: true,
          openHoldings: true,
          now: DateTime(2026, 11, 20, 9),
          trips: 3,
          newCards: true,
        ),
        phase31['$account'],
      );
    });
  }

  test('schema 15 to 16 changes no row', () async {
    final v15 = opened(_schema15);
    addTearDown(v15.close);
    for (final table in v15.syncedTables) {
      final rows = await v15
          .customSelect('SELECT * FROM "${table.actualTableName}"')
          .get();
      expect(
        [
          for (final r in rows)
            'INSERT INTO "${table.actualTableName}" '
                '(${r.data.keys.map((c) => '"$c"').join(', ')}) VALUES '
                '(${r.data.values.map(_literal).join(', ')});',
        ],
        _schema15
            .split('\n')
            .where(
              (l) => l.startsWith('INSERT INTO "${table.actualTableName}" '),
            ),
      );
    }
    await expectRecorded(v15);
    expect(await v15.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
  });

  test('schema 14 to 15 adds an empty table and changes no row', () async {
    final v14 = opened(_schema14);
    addTearDown(v14.close);
    for (final table in v14.syncedTables) {
      expect(
        await v14.select(table).get(),
        hasLength(
          'INSERT INTO "${table.actualTableName}" '
              .allMatches(_schema14)
              .length,
        ),
        reason: table.actualTableName,
      );
    }
    final transfers = await v14.select(v14.transfers).get();
    expect(transfers.map((t) => t.goalId).toSet(), {null});
    // It takes rows, with their links.
    final goal = await v14.saveGoal(_goal(2));
    await v14.updateTransfer(1, TransfersCompanion(goalId: Value(goal)));
    expect((await v14.goalFigures()).single.plan.saved, 2000000);
    expect(await v14.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
  });

  test('schema 13 to 14 adds an empty table and changes no row', () async {
    final v13 = opened(_schema13);
    addTearDown(v13.close);
    for (final table in v13.syncedTables) {
      expect(
        await v13.select(table).get(),
        hasLength(
          'INSERT INTO "${table.actualTableName}" '
              .allMatches(_schema13)
              .length,
        ),
        reason: table.actualTableName,
      );
    }
    // It takes rows, with their links.
    await v13.saveWish(
      WishesCompanion.insert(
        accountId: 1,
        name: 'Headphones',
        emoji: '🎧',
        pricePaise: 1,
        categoryId: const Value(6),
      ),
    );
    final wish = await v13.select(v13.wishes).getSingle();
    expect((wish.state, wish.isNeed), (WishState.waiting, false));
    expect(await v13.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
  });

  test('schema 12 to 13 adds an empty table and changes no row', () async {
    final v12 = opened(_schema12);
    addTearDown(v12.close);
    for (final table in v12.syncedTables) {
      expect(
        await v12.select(table).get(),
        hasLength(
          'INSERT INTO "${table.actualTableName}" '
              .allMatches(_schema12)
              .length,
        ),
        reason: table.actualTableName,
      );
    }
    final rows = await v12.select(v12.transactions).get();
    expect(rows.map((r) => (r.eventId, r.eventAuto)).toSet(), {(null, false)});
    // Rows held as JSON since before the column still read and come back, with
    // the bill they paid.
    expect(await v12.heldRows(), hasLength(4));
    await v12.unmarkTransfer(
      (await v12.select(v12.transfers).get()).firstWhere((t) => t.id == 4),
    );
    await v12.unmarkTrade(
      (await v12.select(v12.trades).get()).firstWhere((t) => t.id == 5),
    );
    final back = (await v12.select(v12.transactions).get()).skip(rows.length);
    expect(back.map((r) => (r.amountPaise, r.note, r.eventId)), [
      (99900, 'SAMPLE GYM', null),
      (100000, 'SAMPLE FUND HOUSE', null),
    ]);
    expect(
      (await v12.select(v12.billPayments).get())
          .skip(3)
          .map((p) => (p.billId, p.dueMonth)),
      [(4, '2026-12'), (6, '2026-11')],
    );
    expect(await v12.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
  });

  test('schema 11 to 12 adds empty tables and changes no row', () async {
    final v11 = opened(_schema11);
    addTearDown(v11.close);
    for (final table in v11.syncedTables) {
      expect(
        await v11.select(table).get(),
        hasLength(
          'INSERT INTO "${table.actualTableName}" '
              .allMatches(_schema11)
              .length,
        ),
        reason: table.actualTableName,
      );
    }
    // They take rows, with their links and their limits.
    await v11.saveBill(
      BillsCompanion.insert(
        accountId: 1,
        name: 'Rent',
        emoji: '🏠',
        amountPaise: 1,
        dueDay: 5,
        startsOn: DateTime(2026),
      ),
    );
    await v11.skipBill(1, '2026-01');
    await v11.skipBill(1, '2026-01');
    expect(await v11.select(v11.billPayments).get(), hasLength(1));
    expect(await v11.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
  });

  test('schema 10 to 11 changes only the log, which learns what each message '
      'said', () async {
    final v10 = opened(_schema10);
    addTearDown(v10.close);
    for (final table in v10.syncedTables) {
      expect(
        await v10.select(table).get(),
        hasLength(
          'INSERT INTO "${table.actualTableName}" '
              .allMatches(_schema10)
              .length,
        ),
        reason: table.actualTableName,
      );
    }
    final log = await v10.select(v10.ingestLog).get();
    expect(log.map((l) => (l.refNo, l.amountPaise, l.accountLast4)), [
      (null, null, null),
      ('600000000021', 32000, '0000'),
      ('600000000022', 61000, '0000'), // the row was edited to 305.00
      ('600000000023', null, null), // the row was deleted
      ('600000000024', 500000, '0000'), // held by a transfer
      (null, null, null),
    ]);
    // None of them comes back when its payment is told again.
    final before = await v10.select(v10.transactions).get();
    for (final (rs, to, day, ref) in [
      ('320.00', 'SAMPLE BAKERY', '18/11/26', '600000000021'),
      ('610.00', 'SAMPLE TAILOR', '18/11/26', '600000000022'),
      ('75.00', 'SAMPLE KIOSK', '18/11/26', '600000000023'),
      ('5000.00', 'RAINY DAY', '19/11/26', '600000000024'),
    ]) {
      await ingestInbox(
        v10,
        jsonEncode({
          'text':
              'Again: Sent Rs.$rs From HDFC Bank A/C *0000 To $to On $day '
              'Ref $ref',
          'received_at': '2026-12-31T10:00:00Z',
        }),
      );
    }
    expect(await v10.select(v10.transactions).get(), before);
    // Of the deleted one only the ref was known, so its text is kept.
    expect(
      (await v10.select(v10.ingestLog).get()).skip(6).map((l) => l.rawText),
      [null, null, contains('SAMPLE KIOSK'), null],
    );
  });

  test('schema 7 to 8 adds empty tables and changes no row', () async {
    final v7 = opened(_schema7);
    addTearDown(v7.close);
    expect(await v7.select(v7.balancePoints).get(), isEmpty);
    expect(await v7.select(v7.transfers).get(), isEmpty);
    final rows = await v7.select(v7.transactions).get();
    expect(rows.map((r) => r.accountId), [
      for (var i = 0; i < 10; i++) 1,
      for (var i = 0; i < 4; i++) 2,
    ]);
    // 3 debits less a credit; the first account's sums are in _before.
    expect(
      sumPaise(rows.where((r) => r.accountId == 2).map((r) => r.effect)),
      -(77700 + 88800 + 66600) + 55500,
    );
    expect(await v7.watchSalaryAmounts().first, {
      1: {null: 10000000, '2026-11': 3000000},
    });
    expect((await v7.watchBudgetAmounts().first)[2], {
      2: {null: 500000},
    });
    // They take rows, with their links.
    await v7.setBalance(2, 1, DateTime(2026));
    await v7.addTransfer(
      TransfersCompanion.insert(
        fromAccount: 1,
        toAccount: 2,
        amountPaise: 1,
        occurredAt: DateTime(2026),
      ),
    );
    expect(await v7.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
  });

  test('schema 8 to 9 adds empty tables and changes no row', () async {
    final v8 = opened(_schema8);
    addTearDown(v8.close);
    expect(await v8.holdingFigures(), isEmpty);
    final counts = {
      for (final table in v8.syncedTables)
        table.actualTableName: (await v8.select(table).get()).length,
    };
    // As in the fixture's INSERT lines.
    for (final MapEntry(key: name, value: count) in counts.entries) {
      expect(
        count,
        'INSERT INTO "$name" '.allMatches(_schema8).length,
        reason: name,
      );
    }
    // The marked transfer still knows its message.
    final marked = (await v8.select(v8.transfers).get()).last;
    await v8.unmarkTransfer(marked);
    expect((await v8.select(v8.transactions).get()).last.note, 'SAMPLE SELF');
    // They take rows, with their links.
    final id = await v8.addHolding(
      name: 'Sample Index Fund',
      kind: HoldingKind.fund,
      code: null,
      units: 1,
      invested: 1,
      price: 1,
    );
    await v8.saveTrade(
      TradesCompanion.insert(
        holdingId: id,
        type: TradeType.buy,
        unitsE4: 1,
        amountPaise: 1,
        occurredAt: DateTime(2030),
        accountId: const Value(2),
      ),
    );
    expect(await v8.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
  });

  test(
    'schema 9 to 10 changes no row, and links and fetches nothing',
    () async {
      final v9 = opened(_schema9);
      addTearDown(v9.close);
      for (final table in v9.syncedTables) {
        expect(
          await v9.select(table).get(),
          hasLength(
            'INSERT INTO "${table.actualTableName}" '
                .allMatches(_schema9)
                .length,
          ),
          reason: table.actualTableName,
        );
      }
      final [fund, stock] = await v9.holdingFigures();
      expect((fund.holding.code, stock.holding.code), ('100001', 'SAMPLE'));
      expect(fund.prices.map((p) => p.priceE4), [523456, 451234]);
      expect(fund.prices.every((p) => !p.isFetched), isTrue);
      // A code noted before is not a link, and automatic prices are off.
      expect(await v9.linkedHoldings(), isEmpty);
      expect(await v9.setting(autoPricesKey), isNull);
    },
  );

  group('schema 6 to 7: salary and limits go to', () {
    Future<void> expectOwner(String change, int owner) async {
      final v6 = opened('$_schema6\n$change');
      addTearDown(v6.close);
      expect(await v6.watchSalaryAmounts().first, {
        owner: {null: 10000000, '2026-11': 3000000},
      });
      expect(await v6.watchBudgetAmounts().first, {
        owner: {
          1: {null: 2600000},
          2: {'2026-11': 100000},
          3: {null: 400000},
        },
      });
      final rows = await v6.select(v6.transactions).get();
      expect(rows.where((r) => r.accountId == 1), hasLength(10));
      expect(rows.where((r) => r.accountId == 2), hasLength(4));
      // Now a second account can have its own.
      final other = 3 - owner;
      await v6.setSalary(other, null, 1);
      await v6.setBudget(other, 1, null, 2);
      await v6.setBudget(owner, 1, null, 3);
      final budgets = await v6.watchBudgetAmounts().first;
      expect(budgets[other]![1], {null: 2});
      expect(budgets[owner]![1], {null: 3});
    }

    test('the default salary account', () => expectOwner('', 1));
    test(
      'the salary account when the default is a savings one',
      () => expectOwner(
        "UPDATE settings SET value = '2' WHERE key = 'default_account';",
        1,
      ),
    );
    test(
      'the default one of two salary accounts',
      () => expectOwner(
        "UPDATE accounts SET kind = 'salary';"
        "UPDATE settings SET value = '2' WHERE key = 'default_account';",
        2,
      ),
    );
  });

  /// One salary account, the default, with the digits most rows carry and every
  /// row in it.
  Future<void> expectUpgraded(AppDatabase db) async {
    final account = await db.select(db.accounts).getSingle();
    expect(account.name, 'Salary account');
    expect(account.kind, AccountKind.salary);
    expect(account.last4, '0000');
    expect(account.bank, Bank.hdfc);
    expect(await db.defaultAccountId(), account.id);
    final rows = await db.select(db.transactions).get();
    expect(rows, hasLength(10));
    expect(rows.map((r) => r.accountId).toSet(), {account.id});
    // Nothing else about the rows changes.
    expect(rows.map((r) => r.updatedAt), rows.map((r) => r.createdAt));
  }

  test('schema 5 upgrades to one salary account', () => expectUpgraded(db));

  test('an empty schema 5 database gets the account without digits', () async {
    final empty = AppDatabase(
      NativeDatabase.memory(
        setup: (raw) => raw
          ..execute(_schema5)
          ..execute('DELETE FROM transactions'),
      ),
    );
    addTearDown(empty.close);
    final account = await empty.select(empty.accounts).getSingle();
    expect(account.last4, isNull);
    expect(await empty.defaultAccountId(), account.id);
  });

  for (final (version, sql) in [
    (5, _schema5),
    (6, _schema6),
    (7, _schema7),
    (8, _schema8),
    (9, _schema9),
    (10, _schema10),
    (11, _schema11),
    (12, _schema12),
    (13, _schema13),
    (14, _schema14),
    (15, _schema15),
  ]) {
    test(
      'a schema $version backup restores over accounts made since',
      () async {
        final dir = Directory.systemTemp.createTempSync('paisa_restore');
        addTearDown(() => dir.deleteSync(recursive: true));
        // Written by raw SQL, so it is still that schema when it is restored.
        final backup = '${dir.path}/backup.sqlite';
        final raw = NativeDatabase(
          File(backup),
          setup: (raw) => raw.execute(sql),
        );
        await raw.ensureOpen(_NoMigration(version));
        await raw.close();

        final live = AppDatabase(NativeDatabase.memory());
        addTearDown(live.close);
        final savings = await live.saveAccount(
          name: 'Savings',
          kind: AccountKind.savings,
          emoji: '🏦',
          color: 1,
          last4: '1111',
        );
        await live.setDefaultAccount(savings);
        await live.setCurrentAccount(savings);
        await live.setBudget(savings, 1, null, 5);
        final trip = await live.saveEvent(
          EventsCompanion.insert(
            accountId: savings,
            name: 'Goa trip',
            emoji: '🏖️',
            color: 1,
            budgetPaise: 100,
            startsOn: DateTime(2026),
            endsOn: DateTime(2026),
          ),
        );
        await live.addTransaction(
          TransactionsCompanion.insert(
            type: TransactionType.debit,
            amountPaise: 1,
            occurredAt: DateTime(2026),
            source: TransactionSource.manual,
            eventId: Value(trip),
          ),
        );
        await live.setBalance(savings, 100, DateTime(2026));
        final goal = await live.saveGoal(_goal(savings));
        await live.addTransfer(
          TransfersCompanion.insert(
            fromAccount: 1,
            toAccount: savings,
            amountPaise: 1,
            occurredAt: DateTime(2026),
            goalId: Value(goal),
          ),
        );
        final fund = await live.addHolding(
          name: 'Sample Index Fund',
          kind: HoldingKind.fund,
          code: null,
          units: 10000,
          invested: 100,
          price: 10000,
        );
        await live.saveTrade(
          TradesCompanion.insert(
            holdingId: fund,
            type: TradeType.buy,
            unitsE4: 10000,
            amountPaise: 100,
            occurredAt: DateTime(2030),
            accountId: Value(savings),
          ),
        );
        final work = '${dir.path}/work.sqlite';
        await live.saveWish(
          WishesCompanion.insert(
            accountId: savings,
            name: 'Headphones',
            emoji: '🎧',
            pricePaise: 1,
          ),
        );
        final count = version == 5
            ? 10
            : version >= 15
            ? 22
            : version >= 13
            ? 21
            : version >= 10
            ? 16
            : 14;
        expect(await prepareRestore(backup, work, live.schemaVersion), count);
        await applyRestore(live, work);
        if (version == 5) await expectUpgraded(live);
        expect(
          await live.watchCurrentAccountId().first,
          version >= 8 ? 1 : isNull,
        );
        expect((await live.watchSalaryAmounts().first).keys, [1]);
        expect(
          (await live.watchBudgetAmounts().first).keys,
          version >= 7 ? [1, 2] : [1],
        );
        expect(
          await live.select(live.transfers).get(),
          hasLength(
            version >= 15
                ? 6
                : version >= 13
                ? 5
                : version >= 12
                ? 4
                : version >= 10
                ? 3
                : version >= 8
                ? 2
                : 0,
          ),
        );
        expect(
          await live.select(live.balancePoints).get(),
          hasLength(version >= 8 ? 1 : 0),
        );
        expect(await live.holdingFigures(), hasLength(version >= 9 ? 2 : 0));
        expect(
          await live.select(live.billPayments).get(),
          hasLength(version >= 12 ? 3 : 0),
        );
        expect(
          await live.select(live.events).get(),
          hasLength(version >= 13 ? 3 : 0),
        );
        expect(
          await live.select(live.wishes).get(),
          hasLength(version >= 14 ? 2 : 0),
        );
        expect(
          await live.select(live.goals).get(),
          hasLength(version >= 15 ? 2 : 0),
        );
        await expectRecorded(live);
        expect(
          await live.customSelect('PRAGMA foreign_key_check').get(),
          isEmpty,
        );
      },
    );
  }
}

String _literal(Object? value) => switch (value) {
  null => 'NULL',
  final num n => '$n',
  final other => "'${'$other'.replaceAll("'", "''")}'",
};

GoalsCompanion _goal(int savings) => GoalsCompanion.insert(
  accountId: savings,
  fromAccountId: 1,
  name: 'New laptop',
  emoji: '💻',
  color: 1,
  targetPaise: 100,
  startPaise: 0,
  plannedPaise: 10,
);

class _NoMigration extends QueryExecutorUser {
  _NoMigration(this.schemaVersion);

  @override
  final int schemaVersion;

  @override
  Future<void> beforeOpen(QueryExecutor executor, OpeningDetails details) =>
      Future.value();
}
