import 'dart:convert';

import 'package:drift/drift.dart';

import '../../core/month_key.dart';
import '../../data/database.dart';
import '../../domain/buy_check.dart';
import '../../domain/models.dart';
import '../../domain/parser/parser.dart';
import '../../domain/same_payment.dart';
import '../bills/bill_matching.dart';

const _lastReceivedAtKey = 'last_received_at';
const _formatsKey = 'formats_read';

/// Runs the SPEC 5.1 pipeline on the contents of inbox.jsonl. Each line commits
/// on its own, so re-running after a failure is safe: fingerprints skip the
/// lines already done.
Future<void> ingestInbox(AppDatabase db, String jsonl) async {
  for (final line in const LineSplitter().convert(jsonl)) {
    if (line.trim().isEmpty) continue;
    await db.transaction(() => _ingestLine(db, line));
  }
}

({String text, DateTime receivedAt, TransactionSource source})? _decode(
  String line,
) {
  final Object? json;
  try {
    json = jsonDecode(line);
  } on FormatException {
    return null;
  }
  if (json case {'text': String text, 'received_at': String receivedAt}) {
    final parsed = DateTime.tryParse(receivedAt);
    // A shared product (SPEC 5.31) is no message, whatever its text says.
    if (parsed != null && json['source'] != 'wish') {
      return (
        text: text,
        receivedAt: parsed,
        source: switch (json['source']) {
          'share' => TransactionSource.share,
          'email' => TransactionSource.email,
          _ => TransactionSource.sms,
        },
      );
    }
  }
  return null;
}

Future<void> _ingestLine(AppDatabase db, String line) async {
  final decoded = _decode(line);
  final raw = decoded?.text ?? line;
  final fingerprint = fingerprintOf(normaliseMessage(raw));

  Future<IngestLogRow> log(IngestStatus status, {String? rawText}) => db
      .into(db.ingestLog)
      .insertReturning(
        IngestLogCompanion.insert(
          fingerprint: fingerprint,
          ingestedAt: DateTime.now(),
          status: status,
          rawText: Value(rawText),
          receivedAt: Value(decoded?.receivedAt),
          source: Value(decoded?.source),
        ),
      );

  final seen = await db.ingestLog
      .count(where: (l) => l.fingerprint.equals(fingerprint))
      .getSingle();
  if (seen > 0) return;

  // The fingerprint only guards against re-reading this line after a crash: its
  // received_at has milliseconds, so two equal quick adds are both kept.
  if (_decodeQuickAdd(line) case final add?) {
    await _insertQuickAdd(db, add);
    await log(IngestStatus.parsed);
    return;
  }

  if (_decodeWish(line) case final wish?) {
    await _insertWish(db, wish);
    // Not parsed, which Settings counts as messages imported.
    await log(IngestStatus.ignored);
    return;
  }

  if (_decodeBillPaid(line) case final paid?) {
    final added = await payTickedBill(db, paid.bill, paid.month, paid.at);
    await log(added ? IngestStatus.parsed : IngestStatus.ignored);
    return;
  }

  if (decoded == null) {
    await log(IngestStatus.failed, rawText: line);
    return;
  }

  final last = DateTime.tryParse(await db.setting(_lastReceivedAtKey) ?? '');
  // Raw text is kept so a line dropped by a device clock change can be recovered.
  // Two automations at once can write their lines a moment out of order.
  if (last != null &&
      decoded.receivedAt.isBefore(last.subtract(const Duration(minutes: 1)))) {
    await log(IngestStatus.ignored, rawText: raw);
    return;
  }
  if (last == null || decoded.receivedAt.isAfter(last)) {
    await db.setSetting(
      _lastReceivedAtKey,
      decoded.receivedAt.toUtc().toIso8601String(),
    );
  }

  await _read(db, await log(IngestStatus.failed, rawText: raw));
}

