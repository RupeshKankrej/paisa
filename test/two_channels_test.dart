import 'dart:convert';

import 'package:drift/drift.dart' show DatabaseConnection, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/data/database.dart';
import 'package:paisa/domain/models.dart';
import 'package:paisa/domain/same_payment.dart';
import 'package:paisa/features/ingest/ingest.dart';

import 'parser_test.dart' show creditSample, debitSample;

/// One payment told by an SMS and an email (SPEC 5.24).
void main() {
  late AppDatabase db;
  late int savings;
  var minute = 0;

  setUp(() async {
    minute = 0;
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
  Future<List<Question>> questions() => watchQuestions(db).first;
  Future<void> bring(String text, {required bool email}) => ingestInbox(
    db,
    jsonEncode({
      'text': email ? 'Dear Customer, $text Regards.' : text,
      'received_at': DateTime.utc(2026, 12, 1, 10, minute++).toIso8601String(),
      'source': email ? 'email' : 'intent',
    }),
  );

  /// Later than it arrived, as the user would; times are kept in seconds.
  Future<void> edit(int id, TransactionsCompanion changes) async {
    final arrived = Value(DateTime(2026, 12));
    await (db.update(db.transactions)
          ..where((t) => t.updatedAt.equalsExp(t.createdAt)))
        .write(TransactionsCompanion(createdAt: arrived, updatedAt: arrived));
    await db.updateTransaction(id, changes);
  }

  // Neither has a ref: the descriptor's is not known to be one.
  const noRef = creditSample;

  group('samePayment', () {
    Payment payment({
      TransactionType type = TransactionType.debit,
      int paise = 100,
      int day = 1,
      String last4 = '4321',
      String? ref = '1',
      bool isEmail = false,
    }) => (
      type: type,
      paise: paise,
      on: DateTime(2027, 1, day),
      last4: last4,
      bank: Bank.hdfc,
      ref: ref,
      isEmail: isEmail,
    );

    for (final (name, other, expected) in [
      ('the other way', payment(isEmail: true), SamePayment.yes),
      ('sent again', payment(), SamePayment.yes),
      ('another ref', payment(isEmail: true, ref: '2'), SamePayment.no),
      ('another amount', payment(isEmail: true, paise: 101), SamePayment.no),
      ('another account', payment(isEmail: true, last4: '1'), SamePayment.no),
      (
        'money in',
        payment(isEmail: true, type: TransactionType.credit),
        SamePayment.no,
      ),
      ('no ref', payment(isEmail: true, ref: null), SamePayment.ask),
      ('no ref, same way', payment(ref: null), SamePayment.no),
      (
        'no ref, next day',
        payment(isEmail: true, ref: null, day: 2),
        SamePayment.no,
      ),
      ('ref, next day', payment(isEmail: true, day: 2), SamePayment.ask),
      ('ref, next day, same way', payment(day: 2), SamePayment.no),
      ('ref, next week', payment(isEmail: true, day: 9), SamePayment.no),
    ]) {
      test(name, () {
        expect(samePayment(payment(), other), expected);
        expect(samePayment(other, payment()), expected);
      });
    }
  });

  for (final emailFirst in [false, true]) {
    final order = emailFirst ? 'email first' : 'SMS first';

    group(order, () {
      Future<void> first(String text) => bring(text, email: emailFirst);
      Future<void> second(String text) => bring(text, email: !emailFirst);

      test('with one ref is one entry', () async {
        await first(debitSample);
        await second(debitSample);
        expect(
          (await rows()).single.source,
          emailFirst ? TransactionSource.email : TransactionSource.sms,
        );
        expect(await questions(), isEmpty);
      });

      test('an edited entry is not changed or added again', () async {
        await first(debitSample);
        await edit(
          1,
          const TransactionsCompanion(
            amountPaise: Value(6000),
            note: Value(null),
          ),
        );
        final before = await rows();
        await second(debitSample);
        expect(await rows(), before);
      });

      test('a deleted one is not brought back', () async {
        await first(debitSample);
        await db.deleteTransaction(1);
        await second(debitSample);
        expect(await rows(), isEmpty);
        expect(await questions(), isEmpty);
      });

      test('nor one held by a transfer or an investment', () async {
        await first(debitSample);
        await db.markAsTransfer((await rows()).single, savings);
        await second(debitSample);
        expect(await rows(), isEmpty);

        final fund = await db.addHolding(
          name: 'Sample Index Fund',
          kind: HoldingKind.fund,
          code: null,
        );
        final sip = debitSample.replaceFirst('0001', '0002');
        await first(sip);
        await db.markAsTrade((await rows()).single, fund, units: 10000);
        await second(sip);
        expect(await rows(), isEmpty);
        expect(await questions(), isEmpty);
      });

      test('equal payments with their own refs stay two', () async {
        final other = debitSample.replaceFirst('0001', '0002');
        await first(debitSample);
        await first(other);
        await second(debitSample);
        await second(other);
        expect(await rows(), hasLength(2));
        expect(await questions(), isEmpty);
      });

      test('without a ref both stay until the user says', () async {
        await first(noRef);
        await second(noRef);
        expect(await rows(), hasLength(2));
        final question = (await questions()).single;
        expect(
          (question.row.id, (question.other! as TransactionRow).id),
          (2, 1),
        );

        await answerQuestion(db, question, same: true);
        expect((await rows()).single.id, 1);
        expect(await questions(), isEmpty);
        // The same text again is the same message.
        await second(noRef);
        expect(await rows(), hasLength(1));
      });

      test('two payments stay two, and are not asked about again', () async {
        await first(noRef);
        await second(noRef);
        await answerQuestion(db, (await questions()).single, same: false);
        await readUnparsedAgain(db);
        expect(await rows(), hasLength(2));
        expect(await questions(), isEmpty);
      });

      test('what the user changed on either is kept', () async {
        await first(noRef);
        await second(noRef);
        await edit(
          2,
          const TransactionsCompanion(
            counterparty: Value('Pay'),
            note: Value('mine'),
          ),
        );
        await answerQuestion(db, (await questions()).single, same: true);
        final row = (await rows()).single;
        expect((row.id, row.counterparty, row.note), (2, 'Pay', 'mine'));
      });

      test('both changed: the first stays and gets what it lacks', () async {
        await first(noRef);
        await second(noRef);
        await edit(1, const TransactionsCompanion(note: Value(null)));
        await edit(2, const TransactionsCompanion(categoryId: Value(14)));
        await answerQuestion(db, (await questions()).single, same: true);
        final row = (await rows()).single;
        expect((row.id, row.categoryId, row.note), (1, 14, null));
      });

      test('two of each make two questions, one per pair', () async {
        final other = noRef.replaceFirst('SAMPLE PERSONS', 'SAMPLE PERSON 2');
        await first(noRef);
        await first(other);
        expect(await questions(), isEmpty, reason: 'one way: two payments');
        await second(noRef);
        await second(other);
        final asked = await questions();
        expect(
          {for (final q in asked) (q.other! as TransactionRow).id},
          {1, 2},
        );
        for (final q in asked) {
          await answerQuestion(db, q, same: true);
        }
        expect(await rows(), hasLength(2));
      });

      test('asks also when a transfer holds the first', () async {
        await first(noRef);
        await db.markAsTransfer((await rows()).single, savings);
        await second(noRef);
        final question = (await questions()).single;
        expect(question.other, isA<Transfer>());
        await answerQuestion(db, question, same: true);
        expect(await rows(), isEmpty);
        expect(await db.select(db.transfers).get(), hasLength(1));
      });

      test('or when the second was marked before the answer', () async {
        await first(noRef);
        await second(noRef);
        await db.markAsTransfer((await rows()).last, savings);
        await answerQuestion(db, (await questions()).single, same: true);
        expect(await rows(), isEmpty);
        expect(await questions(), isEmpty);
      });

      test('deleting one of the two by hand settles it', () async {
        for (final id in [1, 2]) {
          await db.delete(db.transactions).go();
          await db.delete(db.ingestLog).go();
          await first(noRef);
          await second(noRef);
          final all = await rows();
          await db.deleteTransaction(all[id - 1].id);
          expect(await questions(), isEmpty);
        }
      });

      test('one like an entry the user deleted is held back', () async {
        await first(noRef);
        await db.deleteTransaction(1);
        await second(noRef);
        await readUnparsedAgain(db);
        expect(await rows(), isEmpty);
        final question = (await questions()).single;
        expect(question.other, isNull);
        await answerQuestion(db, question, same: true);
        expect(await rows(), isEmpty);
        expect(await questions(), isEmpty);
        expect(await db.watchFailedMessages().first, isEmpty);
      });

      test('and added when it was another payment', () async {
        await first(noRef);
        await db.deleteTransaction(1);
        await second(noRef);
        await answerQuestion(db, (await questions()).single, same: false);
        expect(await rows(), hasLength(1));
        expect(await questions(), isEmpty);
      });

      test('holds for a message read again from Unparsed', () async {
        // Neither is read at first, as no sender matches.
        await db.delete(db.trackedSenders).go();
        await bring(debitSample, email: true);
        await bring(noRef, email: true);
        expect(await db.watchFailedMessages().first, hasLength(2));
        await db
            .into(db.trackedSenders)
            .insert(
              TrackedSendersCompanion.insert(
                label: 'HDFC Bank',
                matchPattern: 'HDFC Bank',
                bank: Bank.hdfc,
              ),
            );
        await bring(debitSample, email: false);
        await bring(noRef, email: false);
        expect(await readUnparsedAgain(db), 2);
        expect(await rows(), hasLength(3));
        expect(await questions(), hasLength(1));
      });
    });
  }

  test('one text by both ways is one message', () async {
    for (final source in ['intent', 'email']) {
      await ingestInbox(
        db,
        jsonEncode({
          'text': noRef,
          'received_at': '2026-12-01T10:00:00Z',
          'source': source,
        }),
      );
    }
    expect(await rows(), hasLength(1));
  });

  test(
    'an email of no tracked sender keeps its text, an SMS does not',
    () async {
      await bring('Your statement is ready.', email: false);
      await bring('Your statement is ready.', email: true);
      expect(
        (await db.watchFailedMessages().first).single.rawText,
        contains('Your statement is ready.'),
      );
    },
  );

  test('lines a moment out of order are both read', () async {
    await ingestInbox(
      db,
      jsonEncode({'text': debitSample, 'received_at': '2026-12-01T10:00:01Z'}),
    );
    await ingestInbox(
      db,
      jsonEncode({'text': noRef, 'received_at': '2026-12-01T10:00:00Z'}),
    );
    expect(await rows(), hasLength(2));
  });
}
