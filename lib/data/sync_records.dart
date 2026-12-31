part of 'database.dart';

/// Settings that hold a choice of the user's, and so sync (SPEC 5.27). The ids
/// in them are this database's own.
const syncedSettings = {
  _salaryDayKey,
  _defaultAccountKey,
  'sleep_from_paise',
  'hidden_insights',
  'invest_monthly_paise',
};

/// Settings of one device: what it shows, what it has read or fetched, and
/// whether it may go online for prices.
const deviceSettings = {
  _currentAccountKey,
  _categoryFilterKey,
  'appearance',
  'income_left_percent',
  'auto_prices',
  'prices_tried',
  'prices_updated',
  'seen_period',
  'last_received_at',
  'formats_read',
  'bill_questions',
};

const _columns = '(sync_id, table_name, row_key, changed_at, is_deleted)';
const _randomId = 'lower(hex(randomblob(16)))';
const _nowMs = "CAST(unixepoch('subsec') * 1000 AS INTEGER)";

/// Keeps [SyncRecords] in step with every other table. Triggers do it, so that
/// no write, whichever way it is made, can go unrecorded.
extension SyncRecording on AppDatabase {
  Iterable<TableInfo> get syncedTables =>
      allTables.where((t) => t.actualTableName != 'sync_records');

  static String _keyOf(String table, String row) =>
      table == 'settings' ? '$row.key' : 'CAST($row.id AS TEXT)';

  static String _syncs(String table, String row) => table == 'settings'
      ? '$row.key IN (${syncedSettings.map((k) => "'$k'").join(', ')})'
      : '1';

  /// The id of a row that two devices can each make for the same thing, worked
  /// out from what it is. Null for the others, whose ids are random.
  static String? _sameIdOf(String table, String row) {
    String idOf(String parent, String column) =>
        "(SELECT sync_id FROM sync_records WHERE table_name = '$parent' "
        'AND row_key = CAST($row.$column AS TEXT))';
    final category = idOf('categories', 'category_id');
    final account = idOf('accounts', 'account_id');
    final month = "COALESCE($row.month, '')";
    final parts = switch (table) {
      'settings' => '$row.key',
      'ingest_log' => '$row.fingerprint',
      'budgets' => "$account || '/' || $category || '/' || $month",
      'salary' => "$account || '/' || $month",
      'bill_payments' => "${idOf('bills', 'bill_id')} || '/' || $row.due_month",
      // Null for a typed one, which has no code.
      'holding_prices' =>
        "${idOf('holdings', 'holding_id')} || '/' || $row.fetched_code || '/' "
            "|| date($row.at, 'unixepoch', 'localtime')",
      _ => null,
    };
    return parts == null ? null : "'$table/' || $parts";
  }

  /// Made again after every upgrade, as they name each column.
  Future<void> _createSyncTriggers() async {
    for (final t in syncedTables) {
      final table = t.actualTableName;
      final same = _sameIdOf(table, 'NEW');
      final changed = t.$columns
          .map((c) => 'OLD."${c.name}" IS NOT NEW."${c.name}"')
          .join(' OR ');
      for (final (event, only, body) in [
        (
          'INSERT',
          _syncs(table, 'NEW'),
          // A row that comes back, by Undo or as the same thing made again,
          // takes its record back from the deletion.
          '''
          INSERT INTO sync_records $_columns
          VALUES (
            COALESCE(
              (SELECT sync_id FROM sync_records
                WHERE table_name = '$table' AND row_key = ${_keyOf(table, 'NEW')}),
              ${same == null ? '' : '''
              (SELECT same FROM (SELECT $same AS same) WHERE NOT EXISTS (
                SELECT 1 FROM sync_records
                  WHERE sync_id = same AND NOT is_deleted)),'''}
              $_randomId),
            '$table', ${_keyOf(table, 'NEW')}, $_nowMs, 0)
          ON CONFLICT (sync_id) DO UPDATE SET
            row_key = excluded.row_key,
            changed_at = MAX(changed_at + 1, excluded.changed_at),
            is_deleted = 0;''',
        ),
        (
          'UPDATE',
          '${_syncs(table, 'NEW')} AND ($changed)',
          _recordChange(table, 0),
        ),
        ('DELETE', _syncs(table, 'OLD'), _recordChange(table, 1)),
      ]) {
        final name = 'sync_${table}_${event.toLowerCase()}';
        await customStatement('DROP TRIGGER IF EXISTS $name');
        await customStatement(
          'CREATE TRIGGER $name AFTER $event ON "$table" WHEN $only '
          'BEGIN $body END',
        );
      }
    }
  }

  // Always later than the change before it, also when the clock was put back.
  static String _recordChange(String table, int deleted) =>
      '''
      UPDATE sync_records SET
        changed_at = MAX(changed_at + 1, $_nowMs), is_deleted = $deleted
      WHERE table_name = '$table' AND row_key = ${_keyOf(table, 'OLD')};''';