/// Reads a logged message and adds its entry. One that cannot be read is left
/// as it is, failed, with its text.
///
/// [waited] is for one from Unparsed: the user may have typed its payment in
/// since, and is then asked before anything is added. [separate] is their answer
/// that it is another payment, and [join] the entry they say it is.
Future<void> _read(
  AppDatabase db,
  IngestLogRow message, {
  bool waited = false,
  bool separate = false,
  Object? join,
}) async {
  Future<void> log(IngestLogCompanion changes) => _write(db, message, changes);

  final read = await _parse(db, message);
  if (read == null) {
    // The email automation is set to the bank's own address, so an email that
    // does not name a tracked sender is still worth keeping.
    if (!waited &&
        message.source != TransactionSource.email &&
        await _matchBank(db, message.rawText!) == null) {
      await log(
        const IngestLogCompanion(
          status: Value(IngestStatus.ignored),
          rawText: Value(null),
        ),
      );
    }
    return;
  }
  final (:parsed, :row) = read;
  final facts = parsed.facts(row.bank!).copyWith(source: Value(row.source));

  final (:known, :ask) = await _match(db, message, row, parsed.date);
  if (known != null) {
    return log(
      facts.copyWith(
        status: const Value(IngestStatus.ignored),
        sameAs: Value(known.id),
        // Of an entry deleted before schema 11 only the ref is known, so the
        // text stays in case it was another payment.
        rawText: known.amountPaise == null ? null : const Value(null),
      ),
    );
  }

  if (waited && !separate && join == null && await db.typedMatch(row) != null) {
    return;
  }

  final twin = ask == null ? null : await _entryOf(db, ask);
  if (ask != null && twin == null && !separate && join == null) {
    // It may be one the user deleted, so it is not added before they say.
    return log(IngestLogCompanion(askAbout: Value(ask.id)));
  }

  if (join is TransactionRow) {
    await db.joinMessage(join, row);
  } else {
    final added = await db
        .into(db.transactions)
        .insertReturning(
          row
              .toCompanion(false)
              .copyWith(
                id: const Value.absent(),
                createdAt: const Value.absent(),
                updatedAt: const Value.absent(),
              ),
        );
    switch (join) {
      case final Transfer t:
        final other = t.fromAccount == added.accountId
            ? t.toAccount
            : t.fromAccount;
        await db.markAsTransfer(added, other, (transfer: t, row: null));
      case final Trade t:
        await db.markAsTrade(added, t.holdingId, match: t);
      default:
        await db.joinMarkedTransfer(added);
        // While it may be another entry's payment, that comes first.
        if (twin == null) await offerToBills(db, added.id);
        await db.joinEvent(added.id);
    }
  }
  await log(
    facts.copyWith(
      status: const Value(IngestStatus.parsed),
      rawText: const Value(null),
      askAbout: Value(twin == null ? null : ask?.id),
    ),
  );
}

/// What [message] says and the row it would make, or null if it cannot be read.
Future<({ParsedMessage parsed, TransactionRow row})?> _parse(
  AppDatabase db,
  IngestLogRow message,
) async {
  final raw = message.rawText;
  // A line that was cut short is kept as it was written, and half a message
  // must not be read as a whole one.
  if (raw == null || raw.startsWith('{')) return null;
  final bank = await _matchBank(db, raw);
  if (bank == null) return null;
  final parsed = parseMessage(raw, bank);
  if (parsed == null) return null;
  // The message has only a date, so the time of day comes from its arrival.
  final at = (message.receivedAt ?? message.ingestedAt).toLocal();
  return (
    parsed: parsed,
    row: TransactionRow(
      id: 0,
      type: parsed.type,
      amountPaise: parsed.amountPaise,
      occurredAt: parsed.date.copyWith(
        hour: at.hour,
        minute: at.minute,
        second: at.second,
      ),
      // SPEC 5.18: the name is left for the user to give.
      note: parsed.counterparty,
      accountLast4: parsed.accountLast4,
      accountId: await db.accountForMessage(parsed.accountLast4, bank),
      bank: bank,
      refNo: parsed.refNo,
      source: parsed.isEmail
          ? TransactionSource.email
          : message.source ?? TransactionSource.sms,
      rawText: raw,
      createdAt: at,
      updatedAt: at,
      eventAuto: false,
    ),
  );
}

Payment? _paymentOf(IngestLogRow l) => l.amountPaise == null
    ? null
    : (
        type: l.type!,
        paise: l.amountPaise!,
        on: l.paidOn!,
        last4: l.accountLast4!,
        bank: l.bank!,
        ref: l.refNo,
        isEmail: l.source == TransactionSource.email,
      );

