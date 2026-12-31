import 'dart:convert';

import 'package:drift/drift.dart' show DatabaseConnection, Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/data/database.dart';
import 'package:paisa/data/providers.dart';
import 'package:paisa/domain/models.dart';
import 'package:paisa/domain/parser/parser.dart';
import 'package:paisa/features/ingest/ingest.dart';
import 'package:paisa/features/ingest/messages_screen.dart';

import 'parser_test.dart' show debitSample, upiCreditSample;

void main() {
  late AppDatabase db;
  late int savings;

  setUp(() async {
    db = AppDatabase(
      DatabaseConnection(
        NativeDatabase.memory(),
        closeStreamsSynchronously: true,
      ),
    );
    savings = await db.saveAccount(
      name: 'Rainy day',
      kind: AccountKind.savings,
      emoji: '🏦',
      color: 1,
      last4: '1111',
    );
  });
  tearDown(() => db.close());

  Future<List<TransactionRow>> rows() => db.select(db.transactions).get();
  Future<List<IngestLogRow>> failed() => db.watchFailedMessages().first;
  Future<List<Question>> questions() => watchQuestions(db).first;

  /// As an app without the format left it.
  Future<void> waiting(String text, {DateTime? receivedAt, DateTime? on}) => db
      .into(db.ingestLog)
      .insert(
        IngestLogCompanion.insert(
          fingerprint: fingerprintOf(normaliseMessage(text)),
          ingestedAt: on ?? DateTime(2026, 12, 25, 8),
          status: IngestStatus.failed,
          rawText: Value(text),
          receivedAt: Value(receivedAt),
        ),
      );

  Future<void> typed({
    int paise = 250050,
    DateTime? on,
    int? account,
    TransactionType type = TransactionType.credit,
    String? name,
    String? note,
  }) => db.addTransaction(
    TransactionsCompanion.insert(
      type: type,
      amountPaise: paise,
      occurredAt: on ?? DateTime(2026, 11, 2, 20),
      source: TransactionSource.manual,
      accountId: Value(account ?? savings),
      counterparty: Value(name),
      note: Value(note),
    ),
  );

  test('a waiting message is added with its own date and account', () async {
    await waiting(upiCreditSample, receivedAt: DateTime(2026, 10, 31, 9, 5));
    await readUnparsedIfNewFormats(db);
    final row = (await rows()).single;
    expect(row.occurredAt, DateTime(2026, 10, 31, 9, 5));
    expect(row.accountId, savings);
    expect(row.note, 'sample.person@okbank');
    expect(row.rawText, upiCreditSample);
    expect(await failed(), isEmpty);
    // The message sent again, or read again, adds nothing.
    await readUnparsedAgain(db);
    await ingestInbox(
      db,
      jsonEncode({
        'text': '$upiCreditSample Not you?',
        'received_at': '2026-12-26T10:15:30Z',
      }),
    );
    expect(await rows(), hasLength(1));
  });

  test('one from before arrival times were kept takes its log time', () async {
    await waiting(upiCreditSample);
    await readUnparsedAgain(db);
    expect((await rows()).single.occurredAt, DateTime(2026, 10, 31, 8));
  });

  test('is read by itself only when the formats changed', () async {
    await readUnparsedIfNewFormats(db);
    await waiting(upiCreditSample);
    await readUnparsedIfNewFormats(db);
    expect(await failed(), hasLength(1));
    await db.setSetting('formats_read', 'an older app');
    await readUnparsedIfNewFormats(db);
    expect(await failed(), isEmpty);
  });

  test('text no format reads, and a cut line, stay whole', () async {
    const promo = 'HDFC Bank\nsomething new';
    final cut = '{"received_at":"2026-12-25T08:00:00Z","text":"$debitSample';
    await waiting(promo);
    await waiting(cut);
    expect(await readUnparsedAgain(db), 0);
    expect((await failed()).map((m) => m.rawText), [cut, promo]);
    expect(await rows(), isEmpty);
  });

  test(
    'a payment already added from another message is not repeated',
    () async {
      await waiting('$debitSample Not you?');
      await ingestInbox(
        db,
        jsonEncode({
          'text': debitSample,
          'received_at': '2026-10-30T10:15:30Z',
        }),
      );
      await db.updateTransaction(
        1,
        const TransactionsCompanion(amountPaise: Value(6000)),
      );
      expect(await readUnparsedAgain(db), 1);
      expect((await rows()).single.amountPaise, 6000);
    },
  );

  group('typed in by hand meanwhile', () {
    test('nothing is added until the user says; same fills blanks', () async {
      await typed(name: 'From Sam');
      await waiting(upiCreditSample);
      await readUnparsedIfNewFormats(db);
      expect(await rows(), hasLength(1));
      final question = (await questions()).single;
      expect(question.other, (await rows()).single);

      await answerQuestion(db, question, same: true);
      final row = (await rows()).single;
      expect(row.counterparty, 'From Sam');
      expect(row.occurredAt, DateTime(2026, 11, 2, 20));
      expect(row.source, TransactionSource.manual);
      expect(row.refNo, '600000000123');
      expect(row.note, 'sample.person@okbank');
      expect(row.rawText, upiCreditSample);
      expect(await failed(), isEmpty);
      expect(await questions(), isEmpty);
      // Neither answer nor message counts twice.
      await answerQuestion(db, question, same: true);
      await answerQuestion(db, question, same: false);
      expect(await rows(), hasLength(1));
    });

    test('its own note stays', () async {
      await typed(note: 'mine');
      await waiting(upiCreditSample);
      await answerQuestion(db, (await questions()).single, same: true);
      expect((await rows()).single.note, 'mine');
    });

    test('two payments adds the message', () async {
      await typed();
      await waiting(upiCreditSample);
      await answerQuestion(db, (await questions()).single, same: false);
      expect(await rows(), hasLength(2));
      expect(await questions(), isEmpty);
    });

    test('another amount, account, direction or week is no match', () async {
      await typed(paise: 250051);
      await typed(account: 1);
      await typed(type: TransactionType.debit);
      await typed(on: DateTime(2026, 11, 20));
      await waiting(upiCreditSample);
      expect(await questions(), isEmpty);
      await readUnparsedAgain(db);
      expect(await rows(), hasLength(5));
    });

    test('one entry answers one of two equal messages', () async {
      await typed();
      await waiting(upiCreditSample);
      await waiting(upiCreditSample.replaceFirst('0123)', '0124)'));
      await readUnparsedAgain(db);
      expect(await rows(), hasLength(1));
      expect(await questions(), hasLength(2));
      await answerQuestion(db, (await questions()).first, same: true);
      expect(await rows(), hasLength(2), reason: 'the other is added');
      expect(await questions(), isEmpty);
    });

    test('an entry deleted before the answer loses nothing', () async {
      await typed();
      await waiting(upiCreditSample);
      final question = (await questions()).single;
      await db.deleteTransaction(1);
      await answerQuestion(db, question, same: true);
      expect((await rows()).single.refNo, '600000000123');
    });

    test('a transfer typed in takes the message', () async {
      await db.addTransfer(
        TransfersCompanion.insert(
          fromAccount: 1,
          toAccount: savings,
          amountPaise: 250050,
          occurredAt: DateTime(2026, 10, 31, 21),
        ),
      );
      await waiting(upiCreditSample);
      await readUnparsedAgain(db);
      expect(await rows(), isEmpty);
      await answerQuestion(db, (await questions()).single, same: true);
      expect(await rows(), isEmpty);
      final transfer = await db.select(db.transfers).getSingle();
      expect(transfer.toRow!.refNo, '600000000123');
      expect(transfer.fromRow, isNull);
    });

    test('so does an investment', () async {
      final fund = await db.addHolding(
        name: 'Sample Index Fund',
        kind: HoldingKind.fund,
        code: null,
      );
      await db.saveTrade(
        TradesCompanion.insert(
          holdingId: fund,
          type: TradeType.buy,
          unitsE4: 10000,
          amountPaise: 12000,
          occurredAt: DateTime(2026, 10, 30, 18),
        ),
      );
      await waiting(debitSample);
      await answerQuestion(db, (await questions()).single, same: true);
      expect(await rows(), isEmpty);
      final trade = await db.select(db.trades).getSingle();
      expect((trade.unitsE4, trade.row!.refNo), (10000, '600000000001'));
      expect(await failed(), isEmpty);
    });
  });

  // The questions take several queries, one after another.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  testWidgets('the screen reads again, and asks', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(393, 1500);
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await typed(name: 'From Sam');
      await waiting(upiCreditSample);
      await waiting(debitSample);
      await waiting('HDFC Bank something new');
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [databaseProvider.overrideWithValue(db)],
        child: const MaterialApp(home: MessagesScreen()),
      ),
    );
    await settle(tester);
    expect(find.text('From Sam'), findsOneWidget);
    expect(find.text(debitSample), findsOneWidget);
    await tester.tap(find.text('Read again'));
    await settle(tester);
    expect(find.text('1 message read.'), findsOneWidget);
    expect(find.text(debitSample), findsNothing);

    await tester.tap(find.text('Same payment'));
    await settle(tester);
    expect(find.text('From Sam'), findsNothing);
    expect(find.text('HDFC Bank something new'), findsOneWidget);
    expect(await tester.runAsync(rows), hasLength(2));

    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