  /// Gives every row there is an id, changed at [at].
  Future<void> _recordAllRows(int at) async {
    final builtIn = {
      for (final MapEntry(key: id, value: name)
          in (await _builtInCategories()).entries)
        ('categories', id): 'categories/$name',
      // Every database starts with these two, and ids are never used again.
      ('accounts', 1): 'accounts/first',
      ('tracked_senders', 1): 'tracked_senders/hdfc',
    };
    // Parents first, as some ids are made from theirs.
    for (final t in syncedTables) {
      final table = t.actualTableName;
      for (final MapEntry(key: (of, id), value: syncId) in builtIn.entries) {
        if (of != table) continue;
        await customStatement(
          'INSERT INTO sync_records $_columns '
          "SELECT ?, '$table', CAST(id AS TEXT), ?, 0 FROM $table WHERE id = ?",
          [syncId, at, id],
        );
      }
      // The random ones last, also for a row whose own id is taken.
      for (final id in [?_sameIdOf(table, 'r'), _randomId]) {
        await customStatement(
          'INSERT OR IGNORE INTO sync_records $_columns '
          "SELECT $id, '$table', ${_keyOf(table, 'r')}, ?, 0 "
          'FROM "$table" r WHERE ${_syncs(table, 'r')} ORDER BY r.rowid',
          [at],
        );
      }
    }
  }

  /// The categories Paisa came with, by id, whatever they are called now, each
  /// as its type and first name. Told by their ids, which follow the order of
  /// the seeds. When in doubt a category counts as the user's own: joining two
  /// that differ would be worse than having one twice.
  Future<Map<int, String>> _builtInCategories() async {
    final all = await (select(
      categories,
    )..orderBy([(c) => OrderingTerm(expression: c.id)])).get();
    bool isAs(Category c, (String, String) seed) =>
        c.name == seed.$1 || c.emoji == seed.$2;
    int alike(List<(String, String)> seeds) => [
      for (final c in all)
        if (c.id <= seeds.length && isAs(c, seeds[c.id - 1])) c,
    ].length;
    final income = [
      for (final c in all)
        if (c.type == CategoryType.income) c,
    ];
    final incomeIds = {for (final c in income) c.id};

    final (now, phase1) = (alike(_expenseSeeds), alike(_phase1Seeds));
    final isPhase1 =
        phase1 > now || phase1 == now && !incomeIds.containsAll({14, 15});
    final expense = isPhase1 ? _phase1Seeds : _expenseSeeds;

    // Older databases got the two for income after what the user had added.
    int? firstIncome = expense.length + 1;
    if (isPhase1) {
      firstIncome = null;
      for (final c in income) {
        final i = _incomeSeeds.indexWhere((seed) => isAs(c, seed));
        if (i < 0) continue;
        firstIncome = c.id - i;
        break;
      }
      final first = income.firstOrNull?.id;
      if (firstIncome == null && incomeIds.contains((first ?? 0) + 1)) {
        firstIncome = first;
      }
    }
    return {
      for (final c in all)
        if (c.type == CategoryType.expense && c.id <= expense.length)
          c.id: 'expense/${expense[c.id - 1].$1}'
        else if (c.type == CategoryType.income && firstIncome != null)
          if (c.id - firstIncome case final i && (0 || 1))
            c.id: 'income/${_incomeSeeds[i].$1}',
    };
  }

  /// Lets no row made from now on take back a deletion by its number alone.
  /// Undo is over by then, and the numbers can start again lower.
  Future<void> forgetDeletedNumbers() => customStatement(
    'UPDATE sync_records SET row_key = NULL '
    'WHERE is_deleted AND row_key IS NOT NULL',
  );

  Future<String?> _syncIdOf(String table, int id) async =>
      (await (select(syncRecords)
                ..where((r) => r.of.equals(table) & r.rowKey.equals('$id')))
              .getSingleOrNull())
          ?.syncId;

  /// Gives a row just added the id it had before it was deleted.
  Future<void> _takeBackSyncId(String table, int id, String syncId) async {
    final before = await (select(
      syncRecords,
    )..where((r) => r.syncId.equals(syncId))).getSingleOrNull();
    if (before != null && !before.isDeleted) return;
    await (delete(syncRecords)..where((r) => r.syncId.equals(syncId))).go();
    await customStatement(
      'UPDATE sync_records SET sync_id = ?, changed_at = MAX(changed_at, ?) '
      'WHERE table_name = ? AND row_key = ?',
      [syncId, (before?.changedAt ?? 0) + 1, table, '$id'],
    );
  }
}

/// What Phase 1 started with, with the emojis schema 4 gave them.
const _phase1Seeds = [
  ('Food', '🍽️'),
  ('Travel', '🚗'),
  ('Rent', '🏠'),
  ('Bills', '🧾'),
  ('Shopping', '🛍️'),
  ('Health', '🩺'),
  ('Entertainment', '🎬'),
  ('Other', '📦'),
];
