import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/data/database.dart';
import 'package:paisa/domain/models.dart';
import 'package:paisa/domain/parser/parser.dart';
import 'package:paisa/features/ingest/ingest.dart';

// UNCONFIRMED wordings, with invented values. Replace a sample with a real
// email's wording, personal details changed, when one arrives.
const _debit =
    'Rs.120.00 is debited from your account ending 4321 towards VPA '
    'sample.shop@okbank (SAMPLE ENTERPRISES) on 30-10-26.\n\n'
    'UPI transaction reference no.: 600000000001.';
const _olderDebit =
    'Rs.120.00 has been debited from account **4321 to VPA '
    'sample.shop@okbank SAMPLE ENTERPRISES on 30-10-26. '
    'Your UPI transaction reference number is 600000000001.';
const _credit =
    'We&#39;re writing to inform you that Rs.2,500.50 has been successfully '
    'credited to your HDFC Bank account ending in 1111.<br><br>'
    'Transaction Details: <br>a. Date: 31-10-26 <br>'
    'b. Sender: SAMPLE PERSON (VPA: sample.person@okbank) <br>'
    'c. UPI Reference No.: 600000000123 <br>';

const _debitSms =
    'Sent Rs.120.00\nFrom HDFC Bank A/C *4321\nTo SAMPLE ENTERPRISES\n'
    'On 30/10/26\nRef 600000000001';

/// As a whole email, plain or as its HTML.
String plain(String sentence) =>
    'Dear Customer,\r\n\r\nGreetings from HDFC Bank!\r\n\r\n$sentence\r\n\r\n'
    'If you did not authorize this, call 1800 000 0000 or SMS BLOCK UPI.\r\n'
    '${'This is a long footer. Do not share your OTP. ' * 40}\r\n'
    'Warm regards,\r\nHDFC Bank';
String html(String sentence) =>
    '<html><head><style>td { color: #000 }</style></head><body><table><tr>'
    '<td class="a">Dear&nbsp;Customer,<br><br>\u200BGreetings from HDFC Bank!'
    '<br><br>${sentence.replaceAll('\n', '<br>').replaceFirst(' on ', '&nbsp;on ')}'
    '</td></tr><tr><td><a href="https://example.com/?a=1&amp;b=2">Help</a> '
    '${'<p>This is a long footer.</p>' * 40}</td></tr></table></body></html>';

void main() {
  for (final (name, sample, type, paise, last4, party, date, ref) in [
    (
      'debit',
      _debit,
      TransactionType.debit,
      12000,
      '4321',
      'SAMPLE ENTERPRISES',
      DateTime(2026, 10, 30),
      '600000000001',
    ),
    (
      'older debit',
      _olderDebit,
      TransactionType.debit,
      12000,
      '4321',
      'sample.shop@okbank SAMPLE ENTERPRISES',
      DateTime(2026, 10, 30),
      '600000000001',
    ),
    (
      'credit',
      _credit,
      TransactionType.credit,
      250050,
      '1111',
      'SAMPLE PERSON',
      DateTime(2026, 10, 31),
      '600000000123',
    ),
  ]) {
    group('unconfirmed $name', () {
      for (final (form, email) in [
        ('plain', plain(sample)),
        ('HTML', html(sample)),
      ]) {
        test('is read from the $form email', () {
          final parsed = parseMessage(email, Bank.hdfc)!;
          expect(parsed.type, type);
          expect(parsed.amountPaise, paise);
          expect(parsed.accountLast4, last4);
          expect(parsed.counterparty, party);
          expect(parsed.date, date);
          expect(parsed.refNo, ref);
          expect(parsed.isEmail, isTrue);
        });
      }

      test('any other wording fails, and is never misread', () {
        for (final (from, to) in [
          ('debited', 'to be debited'),
          ('credited', 'reversed'),
          ('Rs.', 'USD '),
          ('30-10-26', '31-02-26'),
          ('31-10-26', '31-13-26'),
          ('30-10-26', '30-10-2026'),
          ('31-10-26', '31-10-2026'),
          ('0001', ''),
          ('0123', ''),
          ('0001', '00019'),
          ('0123', '01239'),
          ('4321', '321'),
          ('1111', '111'),
        ]) {
          if (!sample.contains(from)) continue;
          expect(
            parseMessage(plain(sample.replaceFirst(from, to)), Bank.hdfc),
            isNull,
            reason: '$from -> $to',
          );
        }
      });

      test('two payments in one email are not read as one', () {
        final other = sample
            .replaceFirst('0001', '0002')
            .replaceFirst('0123', '0124');
        expect(parseMessage(plain('$sample $other'), Bank.hdfc), isNull);
        // The same sentence twice, as text and as HTML, is one payment.
        expect(parseMessage(plain('$sample $sample'), Bank.hdfc), isNotNull);
      });
    });
  }

  test('no email pattern hangs on a long text', () {
    for (final sample in [_debit, _olderDebit, _credit]) {
      final words = messageWords(sample);
      for (var end = 20; end < words.length; end += 20) {
        final part = '${words.substring(0, end)} ';
        final clock = Stopwatch()..start();
        parseMessage(part * (maxMessageLength ~/ part.length), Bank.hdfc);
        expect(
          clock.elapsed,
          lessThan(const Duration(seconds: 1)),
          reason: part,
        );
      }
    }
  });

  for (final emailFirst in [false, true]) {
    test('with its SMS makes one entry, email first: $emailFirst', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final lines = [
        {'text': _debitSms, 'source': 'intent'},
        // An email shared by hand, or from before the setting, still counts as
        // one by its wording.
        {'text': html(_debit), 'source': 'intent'},
      ];
      for (final line in emailFirst ? lines.reversed : lines) {
        await ingestInbox(
          db,
          jsonEncode({...line, 'received_at': '2026-10-30T10:15:30Z'}),
        );
      }
      final row = await db.select(db.transactions).getSingle();
      expect(row.note, 'SAMPLE ENTERPRISES');
      expect(
        row.source,
        emailFirst ? TransactionSource.email : TransactionSource.sms,
      );
      expect(await watchQuestions(db).first, isEmpty);
    });
  }
}
