import 'dart:convert';

import 'package:drift/drift.dart';

import '../../data/database.dart';
import '../../domain/models.dart';
import '../../domain/parser/parser.dart';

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
    if (parsed != null) {
      return (
        text: text,
        receivedAt: parsed,
        source: json['source'] == 'share'
            ? TransactionSource.share
            : TransactionSource.sms,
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
  Future<void> log(IngestLogCompanion changes) => (db.update(
    db.ingestLog,
  )..where((l) => l.id.equals(message.id))).write(changes);

  final read = await _parse(db, message);
  if (read == null) {
    if (!waited && await _matchBank(db, message.rawText!) == null) {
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

  if (await _knownPayment(db, message, parsed, row.bank!) case final known?) {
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

  if (join is TransactionRow) {
    await (db.update(
      db.transactions,
    )..where((t) => t.id.equals(join.id))).write(
      TransactionsCompanion(
        rawText: Value(row.rawText),
        bank: Value(row.bank),
        accountLast4: Value(row.accountLast4),
        refNo: Value(row.refNo),
        note: (join.note ?? '').isEmpty
            ? Value(row.note)
            : const Value.absent(),
      ),
    );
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
    }
  }
  await log(
    facts.copyWith(
      status: const Value(IngestStatus.parsed),
      rawText: const Value(null),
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
  final parsed = parseMessage(normaliseMessage(raw), bank);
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
      source: message.source ?? TransactionSource.sms,
      rawText: raw,
      createdAt: at,
      updatedAt: at,
    ),
  );
}

/// The message that already brought this payment: the same ref, amount and date,
/// on the same account and in the same direction (SPEC 5.1). A transfer between
/// two own accounts brings two messages with one ref, and both count.
Future<IngestLogRow?> _knownPayment(
  AppDatabase db,
  IngestLogRow message,
  ParsedMessage parsed,
  Bank bank,
) async {
  final ref = parsed.refNo;
  if (ref == null) return null;
  final sameRef = await (db.select(
    db.ingestLog,
  )..where((l) => l.refNo.equals(ref) & l.id.equals(message.id).not())).get();
  return sameRef
          .where(
            (l) =>
                l.amountPaise == parsed.amountPaise &&
                l.type == parsed.type &&
                l.accountLast4 == parsed.accountLast4 &&
                l.bank == bank &&
                l.paidOn == parsed.date,
          )
          .firstOrNull ??
      sameRef
          .where(
            (l) => l.amountPaise == null && l.status == IngestStatus.parsed,
          )
          .firstOrNull;
}

/// Reads every message in Unparsed again and returns how many left it. Safe to
/// repeat (SPEC 5.24).
Future<int> readUnparsedAgain(AppDatabase db) async {
  final before = await db.watchFailedMessages().first;
  for (final message in before.reversed) {
    await db.transaction(() async {
      final now = await _failed(db, message.id);
      if (now != null) await _read(db, now, waited: true);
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

Future<IngestLogRow?> _failed(AppDatabase db, int id) =>
    (db.select(db.ingestLog)..where(
          (l) => l.id.equals(id) & l.status.equalsValue(IngestStatus.failed),
        ))
        .getSingleOrNull();

/// A payment that may already be in Paisa, for the user to say (SPEC 5.24).
/// [row] is what [message] says; [other] the [TransactionRow], [Transfer] or
/// [Trade] it may be.
typedef Question = ({IngestLogRow message, TransactionRow row, Object other});

Future<Question?> _question(AppDatabase db, IngestLogRow message) async {
  final row = (await _parse(db, message))?.row;
  final other = row == null ? null : await db.typedMatch(row);
  return other == null ? null : (message: message, row: row!, other: other);
}

Future<List<Question>> _questions(AppDatabase db) async => [
  for (final message in await db.watchFailedMessages().first)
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
    final message = await _failed(db, question.message.id);
    // Asked again, as the entry may have been changed or deleted meanwhile.
    if (message == null || await _question(db, message) != question) return;
    await _read(
      db,
      message,
      waited: true,
      separate: !same,
      join: same ? question.other : null,
    );
  });
  // A second message may have waited for the same entry.
  await readUnparsedAgain(db);
}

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
  await db.addTransaction(
    TransactionsCompanion.insert(
      type: add.type,
      amountPaise: add.paise,
      occurredAt: add.at,
      counterparty: Value(add.name),
      source: TransactionSource.manual,
      categoryId: Value(category?.id),
    ),
  );
}

Future<Bank?> _matchBank(AppDatabase db, String raw) async {
  final text = normaliseMessage(raw).toLowerCase();
  final senders = await db.select(db.trackedSenders).get();
  for (final sender in senders) {
    if (text.contains(sender.matchPattern.toLowerCase())) return sender.bank;
  }
  return null;
}