/// The logged message that already brought the payment in [row], or the one to
/// ask the user about. What the messages said is compared, not their entries,
/// which may have been edited or deleted. A transfer between two own accounts
/// brings two messages with one ref, and both count (SPEC 5.1).
Future<({IngestLogRow? known, IngestLogRow? ask})> _match(
  AppDatabase db,
  IngestLogRow message,
  TransactionRow row,
  DateTime on,
) async {
  final ref = row.refNo;
  final payment = (
    type: row.type,
    paise: row.amountPaise,
    on: on,
    last4: row.accountLast4!,
    bank: row.bank!,
    ref: ref,
    isEmail: row.source == TransactionSource.email,
  );
  final others =
      await (db.select(db.ingestLog)..where(
            (l) =>
                l.id.equals(message.id).not() &
                (l.amountPaise.equals(row.amountPaise) |
                    (ref == null
                        ? const Constant(false)
                        : l.refNo.equals(ref))),
          ))
          .get();
  final open = <IngestLogRow>[];
  for (final other in others) {
    final known = _paymentOf(other);
    switch (known == null ? SamePayment.no : samePayment(payment, known)) {
      case SamePayment.yes:
        return (known: other, ask: null);
      case SamePayment.ask when other.status == IngestStatus.parsed:
        open.add(other);
      default:
    }
  }
  // Of an entry deleted before schema 11 only the ref is known.
  final deleted = others
      .where((l) => l.amountPaise == null && l.status == IngestStatus.parsed)
      .firstOrNull;
  if (deleted != null) return (known: deleted, ask: null);

  // One that already has its message by this way is not this payment.
  final taken = <int>{
    for (final l in await (db.select(
      db.ingestLog,
    )..where((l) => l.sameAs.isNotNull() | l.askAbout.isNotNull())).get())
      if (l.id != message.id) ...[
        if (l.askAbout != null) l.id,
        if ((l.source == TransactionSource.email) == payment.isEmail)
          ?l.askAbout ?? l.sameAs,
      ],
  };
  open.removeWhere((l) => taken.contains(l.id));
  final at = message.receivedAt ?? message.ingestedAt;
  Duration gap(IngestLogRow l) =>
      (l.receivedAt ?? l.ingestedAt).difference(at).abs();
  open.sort((a, b) => gap(a).compareTo(gap(b)));
  return (known: null, ask: open.firstOrNull);
}

/// The entry [message] made and where it is now: a [TransactionRow] of its own,
/// or the [Transfer] or [Trade] that holds it. Null once it is deleted.
///
/// shortcut: reads every row, only while there is something to ask; give rows
/// the id of their message if that is ever slow.
Future<({Object entry, TransactionRow row})?> _entryOf(
  AppDatabase db,
  IngestLogRow message,
) async {
  bool made(TransactionRow? row) =>
      row?.rawText != null &&
      fingerprintOf(normaliseMessage(row!.rawText!)) == message.fingerprint;
  for (final row in await (db.select(
    db.transactions,
  )..where((t) => t.rawText.isNotNull())).get()) {
    if (made(row)) return (entry: row, row: row);
  }
  for (final t in await db.select(db.transfers).get()) {
    for (final row in [t.fromRow, t.toRow]) {
      if (made(row)) return (entry: t, row: row!);
    }
  }
  for (final t in await db.select(db.trades).get()) {
    if (made(t.row)) return (entry: t, row: t.row!);
  }
  return null;
}

/// Reads every message in Unparsed again and returns how many left it. Safe to
/// repeat (SPEC 5.24).
Future<int> readUnparsedAgain(AppDatabase db) async {
  final before = await db.watchFailedMessages().first;
  for (final message in before.reversed) {
    await db.transaction(() async {
      final now = await _logged(db, message.id);
      if (now?.status == IngestStatus.failed) {
        await _read(db, now!, waited: true);
      }
    });
  }
  return before.length - (await db.watchFailedMessages().first).length;
}

/// The same, once, after an update that brought a format.
Future<void> readUnparsedIfNewFormats(AppDatabase db) async {
  if (await db.setting(_formatsKey) == formatsVersion) return;
  await readUnparsedAgain(db);
  await db.setSetting(_formatsKey, formatsVersion);
}

/// A payment that may be in Paisa twice, for the user to say (SPEC 5.24).
/// [row] is what [message] says, or the entry it made. [other] is the
/// [TransactionRow], [Transfer] or [Trade] it may be, or null for an entry that
/// was deleted. While [message] is still failed it is not added.
typedef Question = ({IngestLogRow message, TransactionRow row, Object? other});

Future<IngestLogRow?> _logged(AppDatabase db, int id) =>
    (db.select(db.ingestLog)..where((l) => l.id.equals(id))).getSingleOrNull();

