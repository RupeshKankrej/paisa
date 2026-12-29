import 'dart:io';

import 'package:drift/drift.dart'
    show
        DatabaseConnection,
        OpeningDetails,
        QueryExecutor,
        QueryExecutorUser,
        driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/app/router.dart';
import 'package:paisa/app/shell_widgets.dart';
import 'package:paisa/data/database.dart';
import 'package:paisa/data/providers.dart';
import 'package:paisa/domain/models.dart';
import 'package:paisa/features/settings/data_transfer.dart';
import 'package:paisa/main.dart';

/// A database the Phase 14 app wrote, with sample rows.
final _schema5 = File('test/fixtures/schema_5.sql').readAsStringSync();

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

  setUp(() {
    router.go('/expenses');
    db = AppDatabase(
      DatabaseConnection(
        NativeDatabase.memory(setup: (raw) => raw.execute(_schema5)),
        closeStreamsSynchronously: true,
      ),
    );
  });
  tearDown(() => db.close());

  testWidgets('every total on every tab is what schema 5 showed', (
    tester,
  ) async {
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
        seen['$tab $month'] = [
          for (final text in tester.widgetList<Text>(find.byType(Text)))
            // Not the chart axes (₹50k, ₹0): their window moves with today's date.
            if (text.data case final data?
                when data.contains(RegExp(r'₹|%')) &&
                    !data.contains(RegExp(r'^-?₹([\d.]+[kL]|0)$|^\d+%$')))
              data,
        ];
      }
    }
    expect(seen, _before);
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

  test('a schema 5 backup restores over accounts made since', () async {
    final dir = Directory.systemTemp.createTempSync('paisa_v5');
    addTearDown(() => dir.deleteSync(recursive: true));
    // Written by raw SQL, so it is still schema 5 when it is restored.
    final backup = '${dir.path}/backup.sqlite';
    final raw = NativeDatabase(
      File(backup),
      setup: (raw) => raw.execute(_schema5),
    );
    await raw.ensureOpen(_NoMigration());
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
    final work = '${dir.path}/work.sqlite';
    expect(await prepareRestore(backup, work, live.schemaVersion), 10);
    await applyRestore(live, work);
    await expectUpgraded(live);
    expect(await live.customSelect('PRAGMA foreign_key_check').get(), isEmpty);
  });
}

class _NoMigration extends QueryExecutorUser {
  @override
  int get schemaVersion => 5;

  @override
  Future<void> beforeOpen(QueryExecutor executor, OpeningDetails details) =>
      Future.value();
}
