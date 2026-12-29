import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

import '../core/period.dart';
import '../domain/accounts.dart';
import '../domain/categories.dart';
import '../domain/models.dart';
import '../domain/parser/parser.dart';

part 'database.g.dart';

class TrackedSenders extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get label => text()();
  TextColumn get matchPattern => text()();
  TextColumn get bank => textEnum<Bank>()();
}

class Settings extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

class Categories extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();
  IntColumn get color => integer()(); // ARGB
  TextColumn get emoji => text().withDefault(const Constant('🎯'))();
  TextColumn get type =>
      textEnum<CategoryType>().withDefault(const Constant('expense'))();
  IntColumn get sortOrder => integer()();
  BoolColumn get isArchived => boolean().withDefault(const Constant(false))();
}

class Accounts extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();
  TextColumn get kind => textEnum<AccountKind>()();
  TextColumn get emoji => text()();
  IntColumn get color => integer()(); // ARGB
  TextColumn get last4 => text().nullable()();
  TextColumn get bank => textEnum<Bank>().nullable()();
  IntColumn get sortOrder => integer()();
  BoolColumn get isArchived => boolean().withDefault(const Constant(false))();
}

// COALESCE because SQLite treats NULLs as distinct: allows one default row only.
@TableIndex.sql(
  "CREATE UNIQUE INDEX budgets_category_month ON budgets (account_id, category_id, COALESCE(month, ''))",
)
class Budgets extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get accountId => integer().references(Accounts, #id)();
  IntColumn get categoryId => integer().references(Categories, #id)();
  TextColumn get month => text().nullable()();
  IntColumn get amountPaise => integer()();
}

@DataClassName('SalaryRow')
@TableIndex.sql(
  "CREATE UNIQUE INDEX salary_month ON salary (account_id, COALESCE(month, ''))",
)
class Salary extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get accountId => integer().references(Accounts, #id)();
  TextColumn get month => text().nullable()();
  IntColumn get amountPaise => integer()();
}

@DataClassName('TransactionRow')
class Transactions extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get type => textEnum<TransactionType>()();
  IntColumn get amountPaise => integer()();
  DateTimeColumn get occurredAt => dateTime()();
  TextColumn get counterparty => text().nullable()();
  TextColumn get accountLast4 => text().nullable()();
  TextColumn get bank => textEnum<Bank>().nullable()();
  TextColumn get refNo => text().nullable()();
  TextColumn get source => textEnum<TransactionSource>()();
  IntColumn get categoryId =>
      integer().nullable().references(Categories, #id)();
  TextColumn get note => text().nullable()();
  TextColumn get rawText => text().nullable()();
  IntColumn get accountId => integer().nullable().references(Accounts, #id)();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

@DataClassName('IngestLogRow')
class IngestLog extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get fingerprint => text().unique()();
  DateTimeColumn get ingestedAt => dateTime()();
  TextColumn get status => textEnum<IngestStatus>()();
  TextColumn get refNo => text().nullable()();
  // Failed messages have no transaction, and SPEC 5.1 must still show their text.
  TextColumn get rawText => text().nullable()();
}

@DriftDatabase(
  tables: [
    TrackedSenders,
    Categories,
    Accounts,
    Budgets,
    Salary,
    Transactions,
    IngestLog,
    Settings,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor])
    : super(executor ?? driftDatabase(name: 'paisa'));

  @override
  int get schemaVersion => 7;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await batch(
        (b) => b.insertAll(categories, [
          ..._seeds(_expenseSeeds, CategoryType.expense),
          ..._seeds(_incomeSeeds, CategoryType.income),
        ]),
      );
      await into(trackedSenders).insert(_seedSender);
      await _addFirstAccount();
    },
    onUpgrade: (m, from, to) async {
      if (from < 6) {
        // First, as later steps read transactions with every current column.
        await m.createTable(accounts);
        await m.addColumn(transactions, transactions.accountId);
      }
      if (from < 2) {
        await m.createTable(settings);
        await into(trackedSenders).insert(_seedSender);
      }
      if (from < 3) {
        // Matches on colour, so categories added by the user move with the seed.
        for (final (i, old) in _phase1Colors.indexed) {
          await customStatement(
            'UPDATE categories SET color = ? WHERE color = ?',
            [categoryColors[i], old],
          );
        }
      }
      if (from < 4) {
        // Ids stay, so transactions and budgets keep their links. The expense
        // seed changed too, but renaming someone's categories is not ours to do.
        await m.addColumn(categories, categories.emoji);
        await m.addColumn(categories, categories.type);
        await customStatement('''
          UPDATE categories SET emoji = CASE icon
            WHEN 'restaurant' THEN '🍽️'
            WHEN 'directions_car' THEN '🚗'
            WHEN 'home' THEN '🏠'
            WHEN 'receipt_long' THEN '🧾'
            WHEN 'shopping_bag' THEN '🛍️'
            WHEN 'favorite' THEN '🩺'
            WHEN 'movie' THEN '🎬'
            ELSE '📦' END
        ''');
        await customStatement('ALTER TABLE categories DROP COLUMN icon');
        await batch(
          (b) => b.insertAll(
            categories,
            _seeds(_incomeSeeds, CategoryType.income),
          ),
        );
      }
      if (from < 5) await moveSmsPartyToNote();
      if (from < 6) await _addFirstAccount();
      if (from < 7) await _giveSalaryAndLimitsAnAccount(m);
    },
    beforeOpen: (_) => customStatement('PRAGMA foreign_keys = ON'),
  );

  /// SPEC 5.20: one salary account, the default, holding every existing row, with
  /// the last 4 digits most of them carry.
  Future<void> _addFirstAccount() async {
    final top = await customSelect(
      'SELECT account_last4, bank FROM transactions '
      'WHERE account_last4 IS NOT NULL GROUP BY account_last4, bank '
      'ORDER BY COUNT(*) DESC, MAX(id) DESC LIMIT 1',
    ).getSingleOrNull();
    final look = accountDefaults[AccountKind.salary]!;
    final id = await into(accounts).insert(
      AccountsCompanion.insert(
        name: salaryAccountName,
        kind: AccountKind.salary,
        emoji: look.emoji,
        color: look.color,
        last4: Value(top?.read<String>('account_last4')),
        bank: Value(Bank.values.asNameMap()[top?.read<String?>('bank')]),
        sortOrder: 0,
      ),
    );
    await customStatement('UPDATE transactions SET account_id = ?', [id]);
    await setSetting(_defaultAccountKey, '$id');
  }

  /// SPEC 5.20: salary and limits were one set for every account. They stay with
  /// the default account, or the first salary account if that is a savings one.
  Future<void> _giveSalaryAndLimitsAnAccount(Migrator m) async {
    final fallback = await defaultAccountId();
    final owner = await customSelect(
      'SELECT id FROM accounts '
      "ORDER BY kind = 'salary' DESC, id = ? DESC, is_archived, sort_order "
      'LIMIT 1',
      variables: [Variable(fallback)],
    ).getSingle();
    final id = Constant(owner.read<int>('id'));
    // Without the account they would refuse a second account's rows.
    await customStatement('DROP INDEX budgets_category_month');
    await customStatement('DROP INDEX salary_month');
    await m.alterTable(
      TableMigration(
        budgets,
        newColumns: [budgets.accountId],
        columnTransformer: {budgets.accountId: id},
      ),
    );
    await m.alterTable(
      TableMigration(
        salary,
        newColumns: [salary.accountId],
        columnTransformer: {salary.accountId: id},
      ),
    );
    await m.createIndex(budgetsCategoryMonth);
    await m.createIndex(salaryMonth);
  }

  /// SPEC 5.18: the party moves from name to note, unless the user renamed the
  /// row or gave it a note. Share rows hold bank SMS text too, so they move.
  Future<void> moveSmsPartyToNote() async {
    final rows =
        await (select(transactions)..where(
              (t) =>
                  t.source.isInValues([
                    TransactionSource.sms,
                    TransactionSource.share,
                  ]) &
                  t.counterparty.isNotNull() &
                  t.rawText.isNotNull() &
                  t.bank.isNotNull() &
                  (t.note.isNull() | t.note.equals('')),
            ))
            .get();
    for (final row in rows) {
      final parsed = parseMessage(normaliseMessage(row.rawText!), row.bank!);
      if (parsed?.counterparty != row.counterparty) continue;
      await (update(transactions)..where((t) => t.id.equals(row.id))).write(
        TransactionsCompanion(
          counterparty: const Value(null),
          note: Value(row.counterparty),
        ),
      );
    }
  }

  /// Distinct non-blank names (or notes) on an account's rows of [type], most
  /// recent first.
  Stream<List<String>> watchRecentTexts(
    TransactionType type, {
    required bool notes,
    required int? accountId,
  }) {
    final column = notes ? 'note' : 'counterparty';
    return customSelect(
      'SELECT $column AS v FROM transactions '
      "WHERE type = ? AND account_id = ? AND TRIM(COALESCE($column, '')) <> '' "
      'GROUP BY $column ORDER BY MAX(occurred_at) DESC, MAX(id) DESC',
      variables: [Variable.withString(type.name), Variable(accountId)],
      readsFrom: {transactions},
    ).watch().map((rows) => [for (final r in rows) r.read<String>('v')]);
  }

  /// Archived ones too, as old rows still need their name and colour.
  Stream<List<Category>> watchCategories() => (select(
    categories,
  )..orderBy([(c) => OrderingTerm(expression: c.sortOrder)])).watch();

  Stream<List<TrackedSender>> watchTrackedSenders() =>
      select(trackedSenders).watch();

  Stream<int> watchImportedCount() => ingestLog
      .count(where: (l) => l.status.equalsValue(IngestStatus.parsed))
      .watchSingle();

  Stream<List<IngestLogRow>> watchFailedMessages() =>
      (select(ingestLog)
            ..where((l) => l.status.equalsValue(IngestStatus.failed))
            ..orderBy([
              (l) => OrderingTerm.desc(l.ingestedAt),
              (l) => OrderingTerm.desc(l.id),
            ]))
          .watch();

  /// Newest first.
  Stream<List<TransactionRow>> watchTransactions(Period period) =>
      (select(transactions)
            ..where(
              (t) =>
                  t.occurredAt.isBiggerOrEqualValue(period.start) &
                  t.occurredAt.isSmallerThanValue(period.end),
            )
            ..orderBy([
              (t) => OrderingTerm.desc(t.occurredAt),
              (t) => OrderingTerm.desc(t.id),
            ]))
          .watch();

  // shortcut: charts total every row in Dart, fine for one person's messages;
  // move to SQL aggregates if the Dashboards tab ever feels slow.
  Stream<List<TransactionRow>> watchAllTransactions() =>
      select(transactions).watch();

  /// Oldest and newest transaction dates; both null when there are none.
  Stream<(DateTime?, DateTime?)> watchTransactionBounds() {
    final first = transactions.occurredAt.min();
    final last = transactions.occurredAt.max();
    return (selectOnly(transactions)..addColumns([first, last]))
        .map((row) => (row.read(first), row.read(last)))
        .watchSingle();
  }

  /// A row that names no account goes to the default one (SPEC 5.20).
  Future<void> addTransaction(TransactionsCompanion row) async =>
      into(transactions).insert(
        row.accountId.present
            ? row
            : row.copyWith(accountId: Value(await defaultAccountId())),
      );

  Future<void> updateTransaction(int id, TransactionsCompanion changes) =>
      (update(transactions)..where((t) => t.id.equals(id))).write(
        changes.copyWith(updatedAt: Value(DateTime.now())),
      );

  /// ingest_log is left alone, so a deleted SMS is not imported again.
  Future<void> deleteTransaction(int id) =>
      (delete(transactions)..where((t) => t.id.equals(id))).go();

  Future<void> restoreTransaction(TransactionRow row) =>
      into(transactions).insert(row);

  /// Null means calendar months (SPEC 5.11).
  Stream<int?> watchSalaryDay() =>
      (select(settings)..where((s) => s.key.equals(_salaryDayKey)))
          .watchSingleOrNull()
          .map((row) => row == null ? null : int.tryParse(row.value));

  Future<void> setSalaryDay(int? day) => day == null
      ? (delete(settings)..where((s) => s.key.equals(_salaryDayKey))).go()
      : into(settings).insertOnConflictUpdate(
          SettingsCompanion.insert(key: _salaryDayKey, value: '$day'),
        );

  Stream<String?> watchSetting(String key) =>
      (select(settings)..where((s) => s.key.equals(key)))
          .watchSingleOrNull()
          .map((row) => row?.value);

  /// A null [value] removes the row.
  Future<void> setSetting(String key, String? value) => value == null
      ? (delete(settings)..where((s) => s.key.equals(key))).go()
      : into(settings).insertOnConflictUpdate(
          SettingsCompanion.insert(key: key, value: value),
        );

  /// Amounts by month for each account id; the null key is the default.
  Stream<Map<int, Map<String?, int>>> watchSalaryAmounts() =>
      select(salary).watch().map((rows) {
        final amounts = <int, Map<String?, int>>{};
        for (final row in rows) {
          (amounts[row.accountId] ??= {})[row.month] = row.amountPaise;
        }
        return amounts;
      });

  /// A null [month] is the default; null [paise] removes the row.
  Future<void> setSalary(int account, String? month, int? paise) =>
      transaction(() async {
        await (delete(salary)..where(
              (s) =>
                  s.accountId.equals(account) &
                  (month == null ? s.month.isNull() : s.month.equals(month)),
            ))
            .go();
        if (paise != null) {
          await into(salary).insert(
            SalaryCompanion.insert(
              accountId: account,
              month: Value(month),
              amountPaise: paise,
            ),
          );
        }
      });

  /// Amounts by month, for each category id, for each account id; the null key is
  /// the default.
  Stream<Map<int, Map<int, Map<String?, int>>>> watchBudgetAmounts() =>
      select(budgets).watch().map((rows) {
        final amounts = <int, Map<int, Map<String?, int>>>{};
        for (final row in rows) {
          ((amounts[row.accountId] ??= {})[row.categoryId] ??= {})[row.month] =
              row.amountPaise;
        }
        return amounts;
      });

  /// A null [month] is the default; null [paise] removes the row.
  Future<void> setBudget(
    int account,
    int categoryId,
    String? month,
    int? paise,
  ) => transaction(() async {
    await (delete(budgets)..where(
          (b) =>
              b.accountId.equals(account) &
              b.categoryId.equals(categoryId) &
              (month == null ? b.month.isNull() : b.month.equals(month)),
        ))
        .go();
    if (paise != null) {
      await into(budgets).insert(
        BudgetsCompanion.insert(
          accountId: account,
          categoryId: categoryId,
          month: Value(month),
          amountPaise: paise,
        ),
      );
    }
  });

  /// Returns the existing category if the name is taken for that type, so a
  /// double tap on a quick add cannot create two.
  Future<Category> addCategory({
    required String name,
    required CategoryType type,
    required String emoji,
    required int color,
  }) => transaction(() async {
    final all = await select(categories).get();
    for (final c in all) {
      if (c.type == type && nameTaken([c.name], name)) return c;
    }
    final last = all.fold(-1, (a, c) => a > c.sortOrder ? a : c.sortOrder);
    return into(categories).insertReturning(
      CategoriesCompanion.insert(
        name: name.trim(),
        color: color,
        emoji: Value(emoji),
        type: Value(type),
        sortOrder: last + 1,
      ),
    );
  });

  Future<void> updateCategory(
    int id, {
    required String name,
    required String emoji,
    required int color,
  }) => (update(categories)..where((c) => c.id.equals(id))).write(
    CategoriesCompanion(
      name: Value(name.trim()),
      emoji: Value(emoji),
      color: Value(color),
    ),
  );

  Future<void> setCategoryArchived(int id, bool archived) =>
      transaction(() async {
        await (update(categories)..where((c) => c.id.equals(id))).write(
          CategoriesCompanion(isArchived: Value(archived)),
        );
        if (archived) await _dropFromFilter(id);
      });

  Future<int> countCategoryTransactions(int id) =>
      transactions.count(where: (t) => t.categoryId.equals(id)).getSingle();

  /// Its transactions become uncategorised; its budgets go with it.
  Future<void> deleteCategory(int id) => transaction(() async {
    await (update(transactions)..where((t) => t.categoryId.equals(id))).write(
      TransactionsCompanion(
        categoryId: const Value(null),
        updatedAt: Value(DateTime.now()),
      ),
    );
    await (delete(budgets)..where((b) => b.categoryId.equals(id))).go();
    await (delete(categories)..where((c) => c.id.equals(id))).go();
    await _dropFromFilter(id);
  });

  /// [ids] in their new order.
  Future<void> reorderCategories(List<int> ids) => transaction(() async {
    for (final (i, id) in ids.indexed) {
      await (update(categories)..where((c) => c.id.equals(id))).write(
        CategoriesCompanion(sortOrder: Value(i)),
      );
    }
  });

  /// In the user's order. Archived ones too, as their rows still count.
  Stream<List<Account>> watchAccounts() => (select(
    accounts,
  )..orderBy([(a) => OrderingTerm(expression: a.sortOrder)])).watch();

  Stream<int?> watchDefaultAccountId() =>
      watchSetting(_defaultAccountKey).map((v) => int.tryParse(v ?? ''));

  Future<int?> defaultAccountId() async {
    final row = await (select(
      settings,
    )..where((s) => s.key.equals(_defaultAccountKey))).getSingleOrNull();
    return int.tryParse(row?.value ?? '');
  }

  /// The account the tabs show; null means the default.
  Stream<int?> watchCurrentAccountId() =>
      watchSetting(_currentAccountKey).map((v) => int.tryParse(v ?? ''));

  Future<void> setCurrentAccount(int id) =>
      setSetting(_currentAccountKey, '$id');

  /// The account a bank message belongs to (SPEC 5.20), archived or not: its
  /// rows must not turn up in another account's figures.
  Future<int?> accountForMessage(String last4, Bank bank) async {
    final matches = await (select(
      accounts,
    )..where((a) => a.last4.equals(last4))).get();
    for (final a in matches) {
      if (sameBank(a.bank, bank)) return a.id;
    }
    return defaultAccountId();
  }

  Expression<bool> _movable(String last4, Bank? bank, int? id) =>
      transactions.accountLast4.equals(last4) &
      (bank == null
          ? const Constant(true)
          : transactions.bank.isNull() | transactions.bank.equalsValue(bank)) &
      (id == null
          ? const Constant(true)
          : transactions.accountId.isNull() |
                transactions.accountId.equals(id).not());

  /// Rows carrying [last4] that are not in account [id], null for a new one.
  Future<int> countRowsToMove(String last4, Bank? bank, int? id) =>
      transactions.count(where: (_) => _movable(last4, bank, id)).getSingle();

  /// Adds an account, or changes [existing]. [moveRows] also brings over the
  /// rows that carry its last 4 digits.
  Future<int> saveAccount({
    Account? existing,
    required String name,
    required AccountKind kind,
    required String emoji,
    required int color,
    required String? last4,
    bool moveRows = false,
  }) => transaction(() async {
    final row = AccountsCompanion(
      name: Value(name.trim()),
      kind: Value(kind),
      emoji: Value(emoji),
      color: Value(color),
      last4: Value(last4),
    );
    final int id;
    if (existing == null) {
      final all = await select(accounts).get();
      final last = all.fold(-1, (a, c) => a > c.sortOrder ? a : c.sortOrder);
      id = await into(accounts)
          .insert(row.copyWith(sortOrder: Value(last + 1)));
    } else {
      id = existing.id;
      await (update(accounts)..where((a) => a.id.equals(id))).write(row);
    }
    if (moveRows && last4 != null) {
      await (update(
        transactions,
      )..where((_) => _movable(last4, existing?.bank, id))).write(
        TransactionsCompanion(
          accountId: Value(id),
          updatedAt: Value(DateTime.now()),
        ),
      );
    }
    return id;
  });

  /// [ids] in their new order.
  Future<void> reorderAccounts(List<int> ids) => transaction(() async {
    for (final (i, id) in ids.indexed) {
      await (update(accounts)..where((a) => a.id.equals(id))).write(
        AccountsCompanion(sortOrder: Value(i)),
      );
    }
  });

  Future<void> setDefaultAccount(int id) =>
      setSetting(_defaultAccountKey, '$id');

  Future<int> countAccountTransactions(int id) =>
      transactions.count(where: (t) => t.accountId.equals(id)).getSingle();

  /// The default account cannot be archived or deleted (SPEC 5.20).
  Future<void> setAccountArchived(int id, bool archived) =>
      transaction(() async {
        if (archived) await _putAway(id);
        await (update(accounts)..where((a) => a.id.equals(id))).write(
          AccountsCompanion(isArchived: Value(archived)),
        );
      });

  /// Only for an account with no transactions; the foreign key refuses others.
  /// Its salary and limits go with it.
  Future<void> deleteAccount(int id) => transaction(() async {
    await _putAway(id);
    await (delete(salary)..where((s) => s.accountId.equals(id))).go();
    await (delete(budgets)..where((b) => b.accountId.equals(id))).go();
    await (delete(accounts)..where((a) => a.id.equals(id))).go();
  });

  /// The tabs go back to the default account if they were showing this one.
  Future<void> _putAway(int id) async {
    if (await defaultAccountId() == id) {
      throw StateError('The default account must stay.');
    }
    await (delete(settings)..where(
          (s) => s.key.equals(_currentAccountKey) & s.value.equals('$id'),
        ))
        .go();
  }

  /// Null means all categories. Kept across launches until cleared (SPEC 5.14).
  Stream<Set<int>?> watchCategoryFilter() =>
      (select(settings)..where((s) => s.key.equals(_categoryFilterKey)))
          .watchSingleOrNull()
          .map((row) => row == null ? null : decodeFilter(row.value));

  Future<void> setCategoryFilter(Set<int>? filter) => filter == null
      ? (delete(settings)..where((s) => s.key.equals(_categoryFilterKey))).go()
      : into(settings).insertOnConflictUpdate(
          SettingsCompanion.insert(
            key: _categoryFilterKey,
            value: encodeFilter(filter),
          ),
        );

  // A filter left holding only a removed category would hide everything.
  Future<void> _dropFromFilter(int id) async {
    final row = await (select(
      settings,
    )..where((s) => s.key.equals(_categoryFilterKey))).getSingleOrNull();
    final filter = row == null ? null : decodeFilter(row.value);
    if (filter == null || !filter.remove(id)) return;
    await setCategoryFilter(filter.isEmpty ? null : filter);
  }
}