Future<Question?> _question(AppDatabase db, IngestLogRow message) async {
  final about = message.askAbout == null
      ? null
      : await _logged(db, message.askAbout!);
  final twin = about == null ? null : await _entryOf(db, about);
  if (message.status == IngestStatus.failed) {
    final row = (await _parse(db, message))?.row;
    if (row == null) return null;
    final typed = await db.typedMatch(row);
    if (typed == null && about == null) return null;
    return (message: message, row: row, other: typed ?? twin?.entry);
  }
  final own = about == null ? null : await _entryOf(db, message);
  // Deleting either entry by hand settles it.
  if (own == null || twin == null) return null;
  return switch ((own.entry, twin.entry)) {
    (final TransactionRow row, final other) => (
      message: message,
      row: row,
      other: other,
    ),
    // The later one was marked as a transfer or an investment since.
    (final held, final TransactionRow row) => (
      message: message,
      row: row,
      other: held,
    ),
    _ => null,
  };
}

Future<List<Question>> _questions(AppDatabase db) async => [
  for (final message
      in await (db.select(db.ingestLog)
            ..where(
              (l) =>
                  l.status.equalsValue(IngestStatus.failed) |
                  l.askAbout.isNotNull(),
            )
            ..orderBy([(l) => OrderingTerm.desc(l.id)]))
          .get())
    ?await _question(db, message),
];

Stream<List<Question>> watchQuestions(AppDatabase db) => db
    .customSelect(
      'SELECT 1',
      readsFrom: {db.ingestLog, db.transactions, db.transfers, db.trades},
    )
    .watch()
    .asyncMap((_) => _questions(db));

/// [same] when the user says that both are one payment.
Future<void> answerQuestion(
  AppDatabase db,
  Question question, {
  required bool same,
}) async {
  await db.transaction(() async {
    final message = await _logged(db, question.message.id);
    // Asked again, as the entry may have been changed or deleted meanwhile.
    if (message == null || await _question(db, message) != question) return;
    if (message.status == IngestStatus.failed) {
      final typed = await db.typedMatch(question.row);
      if (same && typed == null) {
        return _repeats(db, message, message.askAbout!);
      }
      return _read(
        db,
        message,
        waited: true,
        separate: !same,
        join: same ? typed : null,
      );
    }
    if (!same) {
      if (await _entryOf(db, message) case (
        entry: final TransactionRow own,
        row: _,
      )) {
        await offerToBills(db, own.id);
      }
      return _write(
        db,
        message,
        const IngestLogCompanion(askAbout: Value(null)),
      );
    }
    final (own, twin) = (
      (await _entryOf(db, message))!,
      (await _entryOf(db, (await _logged(db, message.askAbout!))!))!,
    );
    // The first stays, unless only the later one is a transfer or investment,
    // or was changed by the user.
    final keepOwn =
        own.entry is! TransactionRow ||
        twin.entry is TransactionRow &&
            _changed(own.row) &&
            !_changed(twin.row);
    final (kept, gone) = keepOwn ? (own, twin) : (twin, own);
    if (kept.entry is TransactionRow) await _fillIn(db, kept.row, gone.row);
    final payment = await db.deleteTransaction(gone.row.id);
    if (kept.entry is TransactionRow) {
      if (payment != null) await db.relinkPayment(payment, kept.row.id);
      await moveBillQuestion(db, gone.row.id, kept.row.id);
    }
    if (keepOwn) {
      await _repeats(db, (await _logged(db, message.askAbout!))!, message.id);
      await _write(
        db,
        message,
        const IngestLogCompanion(askAbout: Value(null)),
      );
    } else {
      await _repeats(db, message, message.askAbout!);
    }
  });
  // A second message may have waited for the same entry.
  await readUnparsedAgain(db);
}

Future<void> _write(
  AppDatabase db,
  IngestLogRow message,
  IngestLogCompanion changes,
) => (db.update(
  db.ingestLog,
)..where((l) => l.id.equals(message.id))).write(changes);

/// Notes that [message] tells of the same payment as the logged one [id].
Future<void> _repeats(AppDatabase db, IngestLogRow message, int id) async {
  final read = await _parse(db, message); // null once it has been added
  await _write(
    db,
    message,
    (read?.parsed.facts(read.row.bank!) ?? const IngestLogCompanion()).copyWith(
      status: const Value(IngestStatus.ignored),
      source: Value.absentIfNull(read?.row.source),
      sameAs: Value(id),
      askAbout: const Value(null),
      rawText: const Value(null),
    ),
  );
}

bool _changed(TransactionRow row) =>
    row.source == TransactionSource.manual ||
    row.updatedAt.isAfter(row.createdAt);

