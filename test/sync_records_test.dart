import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/data/database.dart';
import 'package:paisa/domain/fund_prices.dart';
import 'package:paisa/domain/models.dart';
import 'package:paisa/domain/quanto_csv.dart';
import 'package:paisa/features/ingest/ingest.dart';
import 'package:paisa/features/settings/data_transfer.dart';

/// Permanent ids, change times and remembered deletions (SPEC 5.27).

String _schema(int version) =>
    File('test/fixtures/schema_$version.sql').readAsStringSync();

/// That every row that syncs has one record, no other row has one, and every
/// deletion is of a row that is gone.
Future<void> expectRecorded(AppDatabase db) async {
  final records = await db.select(db.syncRecords).get();
  expect(records.map((r) => r.syncId).toSet(), hasLength(records.length));
  final rows = <(String, String)>[
    for (final t in db.syncedTables)
      for (final r
          in await db
              .customSelect(
                'SELECT ${t.actualTableName == 'settings' ? 'key' : 'id'} AS k '
                'FROM "${t.actualTableName}"',
              )
              .get())
        if (t.actualTableName != 'settings' ||
            syncedSettings.contains(r.data['k']))
          (t.actualTableName, '${r.data['k']}'),
  ];
  final alive = [
    for (final r in records)
      if (!r.isDeleted) (r.of, r.rowKey),
  ];
  expect(alive, unorderedEquals(rows));
  expect(
    records.where((r) => r.isDeleted && rows.contains((r.of, r.rowKey))),
    isEmpty,
  );
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  late AppDatabase db;

  AppDatabase opened(String sql) =>
      AppDatabase(NativeDatabase.memory(setup: (raw) => raw.execute(sql)));

  setUp(() {
    dir = Directory.systemTemp.createTempSync('paisa_sync');
    db = opened(_schema(15));
  });
  tearDown(() async {
    await expectRecorded(db);
    await db.close();
    dir.deleteSync(recursive: true);
  });

  Future<Map<(String, String?), SyncRecord>> records(AppDatabase db) async => {
    for (final r in await db.select(db.syncRecords).get())
      if (r.rowKey != null) (r.of, r.rowKey): r,
  };
  Future<SyncRecord> record(TableInfo table, Object key) async =>
      (await records(db))[(table.actualTableName, '$key')]!;
  Future<List<SyncRecord>> deleted() async => [
    for (final r in await db.select(db.syncRecords).get())
      if (r.isDeleted) r,
  ];

  /// Runs [change] and returns the rows whose record is new or was changed.
  Future<Set<(String, String?)>> touchedBy(
    Future<void> Function() change,
  ) async {
    final before = await records(db);
    await change();
    return {
      for (final MapEntry(:key, :value) in (await records(db)).entries)
        if (before[key] != value) key,
    };
  }

  final own = RegExp(r'^[0-9a-f]{32}$');

  group('the upgrade', () {
    test(
      'gives built-in rows the same id everywhere, and others not',
      () async {
        final again = opened(_schema(15));
        final fresh = AppDatabase(NativeDatabase.memory());
        addTearDown(again.close);
        addTearDown(fresh.close);
        final (a, b) = (await records(db), await records(again));
        expect(a.keys, b.keys);
        // The message log is in both, as both read the same messages.
        final same = {
          for (final k in a.keys)
            if (a[k]!.syncId == b[k]!.syncId) k,
        };
        final categories = {for (var i = 1; i <= 15; i++) ('categories', '$i')};
        expect(
          same.where((k) => k.$1 != 'ingest_log'),
          unorderedEquals({
            ('tracked_senders', '1'),
            ...categories, // 6 and 15 were renamed
            ('accounts', '1'),
            for (final i in [1, 2, 3]) ('budgets', '$i'), // of built-in rows
            ('salary', '1'),
            ('salary', '3'),
            for (final k in [
              'default_account',
              'sleep_from_paise',
              'hidden_insights',
              'invest_monthly_paise',
            ])
              ('settings', k),
          }),
        );
        expect(a[('categories', '6')]!.syncId, 'categories/expense/Shopping');
        expect(
          a[('categories', '15')]!.syncId,
          'categories/income/Investments',
        );
        for (final k in [('categories', '16'), ('transactions', '1')]) {
          expect(a[k]!.syncId, matches(own));
        }
        // A new install has them too, and loses to anything changed elsewhere.
        final new_ = await records(fresh);
        await expectRecorded(fresh);
        expect(new_.values.map((r) => r.changedAt).toSet(), {0});
        expect(new_.keys, {
          ('tracked_senders', '1'),
          ...categories,
          ('accounts', '1'),
          ('settings', 'default_account'),
        });
        for (final k in new_.keys) {
          expect(new_[k]!.syncId, a[k]!.syncId);
        }
      },
    );

    /// Schema 5 with the eight categories of Phase 1, two of the user's own,
    /// and the two for income after them.
    String phase1(String edits) =>
        '''
${_schema(5)}
UPDATE transactions SET category_id = NULL;
DELETE FROM budgets;
DELETE FROM categories;
INSERT INTO categories (id, name, color, emoji, type, sort_order) VALUES
  (1, 'Food', 1, '🍽️', 'expense', 0), (2, 'Travel', 1, '🚗', 'expense', 1),
  (3, 'Rent', 1, '🏠', 'expense', 2), (4, 'Bills', 1, '🧾', 'expense', 3),
  (5, 'Shopping', 1, '🛍️', 'expense', 4), (6, 'Health', 1, '🩺', 'expense', 5),
  (7, 'Entertainment', 1, '🎬', 'expense', 6),
  (8, 'Other', 1, '📦', 'expense', 7),
  (9, 'Groceries', 1, '🛒', 'expense', 8), (10, 'Pets', 1, '🐶', 'expense', 9),
  (11, 'Salary', 1, '💰', 'income', 0),
  (12, 'Investments', 1, '📊', 'income', 1),
  (13, 'Tips', 1, '🪙', 'income', 2);
$edits
''';
    for (final (what, edits, income) in [
      ('as they were', '', {11: 'Salary', 12: 'Investments'}),
      (
        'edited',
        "UPDATE categories SET name = 'X' || id, emoji = '🎯' "
            'WHERE id IN (2, 5, 11, 12);',
        {11: 'Salary', 12: 'Investments'},
      ),
      (
        'edited, with one deleted',
        "DELETE FROM categories WHERE id = 11;"
            "UPDATE categories SET name = 'Shares' WHERE id = 12;",
        {12: 'Investments'},
      ),
      (
        'deleted, with one like it',
        'DELETE FROM categories WHERE id IN (11, 12);',
        <int, String>{},
      ),
    ]) {
      test('knows the categories of Phase 1, $what', () async {
        final old = opened(phase1(edits));
        addTearDown(old.close);
        await expectRecorded(old);
        final named = {
          for (final MapEntry(:key, :value) in (await records(old)).entries)
            if (key.$1 == 'categories' && !own.hasMatch(value.syncId))
              int.parse(key.$2!): value.syncId,
        };
        expect(named, {
          for (final (i, name) in [
            'Food',
            'Travel',
            'Rent',
            'Bills',
            'Shopping',
            'Health',
            'Entertainment',
            'Other',
          ].indexed)
            i + 1: 'categories/expense/$name',
          for (final MapEntry(:key, :value) in income.entries)
            key: 'categories/income/$value',
        });
      });
    }

    for (final version in [5, 7, 15]) {
      test('from schema $version is all or nothing', () async {
        final path = '${dir.path}/live.sqlite';
        final raw = NativeDatabase(
          File(path),
          setup: (raw) => raw.execute(_schema(version)),
        );
        await raw.ensureOpen(_AsItIs(version));
        await raw.close();
        final before = File(path).readAsBytesSync();

        // Fails at the first statement, then at the second, and so on.
        var (failures, stopped) = (0, 0);
        while (true) {
          final fails = _FailsAt(failures + 1);
          final live = AppDatabase(
            NativeDatabase(File(path)).interceptWith(fails),
          );
          try {
            await live.customSelect('SELECT 1').get();
            await expectRecorded(live);
            await live.close();
            if (!fails.reached) break;
            // Drift allows one of its own statements to fail.
            File(path).writeAsBytesSync(before);
            failures++;
            continue;
          } on _Stopped {
            failures++;
            await live.close();
          }
          final after = File(path).readAsBytesSync();
          if (after[63] == db.schemaVersion) {
            // It was done, and only the opening after it failed.
            File(path).writeAsBytesSync(before);
            continue;
          }
          stopped++;
          // SQLite may count a write that was taken back in its header.
          expect(after.sublist(100), before.sublist(100), reason: '$failures');
          expect(after[63], version);
        }
        expect(stopped, greaterThan(100));
      });
    }
  });

  group('a change', () {
    test(
      'to any column of any table is recorded, and only of that row',
      () async {
        await db.customStatement('PRAGMA foreign_keys = OFF');
        await db.customStatement('PRAGMA ignore_check_constraints = ON');
        for (final t in db.syncedTables) {
          final name = t.actualTableName;
          if (name == 'settings') continue;
          final id =
              (await db
                      .customSelect('SELECT MAX(id) AS id FROM $name')
                      .getSingle())
                  .read<int>('id');
          for (final c in t.$columns.where((c) => c.name != 'id')) {
            final value = c.type == DriftSqlType.string
                ? "COALESCE(${c.name}, '') || 'x'"
                : 'COALESCE(${c.name}, 0) + 1000';
            final touched = await touchedBy(
              () => db.customStatement(
                'UPDATE $name SET ${c.name} = $value WHERE id = $id',
              ),
            );
            expect(touched, {(name, '$id')}, reason: '$name.${c.name}');
            expect(
              await touchedBy(
                () => db.customStatement(
                  'UPDATE $name SET ${c.name} = ${c.name}',
                ),
              ),
              isEmpty,
              reason: 'nothing changed',
            );
          }
          await db.customStatement('DELETE FROM $name WHERE id = $id');
          expect((await record(t, id)).isDeleted, isTrue);
        }
      },
    );

    test(
      'is later than the one before, also with the clock put back',
      () async {
        const ahead = 9999999999999;
        await db.customStatement('UPDATE sync_records SET changed_at = $ahead');
        await db.updateTransaction(
          1,
          const TransactionsCompanion(note: Value('Bonus')),
        );
        expect((await record(db.transactions, 1)).changedAt, ahead + 1);
        final row = (await db.select(db.transactions).get()).first;
        await db.deleteTransaction(1);
        expect((await record(db.transactions, 1)).changedAt, ahead + 2);
        await db.restoreTransaction(row);
        expect((await record(db.transactions, 1)).changedAt, ahead + 3);
      },
    );

    test('of many rows at once is recorded for each that changed', () async {
      final ids = [for (final c in await db.watchCategories().first) c.id];
      final moved = {
        for (final (i, id) in ids.indexed)
          if (i > 0) id,
      };
      await db.reorderCategories(ids);
      expect(
        await touchedBy(
          () => db.reorderCategories([ids.last, ...ids.take(ids.length - 1)]),
        ),
        {
          ('categories', '${ids.first}'),
          for (final id in moved) ('categories', '$id'),
        },
      );
      expect(
        await touchedBy(() => db.reorderAccounts([1, 2])),
        isEmpty, // they were in that order
      );
      // Its transactions and wishes lose it, and its limit goes with it.
      expect(await touchedBy(() => db.deleteCategory(6)), {
        ('categories', '6'),
        ('transactions', '21'),
        ('wishes', '1'),
      });
      expect(await touchedBy(() => db.deleteCategory(1)), {
        ('categories', '1'),
        ('budgets', '1'),
        ('bills', '1'),
        for (final id in [2, 6, 13]) ('transactions', '$id'),
      });
    });

    test('of a setting is recorded only for a choice of the user', () async {
      expect(
        await touchedBy(() async {
          await db.setSetting('appearance', 'light');
          await db.setCurrentAccount(2);
          await db.setCategoryFilter({1});
          await db.setCategoryFilter(null);
        }),
        isEmpty,
      );
      expect(
        await touchedBy(() async {
          await db.setSalaryDay(25);
          await db.setDefaultAccount(2);
        }),
        {('settings', 'salary_day'), ('settings', 'default_account')},
      );
      await db.setSalaryDay(null);
      expect((await record(db.settings, 'salary_day')).isDeleted, isTrue);
      await db.setSalaryDay(1);
      expect(
        (await record(db.settings, 'salary_day')).syncId,
        'settings/salary_day',
      );
      expect(() => db.setSetting('new', 'x'), throwsAssertionError);
    });

    test('of a limit, salary or bill payment keeps its id', () async {
      final limit = await record(db.budgets, 1);
      final salary = await record(db.salary, 1);
      await db.setBudget(1, 1, null, 5);
      await db.setSalary(1, null, 7);
      final after = await db.select(db.syncRecords).get();
      for (final before in [limit, salary]) {
        final now = after.singleWhere((r) => r.syncId == before.syncId);
        expect(now.isDeleted, isFalse);
        expect(now.rowKey, isNot(before.rowKey)); // it is a new row here
        expect(now.changedAt, greaterThan(before.changedAt));
      }
      final paid = (await db.select(db.billPayments).get()).first;
      final id = (await record(db.billPayments, paid.id)).syncId;
      await db.unlinkPayment(paid);
      expect((await deleted()).map((r) => r.syncId), [id]);
      // Added with "or ignore", which must not reach the record.
      await db.linkPayment(paid.billId, paid.dueMonth, 7, byUser: true);
      await db.linkPayment(paid.billId, paid.dueMonth, 9, byUser: true);
      expect(await deleted(), isEmpty);
      await expectRecorded(db);
    });
  });

  test(
    'two devices give a fetched price, a message and a limit one id',
    () async {
      final other = AppDatabase(NativeDatabase.memory());
      await db.close();
      db = AppDatabase(NativeDatabase.memory());
      addTearDown(other.close);
      final FundNav nav = (
        code: '100001',
        name: 'Sample Index Fund',
        priceE4: 500000,
        on: DateTime(2026, 11, 19),
      );
      for (final d in [db, other]) {
        // Other numbers on the other device.
        if (d == other) {
          await d.addHolding(
            name: 'Other',
            kind: HoldingKind.stock,
            code: null,
          );
        }
        final fund = await d.addHolding(
          name: 'Fund',
          kind: HoldingKind.fund,
          code: null,
        );
        // As if it had come from there by sync.
        await d.customStatement(
          "UPDATE sync_records SET sync_id = 'fund' "
          "WHERE table_name = 'holdings' AND row_key = '$fund'",
        );
        await d.linkHolding(fund, nav);
        await d.applyFundPrices({'100001': nav}, DateTime(2026, 11, 20));
        await d.setBudget(1, 2, '2026-11', d == db ? 100 : 200);
        await ingestInbox(
          d,
          jsonEncode({
            'text':
                'Sent Rs.50.00 From HDFC Bank A/C *0000 To SAMPLE KIOSK '
                'On 18/11/26 Ref 600000000099',
            'received_at': '2026-11-18T10:00:00Z',
            'source': 'intent',
          }),
        );
        await expectRecorded(d);
      }
      final ids = [
        for (final d in [db, other])
          {
            for (final MapEntry(:key, :value) in (await records(d)).entries)
              if (value.changedAt > 0) key.$1: value.syncId,
          },
      ];
      for (final table in ['holding_prices', 'budgets', 'ingest_log']) {
        expect(ids[0][table], ids[1][table], reason: table);
      }
      expect(ids[0]['holding_prices'], 'holding_prices/fund/100001/2026-11-19');
      // Its entry is the user's: Phase 23 joins the two by the rules of 5.24.
      expect(ids[0]['transactions'], isNot(ids[1]['transactions']));

      // Changed by hand it keeps that id, and one fetched again gets its own.
      final price = (await db.select(db.holdingPrices).get()).single;
      await db.savePrice(
        price.holdingId,
        1,
        DateTime(2026, 11, 1),
        existing: price,
      );
      await db.applyFundPrices({'100001': nav}, DateTime(2026, 11, 20));
      await expectRecorded(db);
    },
  );

  test('Undo brings back every row with the id it had', () async {
    final before = await records(db);
    Future<void> expectBack() async {
      final after = await records(db);
      expect(
        after.map((k, r) => MapEntry(k, (r.syncId, r.isDeleted))),
        before.map((k, r) => MapEntry(k, (r.syncId, r.isDeleted))),
      );
    }

    // One that a bill was paid with: its payment is a new row here.
    final row = (await db.select(db.transactions).get()).firstWhere(
      (t) => t.id == 6,
    );
    final payment = await db.deleteTransaction(row.id);
    expect(
      (await deleted()).map((r) => r.of),
      unorderedEquals(['transactions', 'bill_payments']),
    );
    await db.restoreTransaction(row, payment);
    expect(await deleted(), isEmpty);
    expect(
      (await record(db.transactions, 6)).syncId,
      before[('transactions', '6')]!.syncId,
    );
    before[('bill_payments', '4')] = before.remove(('bill_payments', '1'))!;
    await expectBack();

    final event = (await db.watchEvents().first).firstWhere((e) => e.id == 1);
    final marked = await db.deleteEvent(event.id);
    expect((await deleted()).single.of, 'events');
    await db.restoreEvent(event, marked);
    await expectBack();

    final goal = (await db.watchGoals().first).first;
    await db.restoreGoal(goal, await db.deleteGoal(goal.id));
    await expectBack();

    final transfer = (await db.watchTransfers().first).last;
    await db.deleteTransfer(transfer.id);
    await db.restoreTransfer(transfer);
    await expectBack();

    final wish = (await db.watchWishes().first).first;
    await db.deleteWish(wish.id);
    await db.restoreWish(wish);
    await expectBack();

    final point = (await db.watchBalancePoints().first).first;
    await db.deleteBalancePoint(point.id);
    await db.restoreBalancePoint(point);
    await expectBack();

    final trade = (await db.watchTrades().first)[1];
    await db.deleteTrade(trade);
    await db.restoreTrade(trade);
    final price = (await db.watchHoldingPrices().first).first;
    await db.deletePrice(price.id);
    await db.restorePrice(price);
    await expectBack();

    final gone = await db.deleteHolding(1);
    expect(await deleted(), hasLength(1 + 4 + 3));
    await db.restoreHolding(gone);
    await expectBack();
  });

  test(
    'a row held by a transfer or a purchase comes back with its id',
    () async {
      Future<TransactionRow> row(int id) async =>
          (await db.select(db.transactions).get()).firstWhere(
            (t) => t.id == id,
          );
      final (a, b) = (
        (await record(db.transactions, 9)).syncId,
        (await record(db.transactions, 15)).syncId,
      );
      await db.markAsTransfer(await row(9), 2);
      await db.markAsTrade(await row(15), 1, units: 10000);
      expect((await deleted()).map((r) => r.syncId), unorderedEquals([a, b]));

      // Also from a backup, after which the numbers mean other rows.
      final path = '${dir.path}/held.sqlite';
      await writeBackup(db, path);
      await db.close();
      db = AppDatabase(NativeDatabase.memory());
      await prepareRestore(path, '${dir.path}/work.sqlite', db.schemaVersion);
      await applyRestore(db, '${dir.path}/work.sqlite');
      await expectRecorded(db);

      await db.unmarkTransfer((await db.watchTransfers().first).last);
      await db.unmarkTrade((await db.watchTrades().first).last);
      final back = (await db.select(db.transactions).get()).reversed.take(2);
      expect(back.map((r) => r.note), ['SAMPLE BAKERY', 'SAMPLE STORE']);
      expect(
        [for (final r in back) (await record(db.transactions, r.id)).syncId],
        [b, a],
      );
      expect((await deleted()).where((r) => r.of == 'transactions'), isEmpty);
      // One held since before the upgrade has no id to come back to.
      await db.unmarkTransfer(
        (await db.watchTransfers().first).firstWhere((t) => t.id == 4),
      );
    },
  );

  test('messages, quick adds, widget ticks and imports are recorded', () async {
    final before = await records(db);
    for (final line in [
      {
        'text':
            'Sent Rs.50.00 From HDFC Bank A/C *0000 To SAMPLE KIOSK '
            'On 20/11/26 Ref 600000000099',
        'received_at': '2026-11-20T10:00:00Z',
        'source': 'intent',
      },
      {
        'source': 'quick_add',
        'received_at': '2026-11-20T10:00:01.123Z',
        'type': 'debit',
        'amount_paise': 12000,
        'category_id': 3,
      },
      {
        'source': 'wish',
        'text': 'Kettle',
        'received_at': '2026-11-20T10:00:02.123Z',
      },
      {
        'source': 'bill_paid',
        'bill_id': 3,
        'due_month': '2026-11',
        'received_at': '2026-11-20T10:00:03.123Z',
      },
    ]) {
      await ingestInbox(db, jsonEncode(line));
    }
    await applyImport(db, [
      QuantoRow(
        date: DateTime(2026, 11, 2),
        paise: 100,
        type: TransactionType.debit,
        category: 'Plants',
        name: 'Fern',
        account: '',
      ),
    ]);
    await expectRecorded(db);
    final added = <String, int>{};
    for (final k in (await records(db)).keys) {
      if (!before.containsKey(k)) added[k.$1] = (added[k.$1] ?? 0) + 1;
    }
    expect(added, {
      'transactions': 4,
      'ingest_log': 4,
      'wishes': 1,
      'bill_payments': 1,
      'categories': 1,
    });
  });

  test(
    'a restore is a change: other rows are deleted, its own come back',
    () async {
      final path = '${dir.path}/backup.sqlite';
      final work = '${dir.path}/work.sqlite';
      await db.deleteTransaction(1); // before the backup
      final early = (await deleted()).single.syncId;
      await writeBackup(db, path);
      final then = await records(db)
        ..remove(('transactions', '1'));

      await db.deleteTransaction(2);
      await db.updateTransaction(
        3,
        const TransactionsCompanion(note: Value('Changed since')),
      );
      final added = await db.addTransaction(
        TransactionsCompanion.insert(
          type: TransactionType.debit,
          amountPaise: 1,
          occurredAt: DateTime(2026),
          source: TransactionSource.manual,
        ),
      );
      final since = await record(db.transactions, added);
      final changed = await record(db.transactions, 3);
      await prepareRestore(path, work, db.schemaVersion);
      await applyRestore(db, work);

      await expectRecorded(db);
      final now = await records(db);
      expect(
        now.map((k, r) => MapEntry(k, r.syncId)),
        then.map((k, r) => MapEntry(k, r.syncId)),
      );
      expect(
        now[('transactions', '3')]!.changedAt,
        greaterThan(changed.changedAt),
      );
      expect(
        (await deleted()).map((r) => r.syncId),
        unorderedEquals([early, since.syncId]),
      );

      // A new row that gets the number of a deleted one is still a new row.
      await db.customStatement(
        "UPDATE sqlite_sequence SET seq = 22 WHERE name = 'transactions'",
      );
      final next = await db.addTransaction(
        TransactionsCompanion.insert(
          type: TransactionType.debit,
          amountPaise: 1,
          occurredAt: DateTime(2026),
          source: TransactionSource.manual,
        ),
      );
      expect(next, added);
      expect((await record(db.transactions, next)).syncId, isNot(since.syncId));
      expect(await deleted(), hasLength(2));
    },
  );
}