const _salaryDayKey = 'salary_day';
const _defaultAccountKey = 'default_account';
const _currentAccountKey = 'current_account';
const _categoryFilterKey = 'category_filter';

final _seedSender = TrackedSendersCompanion.insert(
  label: 'HDFC Bank',
  matchPattern: 'HDFC Bank',
  bank: Bank.hdfc,
);

const _phase1Colors = [
  0xFFE57373,
  0xFF64B5F6,
  0xFF8D6E63,
  0xFFFFB74D,
  0xFFBA68C8,
  0xFF81C784,
  0xFF4DB6AC,
  0xFF90A4AE,
];

const _expenseSeeds = [
  ('Housing', '🏠'),
  ('Food', '🍽️'),
  ('Groceries', '🛒'),
  ('Utilities', '💡'),
  ('Transportation', '🚗'),
  ('Shopping', '🛍️'),
  ('Clothes', '👕'),
  ('Going out', '🍻'),
  ('Entertainment', '🍿'),
  ('Subscriptions', '📅'),
  ('Extras', '🤷'),
  ('Medicines', '💊'),
  ('Investments', '📈'),
];

const _incomeSeeds = [('Salary', '💰'), ('Investments', '📊')];

List<CategoriesCompanion> _seeds(
  List<(String, String)> seeds,
  CategoryType type,
) => [
  for (final (i, (name, emoji)) in seeds.indexed)
    CategoriesCompanion.insert(
      name: name,
      color: categoryColors[i % categoryColors.length],
      emoji: Value(emoji),
      type: Value(type),
      sortOrder: i,
    ),
];