/// Gives [kept] what it lacks and [other] has, and changes nothing it has. A
/// note is left empty if the user may have emptied it.
Future<void> _fillIn(
  AppDatabase db,
  TransactionRow kept,
  TransactionRow other,
) => (db.update(db.transactions)..where((t) => t.id.equals(kept.id))).write(
  TransactionsCompanion(
    refNo: Value(kept.refNo ?? other.refNo),
    counterparty: Value(kept.counterparty ?? other.counterparty),
    categoryId: Value(kept.categoryId ?? other.categoryId),
    note: Value(kept.note ?? (_changed(kept) ? null : other.note)),
    // Only one picked by hand: the user may have taken [kept] out of the other.
    eventId: Value(kept.eventId ?? (other.eventAuto ? null : other.eventId)),
  ),
);

typedef _QuickAdd = ({
  TransactionType type,
  int paise,
  DateTime at,
  int? categoryId,
  String? name,
});

/// A SPEC 5.19 line from the quick-add intent, or null for anything else.
_QuickAdd? _decodeQuickAdd(String line) {
  final Object? json;
  try {
    json = jsonDecode(line);
  } on FormatException {
    return null;
  }
  if (json
      case {
        'source': 'quick_add',
        'received_at': String receivedAt,
        'type': String type,
        'amount_paise': int paise,
      }
      when paise > 0) {
    final at = DateTime.tryParse(receivedAt);
    final kind = TransactionType.values.asNameMap()[type];
    if (at == null || kind == null) return null;
    final name = switch (json['name']) {
      final String n when n.trim().isNotEmpty => n.trim(),
      _ => null,
    };
    return (
      type: kind,
      paise: paise,
      at: at.toLocal(),
      categoryId: switch (json['category_id']) {
        final int id => id,
        _ => null,
      },
      name: name,
    );
  }
  return null;
}

/// A deleted category, or one of the other type, saves uncategorised.
Future<void> _insertQuickAdd(AppDatabase db, _QuickAdd add) async {
  final wanted = add.type == TransactionType.debit
      ? CategoryType.expense
      : CategoryType.income;
  final id = add.categoryId;
  final category = id == null
      ? null
      : await (db.select(db.categories)
              ..where((c) => c.id.equals(id) & c.type.equalsValue(wanted)))
            .getSingleOrNull();
  final added = await db.addTransaction(
    TransactionsCompanion.insert(
      type: add.type,
      amountPaise: add.paise,
      occurredAt: add.at,
      counterparty: Value(add.name),
      source: TransactionSource.manual,
      categoryId: Value(category?.id),
    ),
  );
  await db.joinEvent(added);
}

/// A bill ticked on the widget (SPEC 5.32), or null for anything else.
({int bill, String month, DateTime at})? _decodeBillPaid(String line) {
  final Object? json;
  try {
    json = jsonDecode(line);
  } on FormatException {
    return null;
  }
  if (json
      case {
        'source': 'bill_paid',
        'bill_id': int bill,
        'due_month': String month,
        'received_at': String receivedAt,
      }
      when MonthKey.isValid(month)) {
    final at = DateTime.tryParse(receivedAt);
    if (at != null) return (bill: bill, month: month, at: at.toLocal());
  }
  return null;
}

/// A product shared to Paisa (SPEC 5.31), or null for anything else.
({String name, DateTime at})? _decodeWish(String line) {
  final Object? json;
  try {
    json = jsonDecode(line);
  } on FormatException {
    return null;
  }
  if (json case {
    'source': 'wish',
    'text': String text,
    'received_at': String receivedAt,
  }) {
    final (name, at) = (wishName(text), DateTime.tryParse(receivedAt));
    if (name != null && at != null) return (name: name, at: at.toLocal());
  }
  return null;
}

/// Onto the default account's waiting list, for the user to give a price.
Future<void> _insertWish(
  AppDatabase db,
  ({String name, DateTime at}) wish,
) async => db.saveWish(
  WishesCompanion.insert(
    accountId: (await db.defaultAccountId())!,
    name: wish.name,
    emoji: defaultWishEmoji,
    pricePaise: 0,
    createdAt: Value(wish.at),
  ),
);

Future<Bank?> _matchBank(AppDatabase db, String raw) async {
  final text = messageWords(raw).toLowerCase();
  final senders = await db.select(db.trackedSenders).get();
  for (final sender in senders) {
    if (text.contains(sender.matchPattern.toLowerCase())) return sender.bank;
  }
  return null;
}
