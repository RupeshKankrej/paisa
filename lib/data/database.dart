import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

import '../core/period.dart';
import '../domain/accounts.dart';
import '../domain/bills.dart';
import '../domain/categories.dart';
import '../domain/fund_prices.dart';
import '../domain/holdings.dart';
import '../domain/models.dart';
import '../domain/parser/parser.dart';

part 'database.g.dart';
part 'sync_records.dart';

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

/// What an account held at a moment (SPEC 5.21). Balances are worked out from
/// these and never stored.
class BalancePoints extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get accountId => integer().references(Accounts, #id)();
  DateTimeColumn get at => dateTime()();
  IntColumn get amountPaise => integer()();
}

/// Something the user saves for, kept in a savings account (SPEC 5.33). What is
/// saved is worked out from its transfers and never stored.
class Goals extends Table {
  IntColumn get id => integer().autoIncrement()();
  @ReferenceName('goalsKept')
  IntColumn get accountId => integer().references(Accounts, #id)();
  @ReferenceName('goalsPaid')
  IntColumn get fromAccountId => integer().references(Accounts, #id)();
  TextColumn get name => text()();
  TextColumn get emoji => text()();
  IntColumn get color => integer()(); // ARGB
  IntColumn get targetPaise => integer()();
  IntColumn get startPaise => integer()(); // saved before its first transfer
  IntColumn get plannedPaise => integer()(); // for each period
  BoolColumn get isArchived => boolean().withDefault(const Constant(false))();
}

/// Money moved between two accounts, apart from transactions so that no
/// spending or income figure can pick it up (SPEC 5.21).
class Transfers extends Table {
  IntColumn get id => integer().autoIncrement()();
  @ReferenceName('transfersOut')
  IntColumn get fromAccount => integer().references(Accounts, #id)();
  @ReferenceName('transfersIn')
  IntColumn get toAccount => integer().references(Accounts, #id)();
  IntColumn get amountPaise => integer()();
  DateTimeColumn get occurredAt => dateTime()();
  TextColumn get note => text().nullable()();

  // The transaction row each side was marked from, as JSON, to put it back.
  TextColumn get fromMessage => text().nullable()();
  TextColumn get toMessage => text().nullable()();

  // The goal it adds to or takes from, kept in one of the two accounts.
  IntColumn get goalId => integer().nullable().references(Goals, #id)();
}

/// A stock or mutual fund (SPEC 5.22). Its units, cost and value are worked out
/// from its trades and prices and never stored.
class Holdings extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get name => text()();
  TextColumn get kind => textEnum<HoldingKind>()();
  TextColumn get code => text().nullable()(); // a fund's at AMFI, or a note
  // The fund's name at AMFI, as picked by the user (SPEC 5.23). While null,
  // [code] is only a note that was typed in, and fetches nothing.
  TextColumn get codeName => text().nullable()();
}

/// A holding's starting units, purchases and sales. Apart from transactions,
/// as transfers are, so that none counts as spending or income.
class Trades extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get holdingId => integer().references(Holdings, #id)();
  TextColumn get type => textEnum<TradeType>()();
  IntColumn get unitsE4 => integer()(); // ten-thousandths of a unit
  IntColumn get amountPaise => integer()();
  DateTimeColumn get occurredAt => dateTime()();
  // The account that paid, or was paid; null when none in Paisa was.
  IntColumn get accountId => integer().nullable().references(Accounts, #id)();
  // The transaction row it was marked from, as JSON, to put it back.
  TextColumn get message => text().nullable()();
}

class HoldingPrices extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get holdingId => integer().references(Holdings, #id)();
  DateTimeColumn get at => dateTime()();
  IntColumn get priceE4 => integer()(); // ten-thousandths of a rupee
  // The fund code it was fetched for; null when it was typed in.
  TextColumn get fetchedCode => text().nullable()();
}

extension FetchedPrice on HoldingPrice {
  bool get isFetched => fetchedCode != null;
}

TransactionRow? _heldRow(String? json) => json == null
    ? null
    : TransactionRow.fromJson({
        'eventAuto': false, // not in one held since before schema 13
        ...jsonDecode(json) as Map<String, dynamic>,
      });

const _heldPaymentKey = 'billPayment';
const _heldSyncIdKey = 'syncId';

BillPayment? _heldPayment(String? json) =>
    switch (json == null ? null : (jsonDecode(json) as Map)[_heldPaymentKey]) {
      final Map<String, dynamic> payment => BillPayment.fromJson(payment),
      _ => null,
    };

/// Null in one held since before schema 16.
String? _heldSyncId(String? json) =>
    json == null ? null : (jsonDecode(json) as Map)[_heldSyncIdKey] as String?;

const _noEvent = TransactionsCompanion(
  eventId: Value(null),
  eventAuto: Value(false),
);

/// The one of [events] that adds expenses by itself on any day from [start] to
/// [end]. No two such overlap.
Event? autoEventIn(
  Iterable<Event> events,
  DateTime start,
  DateTime end, {
  int? except,
}) => events
    .where(
      (e) =>
          e.autoAdd &&
          e.id != except &&
          !dayOnly(e.startsOn).isAfter(dayOnly(end)) &&
          !dayOnly(e.endsOn).isBefore(dayOnly(start)),
    )
    .firstOrNull;

extension EventDays on Event {
  bool runsOn(DateTime at) =>
      !dayOnly(startsOn).isAfter(at) && !dayOnly(at).isAfter(dayOnly(endsOn));
}

extension TradeRow on Trade {
  TransactionRow? get row => _heldRow(message);

  /// What it adds to its account.
  int get effect => type == TradeType.sell ? amountPaise : -amountPaise;

  TradeEntry get entry =>
      (type: type, at: occurredAt, units: unitsE4, paise: amountPaise);
}

/// Thrown with a message fit to show when a change would leave a holding with
/// more units sold than were held.
class HoldingException implements Exception {
  const HoldingException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Everything of a deleted holding, to put it back.
typedef DeletedHolding = ({
  Holding holding,
  List<Trade> trades,
  List<HoldingPrice> prices,
});

extension RowEffect on TransactionRow {
  /// What it adds to its account's balance.
  int get effect => type == TransactionType.credit ? amountPaise : -amountPaise;

  /// Who its bank message says was paid; null for one typed in.
  String? get bankPayee => rawText == null || bank == null
      ? null
      : parseMessage(rawText!, bank!)?.counterparty;
}

extension TransferRows on Transfer {
  /// The rows this transfer was marked from, by side.
  TransactionRow? get fromRow => _heldRow(fromMessage);
  TransactionRow? get toRow => _heldRow(toMessage);

  /// What it adds to [account], which is one of its two.
  int effectOn(int account) =>
      fromAccount == account ? -amountPaise : amountPaise;

  bool touches(int account) => fromAccount == account || toAccount == account;
}

/// What marking a row as a transfer can join it to: a transfer already entered,
/// or the matching row of the other account.
typedef TransferMatch = ({Transfer? transfer, TransactionRow? row});

/// Money that left is a purchase, and money that came in a sale.
TradeType tradeTypeOf(TransactionRow row) =>
    row.type == TransactionType.debit ? TradeType.buy : TradeType.sell;

/// How far apart a transfer's two messages can be, or a trade and its message.
const _transferWindow = Duration(days: 2);

/// Wider, as an entry typed in for a message that was not read is often dated
/// the day it was typed.
const typedWindow = Duration(days: 7);

extension MessageFacts on ParsedMessage {
  /// For the ingest log.
  IngestLogCompanion facts(Bank bank) => IngestLogCompanion(
    refNo: Value(refNo),
    type: Value(type),
    amountPaise: Value(amountPaise),
    paidOn: Value(date),
    accountLast4: Value(accountLast4),
    bank: Value(bank),
  );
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

/// A trip or anything else with dates and a budget (SPEC 5.30). What it spent
/// is worked out from its transactions and never stored.
class Events extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get accountId => integer().references(Accounts, #id)();
  TextColumn get name => text()();
  TextColumn get emoji => text()();
  IntColumn get color => integer()(); // ARGB
  IntColumn get budgetPaise => integer()();
  // Its first and last day, both at midday: abroad that is still the same day.
  DateTimeColumn get startsOn => dateTime()();
  DateTimeColumn get endsOn => dateTime()();
  BoolColumn get autoAdd => boolean().withDefault(const Constant(true))();
  BoolColumn get outsideLimits => boolean().withDefault(const Constant(true))();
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
  IntColumn get eventId => integer().nullable().references(Events, #id)();
  // Whether it joined the event by itself, not by the user's hand.
  BoolColumn get eventAuto => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get updatedAt => dateTime().withDefault(currentDateAndTime)();
}

/// A monthly bill, or a loan when it has instalments (SPEC 5.29).
class Bills extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get accountId => integer().references(Accounts, #id)();
  TextColumn get name => text()();
  TextColumn get emoji => text()();
  IntColumn get categoryId =>
      integer().nullable().references(Categories, #id)();
  IntColumn get amountPaise => integer()(); // an estimate when it varies
  BoolColumn get amountVaries => boolean().withDefault(const Constant(false))();
  IntColumn get dueDay => integer()();
  DateTimeColumn get startsOn => dateTime()();
  IntColumn get instalments => integer().nullable()();
  TextColumn get payee => text().nullable()(); // as its bank messages name it
  BoolColumn get isArchived => boolean().withDefault(const Constant(false))();
}

/// One month of a bill that is settled: paid by a transaction, or skipped when
/// there is none.
class BillPayments extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get billId => integer().references(Bills, #id)();
  TextColumn get dueMonth => text()();
  IntColumn get transactionId =>
      integer().nullable().references(Transactions, #id)();

  @override
  List<Set<Column>> get uniqueKeys => [
    {billId, dueMonth},
    {transactionId},
  ];
}

/// Something the user thinks of buying (SPEC 5.31). In no total anywhere.
@DataClassName('Wish')
class Wishes extends Table {
  IntColumn get id => integer().autoIncrement()();
  IntColumn get accountId => integer().references(Accounts, #id)();
  TextColumn get name => text()();
  TextColumn get emoji => text()();
  IntColumn get pricePaise => integer()(); // 0 until typed, for a shared one
  IntColumn get categoryId =>
      integer().nullable().references(Categories, #id)();
  BoolColumn get isNeed => boolean().withDefault(const Constant(false))();
  TextColumn get state =>
      textEnum<WishState>().withDefault(const Constant('waiting'))();
  // The day Paisa asks again, at midday as an event's days are.
  DateTimeColumn get askOn => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime().withDefault(currentDateAndTime)();
  DateTimeColumn get decidedAt => dateTime().nullable()();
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

  // Null for messages from before schema 11; a failed one is then dated by
  // [ingestedAt].
  DateTimeColumn get receivedAt => dateTime().nullable()();
  TextColumn get source => textEnum<TransactionSource>().nullable()();

  // What the message said, whatever became of its row since: an edited or
  // deleted entry must still be known when its payment arrives again.
  TextColumn get type => textEnum<TransactionType>().nullable()();
  IntColumn get amountPaise => integer().nullable()();
  DateTimeColumn get paidOn => dateTime().nullable()();
  TextColumn get accountLast4 => text().nullable()();
  TextColumn get bank => textEnum<Bank>().nullable()();

  // Another line of this log: the message this one repeats, and the one the
  // user is asked about (SPEC 5.24).
  IntColumn get sameAs => integer().nullable()();
  IntColumn get askAbout => integer().nullable()();
}

/// What sync needs to know of every row of the other tables, kept by triggers
/// (SPEC 5.27). Nothing reads it before Phase 23.
class SyncRecords extends Table {
  // The same on every device. Random, unless two devices can each make the row.
  TextColumn get syncId => text()();
  TextColumn get of => text().named('table_name')();
  // The row's id here, or a setting's key. Null once a deletion is older than
  // Undo reaches.
  TextColumn get rowKey => text().nullable()();
  // In milliseconds since 1970. 0 for what a new database starts with, so that
  // it never wins over a change the user made on another device.
  IntColumn get changedAt => integer()();
  BoolColumn get isDeleted => boolean()();

  @override
  Set<Column> get primaryKey => {syncId};

  @override
  List<Set<Column>> get uniqueKeys => [
    {of, rowKey},
  ];
}

@DriftDatabase(
  tables: [
    TrackedSenders,
    Categories,
    Accounts,
    Budgets,
    Salary,
    Events,
    Transactions,
    BalancePoints,
    Goals,
    Transfers,
    Holdings,
    Trades,
    HoldingPrices,
    Bills,
    BillPayments,
    Wishes,
    IngestLog,
    Settings,
    SyncRecords,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor])
    : super(executor ?? driftDatabase(name: 'paisa'));

  @override
  int get schemaVersion => 16;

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
      await _recordAllRows(0);
      await _createSyncTriggers();
    },
    // All or nothing, the version with it: a failure leaves the old data usable.
    onUpgrade: (m, from, to) => transaction(() async {
      if (from < 6) {
        // First, as later steps read transactions with every current column.
        await m.createTable(accounts);
        await m.addColumn(transactions, transactions.accountId);
      }
      if (from < 13) {
        await m.createTable(events);
        await m.addColumn(transactions, transactions.eventId);
        await m.addColumn(transactions, transactions.eventAuto);
      }
      if (from < 15) {
        await m.createTable(goals);
        // Older ones get this table below with every current column.
        if (from >= 8) await m.addColumn(transfers, transfers.goalId);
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
      if (from < 8) {
        await m.createTable(balancePoints);
        await m.createTable(transfers);
      }
      if (from < 9) {
        await m.createTable(holdings);
        await m.createTable(trades);
        await m.createTable(holdingPrices);
      } else if (from < 10) {
        // Older ones just got these tables with every current column.
        await m.addColumn(holdings, holdings.codeName);
        await m.addColumn(holdingPrices, holdingPrices.fetchedCode);
      }
      if (from < 11) await _rememberPayments(m);
      if (from < 12) {
        await m.createTable(bills);
        await m.createTable(billPayments);
      }
      if (from < 14) await m.createTable(wishes);
      if (from < 16) {
        await m.createTable(syncRecords);
        await _recordAllRows(DateTime.now().millisecondsSinceEpoch);
      }
      await _createSyncTriggers();
      await customStatement('PRAGMA user_version = $to');
    }),
    beforeOpen: (_) async {
      await customStatement('PRAGMA foreign_keys = ON');
      await forgetDeletedNumbers();
    },
  );

  /// SPEC 5.24: the log learns what each message said, read from the text of
  /// the row it made. Only the log changes.
  Future<void> _rememberPayments(Migrator m) async {
    for (final column in <GeneratedColumn>[
      ingestLog.receivedAt,
      ingestLog.source,
      ingestLog.type,
      ingestLog.amountPaise,
      ingestLog.paidOn,
      ingestLog.accountLast4,
      ingestLog.bank,
      ingestLog.sameAs,
      ingestLog.askAbout,
    ]) {
      await m.addColumn(ingestLog, column);
    }
    for (final row in [
      ...await select(transactions).get(),
      ...await heldRows(),
    ]) {
      final (text, bank) = (row.rawText, row.bank);
      if (text == null || bank == null) continue;
      final parsed = parseMessage(text, bank);
      if (parsed == null) continue;
      await (update(ingestLog)..where(
            (l) => l.fingerprint.equals(fingerprintOf(normaliseMessage(text))),
          ))
          .write(parsed.facts(bank).copyWith(source: Value(row.source)));
    }
  }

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
      final parsed = parseMessage(row.rawText!, row.bank!);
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
  /// Returns its id.
  Future<int> addTransaction(TransactionsCompanion row) async =>
      into(transactions).insert(
        row.accountId.present
            ? row
            : row.copyWith(accountId: Value(await defaultAccountId())),
      );

  Future<void> updateTransaction(int id, TransactionsCompanion changes) =>
      transaction(() async {
        await (update(transactions)..where((t) => t.id.equals(id))).write(
          changes.copyWith(updatedAt: Value(DateTime.now())),
        );
        // Income pays no bill.
        if (changes.type.present &&
            changes.type.value == TransactionType.credit) {
          await _dropPayment(id);
        }
      });

  /// Accepts suggested categories, by row id. A row that got one since keeps it.
  Future<void> acceptCategories(Map<int, int> categoryByRow) => transaction(
    () async {
      for (final MapEntry(key: row, value: category) in categoryByRow.entries) {
        await (update(
          transactions,
        )..where((t) => t.id.equals(row) & t.categoryId.isNull())).write(
          TransactionsCompanion(
            categoryId: Value(category),
            updatedAt: Value(DateTime.now()),
          ),
        );
      }
    },
  );

  /// ingest_log is left alone, so a deleted SMS is not imported again. A bill it
  /// paid is unpaid again; that payment is returned, for
  /// [restoreTransaction].
  Future<BillPayment?> deleteTransaction(int id) => transaction(() async {
    final payment = await _dropPayment(id);
    await (delete(transactions)..where((t) => t.id.equals(id))).go();
    return payment;
  });

  Future<void> restoreTransaction(TransactionRow row, [BillPayment? payment]) =>
      transaction(() async {
        await into(transactions).insert(await _inKnownEvent(row));
        if (payment != null) await relinkPayment(payment, row.id);
      });

  Stream<List<Bill>> watchBills() =>
      (select(bills)..orderBy([(b) => OrderingTerm(expression: b.id)])).watch();

  Stream<List<BillPayment>> watchBillPayments() => (select(
    billPayments,
  )..orderBy([(p) => OrderingTerm(expression: p.id)])).watch();

  /// Adds a bill, or changes [existing]. What was paid stays as it was.
  Future<void> saveBill(BillsCompanion row, {Bill? existing}) =>
      existing == null
      ? into(bills).insert(row)
      : (update(bills)..where((b) => b.id.equals(existing.id))).write(row);

  Future<void> setBillArchived(int id, bool archived) =>
      (update(bills)..where((b) => b.id.equals(id))).write(
        BillsCompanion(isArchived: Value(archived)),
      );

  /// Only for a bill that was never paid; the foreign key refuses others.
  Future<void> deleteBill(int id) => transaction(() async {
    await (delete(
      billPayments,
    )..where((p) => p.billId.equals(id) & p.transactionId.isNull())).go();
    await (delete(bills)..where((b) => b.id.equals(id))).go();
  });

  /// Pays a month of a bill with a transaction. Nothing changes when either is
  /// already taken. [byUser] also learns the payee, if none is known.
  Future<void> linkPayment(
    int bill,
    String month,
    int transactionId, {
    required bool byUser,
  }) => transaction(() async {
    await into(billPayments).insert(
      BillPaymentsCompanion.insert(
        billId: bill,
        dueMonth: month,
        transactionId: Value(transactionId),
      ),
      mode: InsertMode.insertOrIgnore,
    );
    if (await paymentBy(transactionId) != null) {
      // Set aside as a bill already, so no trip's budget pays for it too.
      await (update(transactions)..where(
            (t) => t.id.equals(transactionId) & t.eventAuto.equals(true),
          ))
          .write(_noEvent);
    }
    if (byUser) await _learnPayee(transactionId);
  });

  Future<void> skipBill(int bill, String month) => into(billPayments).insert(
    BillPaymentsCompanion.insert(billId: bill, dueMonth: month),
    mode: InsertMode.insertOrIgnore,
  );

  /// Makes the month unpaid and keeps the expense. A payee known only from this
  /// payment is forgotten with it.
  Future<void> unlinkPayment(BillPayment payment) => transaction(() async {
    await (delete(billPayments)..where((p) => p.id.equals(payment.id))).go();
    final party = await _payeeOf(payment.transactionId);
    final bill = await (select(
      bills,
    )..where((b) => b.id.equals(payment.billId))).getSingle();
    if (!samePayee(party, bill.payee)) return;
    for (final other in await (select(
      billPayments,
    )..where((p) => p.billId.equals(bill.id))).get()) {
      if (samePayee(await _payeeOf(other.transactionId), bill.payee)) return;
    }
    await (update(bills)..where((b) => b.id.equals(bill.id))).write(
      const BillsCompanion(payee: Value(null)),
    );
  });

  /// Puts back a payment that went with its transaction, unless the bill is
  /// gone or that month was settled since.
  Future<void> relinkPayment(BillPayment payment, int transactionId) async {
    final bill = await (select(
      bills,
    )..where((b) => b.id.equals(payment.billId))).getSingleOrNull();
    if (bill == null) return;
    await linkPayment(bill.id, payment.dueMonth, transactionId, byUser: false);
  }

  Future<BillPayment?> paymentBy(int transactionId) => (select(
    billPayments,
  )..where((p) => p.transactionId.equals(transactionId))).getSingleOrNull();

  Future<BillPayment?> _dropPayment(int transactionId) async {
    final payment = await paymentBy(transactionId);
    if (payment != null) {
      await (delete(billPayments)..where((p) => p.id.equals(payment.id))).go();
    }
    return payment;
  }

  Future<String?> _payeeOf(int? transactionId) async => transactionId == null
      ? null
      : (await (select(
              transactions,
            )..where((t) => t.id.equals(transactionId))).getSingleOrNull())
            ?.bankPayee;

  Future<void> _learnPayee(int transactionId) async {
    final payment = await paymentBy(transactionId);
    final party = await _payeeOf(transactionId);
    if (payment == null || party == null) return;
    await (update(bills)
          ..where((b) => b.id.equals(payment.billId) & b.payee.isNull()))
        .write(BillsCompanion(payee: Value(party)));
  }

  /// Gives an entry typed in by hand the bank message for it, and keeps what
  /// was typed (SPEC 5.24). A bill it pays learns its payee.
  Future<void> joinMessage(TransactionRow typed, TransactionRow message) =>
      transaction(() async {
        await (update(transactions)..where((t) => t.id.equals(typed.id))).write(
          TransactionsCompanion(
            rawText: Value(message.rawText),
            bank: Value(message.bank),
            accountLast4: Value(message.accountLast4),
            refNo: Value(message.refNo),
            note: (typed.note ?? '').isEmpty
                ? Value(message.note)
                : const Value.absent(),
          ),
        );
        await _learnPayee(typed.id);
      });

  /// By their first day.
  Stream<List<Event>> watchEvents() =>
      (select(events)..orderBy([
            (e) => OrderingTerm(expression: e.startsOn),
            (e) => OrderingTerm(expression: e.id),
          ]))
          .watch();

  /// Adds an event, or changes [existing], and returns its id. It is saved
  /// without adding by itself where another one already does (SPEC 5.30).
  Future<int> saveEvent(EventsCompanion row, {Event? existing}) =>
      transaction(() async {
        final (start, end) = (_midday(row.startsOn), _midday(row.endsOn));
        final taken =
            autoEventIn(
              await select(events).get(),
              start.value,
              end.value,
              except: existing?.id,
            ) !=
            null;
        final saved = row.copyWith(
          startsOn: start,
          endsOn: end,
          autoAdd: taken ? const Value(false) : row.autoAdd,
        );
        if (existing == null) return into(events).insert(saved);
        await (update(
          events,
        )..where((e) => e.id.equals(existing.id))).write(saved);
        return existing.id;
      });

  static Value<DateTime> _midday(Value<DateTime> day) =>
      Value(DateTime(day.value.year, day.value.month, day.value.day, 12));

  /// Keeps its expenses, unmarked. Returns them for [restoreEvent].
  Future<List<TransactionRow>> deleteEvent(int id) => transaction(() async {
    final rows = await (select(
      transactions,
    )..where((t) => t.eventId.equals(id))).get();
    await (update(
      transactions,
    )..where((t) => t.eventId.equals(id))).write(_noEvent);
    await (delete(events)..where((e) => e.id.equals(id))).go();
    return rows;
  });

  /// Its [rows] join it again, unless they are gone or in another one since.
  Future<void> restoreEvent(Event event, List<TransactionRow> rows) =>
      transaction(() async {
        final id = await saveEvent(event.toCompanion(false));
        for (final row in rows) {
          await _setEvent([row.id], id, auto: row.eventAuto);
        }
      });

  /// Marks transactions that are in no event as [event]'s, by the user's hand.
  Future<void> addToEvent(Iterable<int> ids, int event) =>
      _setEvent(ids, event, auto: false);

  Future<void> _setEvent(Iterable<int> ids, int event, {required bool auto}) =>
      (update(
        transactions,
      )..where((t) => t.id.isIn(ids) & t.eventId.isNull())).write(
        TransactionsCompanion(eventId: Value(event), eventAuto: Value(auto)),
      );

  Future<void> takeOutOfEvent(int id) =>
      (update(transactions)..where((t) => t.id.equals(id))).write(_noEvent);

  /// Puts back a row that was just taken out, as it was.
  Future<void> putBackInEvent(TransactionRow row) =>
      _setEvent([row.id], row.eventId!, auto: row.eventAuto);

  /// Once, for a transaction just made: an expense joins the event that adds by
  /// itself on its day, unless it pays a bill (SPEC 5.30). [id] may be held by
  /// a transfer by now, and then nothing happens.
  Future<void> joinEvent(int id) async {
    final row = await (select(
      transactions,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row == null ||
        row.type != TransactionType.debit ||
        await paymentBy(id) != null) {
      return;
    }
    final at = row.occurredAt;
    final event = autoEventIn(await select(events).get(), at, at);
    if (event != null) await _setEvent([id], event.id, auto: true);
  }

  /// [row] without its event if that was deleted meanwhile.
  Future<TransactionRow> _inKnownEvent(TransactionRow row) async {
    final id = row.eventId;
    if (id == null) return row;
    final known = await (select(
      events,
    )..where((e) => e.id.equals(id))).getSingleOrNull();
    return known != null
        ? row
        : row.copyWith(eventId: const Value(null), eventAuto: false);
  }

  /// The newest first.
  Stream<List<Wish>> watchWishes() =>
      (select(wishes)..orderBy([(w) => OrderingTerm.desc(w.id)])).watch();

  /// Adds a wish, or changes [existing].
  Future<void> saveWish(WishesCompanion row, {Wish? existing}) =>
      existing == null
      ? into(wishes).insert(row)
      : (update(wishes)..where((w) => w.id.equals(existing.id))).write(row);

  Future<void> deleteWish(int id) =>
      (delete(wishes)..where((w) => w.id.equals(id))).go();

  Future<void> restoreWish(Wish wish) => into(wishes).insert(wish);

  Stream<List<Transfer>> watchTransfers() => select(transfers).watch();

  /// In the order they were set.
  Stream<List<BalancePoint>> watchBalancePoints() => (select(
    balancePoints,
  )..orderBy([(p) => OrderingTerm(expression: p.id)])).watch();

  /// Says what [account] holds at [at]; earlier points stay in its history.
  Future<void> setBalance(int account, int paise, DateTime at) =>
      into(balancePoints).insert(
        BalancePointsCompanion.insert(
          accountId: account,
          at: at,
          amountPaise: paise,
        ),
      );

  Future<void> deleteBalancePoint(int id) =>
      (delete(balancePoints)..where((p) => p.id.equals(id))).go();

  Future<void> restoreBalancePoint(BalancePoint point) =>
      into(balancePoints).insert(point);

  Future<void> addTransfer(TransfersCompanion row) =>
      into(transfers).insert(row);

  Future<void> updateTransfer(int id, TransfersCompanion changes) =>
      (update(transfers)..where((t) => t.id.equals(id))).write(changes);

  /// From both accounts, with the messages it was marked from.
  Future<void> deleteTransfer(int id) =>
      (delete(transfers)..where((t) => t.id.equals(id))).go();

  /// Without its goal if that was deleted meanwhile.
  Future<void> restoreTransfer(Transfer row) => transaction(() async {
    final known = await (select(
      goals,
    )..where((g) => g.id.equalsNullable(row.goalId))).getSingleOrNull();
    await into(transfers)
        .insert(known == null ? row.copyWith(goalId: const Value(null)) : row);
  });

  /// In the order they were added.
  Stream<List<Goal>> watchGoals() =>
      (select(goals)..orderBy([(g) => OrderingTerm(expression: g.id)])).watch();

  /// Adds a goal, or changes [existing], and returns its id.
  Future<int> saveGoal(GoalsCompanion row, {Goal? existing}) async {
    if (existing == null) return into(goals).insert(row);
    await (update(goals)..where((g) => g.id.equals(existing.id))).write(row);
    return existing.id;
  }

  Future<void> setGoalArchived(int id, bool archived) =>
      (update(goals)..where((g) => g.id.equals(id))).write(
        GoalsCompanion(isArchived: Value(archived)),
      );

  /// Keeps its transfers, unmarked. Returns their ids for [restoreGoal].
  Future<List<int>> deleteGoal(int id) => transaction(() async {
    final marked = await (select(
      transfers,
    )..where((t) => t.goalId.equals(id))).get();
    await (update(transfers)..where((t) => t.goalId.equals(id))).write(
      const TransfersCompanion(goalId: Value(null)),
    );
    await (delete(goals)..where((g) => g.id.equals(id))).go();
    return [for (final t in marked) t.id];
  });

  /// Its transfers [ids] are marked again, unless they are gone, in another goal
  /// or between other accounts since.
  Future<void> restoreGoal(Goal goal, List<int> ids) => transaction(() async {
    await into(goals).insert(goal);
    await (update(transfers)..where(
          (t) =>
              t.id.isIn(ids) &
              t.goalId.isNull() &
              (t.fromAccount.equals(goal.accountId) |
                  t.toAccount.equals(goal.accountId)),
        ))
        .write(TransfersCompanion(goalId: Value(goal.id)));
  });

  /// Every row now held by a transfer or a trade instead of the transactions
  /// table.
  Future<List<TransactionRow>> heldRows() async => [
    for (final t in await select(transfers).get()) ...[?t.fromRow, ?t.toRow],
    for (final t in await select(trades).get()) ?t.row,
  ];

  // Refs settle it when both messages have one.
  static bool _canPair(TransactionRow a, TransactionRow b) =>
      a.refNo == null || b.refNo == null || a.refNo == b.refNo;

  static Duration _gap(DateTime a, DateTime b) => a.difference(b).abs();

  /// The nearest transfer [row] could be a missing side of.
  Future<Transfer?> _openTransfer(
    TransactionRow row, {
    int? other,
    bool marked = false,
  }) async {
    final debit = row.type == TransactionType.debit;
    final found =
        await (select(transfers)..where(
              (t) =>
                  t.amountPaise.equals(row.amountPaise) &
                  (debit ? t.fromAccount : t.toAccount).equalsNullable(
                    row.accountId,
                  ) &
                  (debit ? t.fromMessage : t.toMessage).isNull(),
            ))
            .get();
    final open = [
      for (final t in found)
        if (_gap(t.occurredAt, row.occurredAt) <= _transferWindow &&
            (other == null || other == (debit ? t.toAccount : t.fromAccount)))
          if ((debit ? t.toRow : t.fromRow) case final held
              when held == null ? !marked : _canPair(held, row))
            t,
    ];
    open.sort(
      (a, b) => _gap(
        a.occurredAt,
        row.occurredAt,
      ).compareTo(_gap(b.occurredAt, row.occurredAt)),
    );
    return open.firstOrNull;
  }

  /// What [row] would be joined to as a transfer with account [other].
  Future<TransferMatch?> transferMatch(TransactionRow row, int other) async {
    final transfer = await _openTransfer(row, other: other);
    if (transfer != null) return (transfer: transfer, row: null);
    final found =
        await (select(transactions)..where(
              (t) =>
                  t.accountId.equals(other) &
                  t.type.equalsValue(row.type).not() &
                  t.amountPaise.equals(row.amountPaise) &
                  t.occurredAt.isBetweenValues(
                    row.occurredAt.subtract(_transferWindow),
                    row.occurredAt.add(_transferWindow),
                  ),
            ))
            .get();
    // The same ref first, then a bank message, then the nearest in time.
    int rank(TransactionRow r) => r.refNo != null && r.refNo == row.refNo
        ? 0
        : r.source != TransactionSource.manual
        ? 1
        : 2;
    final rows = found.where((r) => _canPair(r, row)).toList()
      ..sort((a, b) {
        final byRank = rank(a).compareTo(rank(b));
        return byRank != 0
            ? byRank
            : _gap(
                a.occurredAt,
                row.occurredAt,
              ).compareTo(_gap(b.occurredAt, row.occurredAt));
      });
    return rows.isEmpty ? null : (transfer: null, row: rows.first);
  }

  /// Turns [row] into a transfer with account [other], together with [match].
  /// The rows leave the transactions and [unmarkTransfer] brings them back.
  Future<void> markAsTransfer(
    TransactionRow row,
    int other, [
    TransferMatch? match,
  ]) => transaction(() async {
    final debit = row.type == TransactionType.debit;
    final own = row.accountId!;
    // Dated when the money left, which decides whose month it is.
    final first = debit ? row : match?.row ?? row;
    final id =
        match?.transfer?.id ??
        await into(transfers).insert(
          TransfersCompanion.insert(
            fromAccount: debit ? own : other,
            toAccount: debit ? other : own,
            amountPaise: row.amountPaise,
            occurredAt: first.occurredAt,
            note: Value(row.counterparty),
          ),
        );
    await _holdRow(id, row);
    if (match?.row case final matched?) await _holdRow(id, matched);
  });

  /// Deletes [row] and returns it as a transfer or trade holds it, with the bill
  /// it paid and its permanent id, for [_putBack].
  Future<String> _takeOut(TransactionRow row) async {
    final payment = await deleteTransaction(row.id);
    return jsonEncode({
      ...row.toJson(),
      if (payment != null) _heldPaymentKey: payment.toJson(),
      _heldSyncIdKey: await _syncIdOf('transactions', row.id),
    });
  }

  Future<void> _holdRow(int transfer, TransactionRow row) async {
    final json = Value(await _takeOut(row));
    await updateTransfer(
      transfer,
      row.type == TransactionType.debit
          ? TransfersCompanion(fromMessage: json)
          : TransfersCompanion(toMessage: json),
    );
  }

  /// A new message can be the other side of a transfer already marked from the
  /// first one. Left as a row it would count that money twice.
  Future<void> joinMarkedTransfer(TransactionRow row) async {
    final transfer = await _openTransfer(row, marked: true);
    if (transfer != null) await _holdRow(transfer.id, row);
  }

  /// Puts back the rows [transfer] was marked from, each in the account that
  /// side has now, and removes the transfer.
  Future<void> unmarkTransfer(Transfer transfer) => transaction(() async {
    await deleteTransfer(transfer.id);
    await _putBack(transfer.fromMessage, transfer.fromAccount);
    await _putBack(transfer.toMessage, transfer.toAccount);
  });

  Future<void> _putBack(String? json, int account) async {
    final held = _heldRow(json);
    if (held == null) return;
    final row = await _inKnownEvent(held);
    final known = {for (final c in await select(categories).get()) c.id};
    final id = await into(transactions).insert(
      row
          .toCompanion(false)
          .copyWith(
            // Its old id may belong to another row after a restore.
            id: const Value.absent(),
            accountId: Value(account),
            categoryId: known.contains(row.categoryId)
                ? null
                : const Value(null),
          ),
    );
    if (_heldSyncId(json) case final syncId?) {
      await _takeBackSyncId('transactions', id, syncId);
    }
    if (_heldPayment(json) case final payment?) {
      await relinkPayment(payment, id);
    }
  }

  /// In the order they were added.
  Stream<List<Holding>> watchHoldings() => (select(
    holdings,
  )..orderBy([(h) => OrderingTerm(expression: h.id)])).watch();

  Stream<List<Trade>> watchTrades() => (select(
    trades,
  )..orderBy([(t) => OrderingTerm(expression: t.id)])).watch();

  /// The newest first.
  Stream<List<HoldingPrice>> watchHoldingPrices() =>
      (select(holdingPrices)..orderBy([
            (p) => OrderingTerm.desc(p.at),
            (p) => OrderingTerm.desc(p.id),
          ]))
          .watch();

  /// Adds a holding with what is held now, if anything, and today's price if it
  /// is known.
  Future<int> addHolding({
    required String name,
    required HoldingKind kind,
    required String? code,
    int units = 0,
    int invested = 0,
    int? price,
  }) => transaction(() async {
    final id = await into(holdings).insert(
      HoldingsCompanion.insert(
        name: name.trim(),
        kind: kind,
        code: Value(code),
      ),
    );
    final now = DateTime.now();
    if (units > 0) {
      await saveTrade(
        TradesCompanion.insert(
          holdingId: id,
          type: TradeType.opening,
          unitsE4: units,
          amountPaise: invested,
          occurredAt: now,
        ),
      );
    }
    if (price != null) await savePrice(id, price, now);
    return id;
  });

  Future<void> updateHolding(
    int id, {
    required String name,
    required HoldingKind kind,
    required String? code,
  }) => (update(holdings)..where((h) => h.id.equals(id))).write(
    HoldingsCompanion(
      name: Value(name.trim()),
      kind: Value(kind),
      code: Value(code),
      // Only a fund can be linked.
      codeName: kind == HoldingKind.fund
          ? const Value.absent()
          : const Value(null),
    ),
  );

  /// Links a fund to [nav], or clears its link. Prices fetched for another fund
  /// go, as they were never this one's; clearing keeps the prices.
  Future<void> linkHolding(int id, FundNav? nav) => transaction(() async {
    await (update(holdings)..where((h) => h.id.equals(id))).write(
      HoldingsCompanion(code: Value(nav?.code), codeName: Value(nav?.name)),
    );
    if (nav == null) return;
    await (delete(holdingPrices)..where(
          (p) => p.holdingId.equals(id) & p.fetchedCode.equals(nav.code).not(),
        ))
        .go();
  });

  Future<List<Holding>> linkedHoldings() =>
      (select(holdings)..where((h) => h.codeName.isNotNull())).get();

  /// Gives every linked fund its price from [funds], by the rule in [stepFor].
  /// Returns the ids of those it had no usable price for.
  Future<Set<int>> applyFundPrices(Map<String, FundNav> funds, DateTime now) =>
      transaction(() async {
        final skipped = <int>{};
        for (final h in await linkedHoldings()) {
          final nav = funds[h.code];
          final known = await (select(
            holdingPrices,
          )..where((p) => p.holdingId.equals(h.id))).get();
          final step = nav == null
              ? PriceStep.refuse
              : stepFor(nav, [
                  for (final p in known)
                    (priceE4: p.priceE4, at: p.at, fetched: p.isFetched),
                ], now);
          if (step == PriceStep.refuse) skipped.add(h.id);
          if (nav == null || step != PriceStep.store) continue;
          for (final p in known) {
            // The source corrected the day's price.
            if (p.isFetched && dayOnly(p.at) == nav.on) await deletePrice(p.id);
          }
          await into(holdingPrices).insert(
            HoldingPricesCompanion.insert(
              holdingId: h.id,
              // Midday keeps it on its day in any time zone.
              at: nav.on.copyWith(hour: 12),
              priceE4: nav.priceE4,
              fetchedCode: Value(nav.code),
            ),
          );
        }
        return skipped;
      });

  /// With its trades, which also leaves the accounts that paid for them, and
  /// its prices.
  Future<DeletedHolding> deleteHolding(int id) => transaction(() async {
    final gone = (
      holding: await (select(
        holdings,
      )..where((h) => h.id.equals(id))).getSingle(),
      trades: await (select(
        trades,
      )..where((t) => t.holdingId.equals(id))).get(),
      prices: await (select(
        holdingPrices,
      )..where((p) => p.holdingId.equals(id))).get(),
    );
    await (delete(trades)..where((t) => t.holdingId.equals(id))).go();
    await (delete(holdingPrices)..where((p) => p.holdingId.equals(id))).go();
    await (delete(holdings)..where((h) => h.id.equals(id))).go();
    return gone;
  });

  Future<void> restoreHolding(DeletedHolding gone) => transaction(() async {
    await into(holdings).insert(gone.holding);
    await batch((b) {
      b.insertAll(trades, gone.trades);
      b.insertAll(holdingPrices, gone.prices);
    });
  });

  /// Runs [change], and takes it back with a [HoldingException] when it leaves
  /// the holding's entries impossible.
  Future<void> _keepingUnits(int holding, Future<void> Function() change) =>
      transaction(() async {
        await change();
        final all =
            await (select(trades)
                  ..where((t) => t.holdingId.equals(holding))
                  ..orderBy([(t) => OrderingTerm(expression: t.id)]))
                .get();
        final problem = Position(all.map((t) => t.entry)).problem;
        if (problem != null) throw HoldingException(problem);
      });

  /// Adds a trade, or changes [existing].
  Future<void> saveTrade(TradesCompanion row, {Trade? existing}) =>
      _keepingUnits(
        existing?.holdingId ?? row.holdingId.value,
        () => existing == null
            ? into(trades).insert(row)
            : (update(
                trades,
              )..where((t) => t.id.equals(existing.id))).write(row),
      );

  /// With the message it was marked from.
  Future<void> deleteTrade(Trade trade) => _keepingUnits(
    trade.holdingId,
    () => (delete(trades)..where((t) => t.id.equals(trade.id))).go(),
  );

  Future<void> restoreTrade(Trade trade) =>
      _keepingUnits(trade.holdingId, () => into(trades).insert(trade));

  /// Adds a price typed in, or changes [existing], which makes it typed in.
  Future<void> savePrice(
    int holding,
    int price,
    DateTime at, {
    HoldingPrice? existing,
  }) {
    final row = HoldingPricesCompanion(
      holdingId: Value(holding),
      at: Value(at),
      priceE4: Value(price),
      fetchedCode: const Value(null),
    );
    return existing == null
        ? into(holdingPrices).insert(row)
        : (update(
            holdingPrices,
          )..where((p) => p.id.equals(existing.id))).write(row);
  }

  Future<void> deletePrice(int id) =>
      (delete(holdingPrices)..where((p) => p.id.equals(id))).go();

  Future<void> restorePrice(HoldingPrice price) =>
      into(holdingPrices).insert(price);

  /// What the user typed in by hand for the payment in [row], a message not yet
  /// added: a [TransactionRow], [Transfer] or [Trade], or null (SPEC 5.24).
  Future<Object?> typedMatch(TransactionRow row) async {
    // It joins this one by itself once it is added.
    if (await _openTransfer(row, marked: true) != null) return null;
    final rows =
        (await (select(transactions)..where(
                  (t) =>
                      t.source.equalsValue(TransactionSource.manual) &
                      t.rawText.isNull() &
                      t.type.equalsValue(row.type) &
                      t.amountPaise.equals(row.amountPaise) &
                      t.accountId.equalsNullable(row.accountId),
                ))
                .get())
            .where((t) => _gap(t.occurredAt, row.occurredAt) <= typedWindow)
            .toList()
          ..sort(
            (a, b) => _gap(
              a.occurredAt,
              row.occurredAt,
            ).compareTo(_gap(b.occurredAt, row.occurredAt)),
          );
    return rows.firstOrNull ??
        await _openTransfer(row) ??
        await tradeMatch(row);
  }

  /// The purchase or sale typed in by hand that [row] is the message for: the
  /// same amount and account, or none named, within two days. Of any holding
  /// when none is given.
  Future<Trade?> tradeMatch(TransactionRow row, [int? holding]) async {
    final found =
        await (select(trades)..where(
              (t) =>
                  (holding == null
                      ? const Constant(true)
                      : t.holdingId.equals(holding)) &
                  t.type.equalsValue(tradeTypeOf(row)) &
                  t.amountPaise.equals(row.amountPaise) &
                  t.message.isNull() &
                  (t.accountId.isNull() |
                      t.accountId.equalsNullable(row.accountId)),
            ))
            .get();
    final near = [
      for (final t in found)
        if (_gap(t.occurredAt, row.occurredAt) <= _transferWindow) t,
    ];
    near.sort(
      (a, b) => _gap(
        a.occurredAt,
        row.occurredAt,
      ).compareTo(_gap(b.occurredAt, row.occurredAt)),
    );
    return near.firstOrNull;
  }

  /// Turns [row] into a purchase of [holding], or a sale for money that came
  /// in. It joins [match] when given, which already has its units. The row
  /// leaves the transactions and [unmarkTrade] brings it back.
  Future<void> markAsTrade(
    TransactionRow row,
    int holding, {
    int units = 0,
    Trade? match,
  }) => transaction(() async {
    final message = Value(await _takeOut(row));
    await saveTrade(
      match != null
          ? TradesCompanion(accountId: Value(row.accountId), message: message)
          : TradesCompanion.insert(
              holdingId: holding,
              type: tradeTypeOf(row),
              unitsE4: units,
              amountPaise: row.amountPaise,
              occurredAt: row.occurredAt,
              accountId: Value(row.accountId),
              message: message,
            ),
      existing: match,
    );
  });

  /// Puts back the row [trade] was marked from and removes the trade.
  Future<void> unmarkTrade(Trade trade) => transaction(() async {
    await deleteTrade(trade);
    await _putBack(trade.message, trade.accountId!);
  });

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

  Future<String?> setting(String key) async => (await (select(
    settings,
  )..where((s) => s.key.equals(key))).getSingleOrNull())?.value;

  /// A null [value] removes the row.
  Future<void> setSetting(String key, String? value) {
    assert(
      syncedSettings.contains(key) || deviceSettings.contains(key),
      'Say in sync_records.dart whether $key syncs.',
    );
    return value == null
        ? (delete(settings)..where((s) => s.key.equals(key))).go()
        : into(settings).insertOnConflictUpdate(
            SettingsCompanion.insert(key: key, value: value),
          );
  }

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
    await (update(bills)..where((b) => b.categoryId.equals(id))).write(
      const BillsCompanion(categoryId: Value(null)),
    );
    await (update(wishes)..where((w) => w.categoryId.equals(id))).write(
      const WishesCompanion(categoryId: Value(null)),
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
  /// rows that carry its last 4 digits. [balance] is what it holds now.
  Future<int> saveAccount({
    Account? existing,
    required String name,
    required AccountKind kind,
    required String emoji,
    required int color,
    required String? last4,
    bool moveRows = false,
    int? balance,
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
    if (balance != null) await setBalance(id, balance, DateTime.now());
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

  /// Transactions, transfers, purchases and sales of investments, bills,
  /// events, wishes and goals.
  Future<int> countAccountEntries(int id) async =>
      await transactions
          .count(where: (t) => t.accountId.equals(id))
          .getSingle() +
      await transfers
          .count(
            where: (t) => t.fromAccount.equals(id) | t.toAccount.equals(id),
          )
          .getSingle() +
      await trades.count(where: (t) => t.accountId.equals(id)).getSingle() +
      await bills.count(where: (b) => b.accountId.equals(id)).getSingle() +
      await events.count(where: (e) => e.accountId.equals(id)).getSingle() +
      await wishes.count(where: (w) => w.accountId.equals(id)).getSingle() +
      await goals
          .count(
            where: (g) => g.accountId.equals(id) | g.fromAccountId.equals(id),
          )
          .getSingle();

  /// The default account cannot be archived or deleted (SPEC 5.20).
  Future<void> setAccountArchived(int id, bool archived) =>
      transaction(() async {
        if (archived) await _putAway(id);
        await (update(accounts)..where((a) => a.id.equals(id))).write(
          AccountsCompanion(isArchived: Value(archived)),
        );
      });

  /// Only for an account with no transactions, transfers, trades, bills, events,
  /// wishes or goals; the foreign keys refuse others. Its salary, limits and balance
  /// points go with it.
  Future<void> deleteAccount(int id) => transaction(() async {
    await _putAway(id);
    await (delete(salary)..where((s) => s.accountId.equals(id))).go();
    await (delete(budgets)..where((b) => b.accountId.equals(id))).go();
    await (delete(balancePoints)..where((p) => p.accountId.equals(id))).go();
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