class _AsItIs extends QueryExecutorUser {
  _AsItIs(this.schemaVersion);

  @override
  final int schemaVersion;

  @override
  Future<void> beforeOpen(QueryExecutor executor, OpeningDetails details) =>
      Future.value();
}

class _Seen extends QueryExecutorUser {
  _Seen(this._user, this._by);

  final QueryExecutorUser _user;
  final QueryInterceptor _by;

  @override
  int get schemaVersion => _user.schemaVersion;

  @override
  Future<void> beforeOpen(QueryExecutor executor, OpeningDetails details) =>
      _user.beforeOpen(executor.interceptWith(_by), details);
}

class _Stopped implements Exception {}

/// Stops the [_at]th statement.
class _FailsAt extends QueryInterceptor {
  _FailsAt(this._at);

  final int _at;
  int _count = 0;

  bool get reached => _count >= _at;

  void _next() {
    if (++_count == _at) throw _Stopped();
  }

  // Or the upgrade, which gets the executor within, would not be seen.
  @override
  Future<bool> ensureOpen(QueryExecutor executor, QueryExecutorUser user) =>
      executor.ensureOpen(_Seen(user, this));

  @override
  Future<void> runCustom(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    _next();
    await executor.runCustom(statement, args);
  }

  @override
  Future<int> runInsert(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    _next();
    return executor.runInsert(statement, args);
  }

  @override
  Future<int> runUpdate(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    _next();
    return executor.runUpdate(statement, args);
  }

  @override
  Future<void> runBatched(
    QueryExecutor executor,
    BatchedStatements statements,
  ) async {
    _next();
    await executor.runBatched(statements);
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    _next();
    return executor.runSelect(statement, args);
  }
}
