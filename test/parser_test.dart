import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/domain/models.dart';
import 'package:paisa/domain/parser/parser.dart';

const debitSample =
    'Sent Rs.120.00 From HDFC Bank A/C *4321 To SAMPLE ENTERPRISES '
    'On 30/10/26 Ref 600000000001';
const creditSample =
    'Update! INR 1,23,456.00 deposited in HDFC Bank A/c XX4321 on 28-OCT-26 '
    'for NEFT Cr-BANK0000001-DEMO PAY PRIVATE LIMITED-SAMPLE PERSONS-'
    'BANKN00000000001.Avl bal INR 2,34,567.89.';

/// Invented values in the wording of a real one (docs/BACKLOG.md, Phase 2).
const upiCreditSample =
    'Credit Alert! Rs.2,500.50 credited to HDFC Bank A/c XX1111 on 31-10-26 '
    'from VPA sample.person@okbank (UPI 600000000123)';

void main() {
  group('golden messages', () {
    test('HDFC UPI debit', () {
      final parsed = parseMessage(debitSample, Bank.hdfc)!;
      expect(parsed.type, TransactionType.debit);
      expect(parsed.amountPaise, 12000);
      expect(parsed.accountLast4, '4321');
      expect(parsed.counterparty, 'SAMPLE ENTERPRISES');
      expect(parsed.date, DateTime(2026, 10, 30));
      expect(parsed.refNo, '600000000001');
    });

    test('HDFC credit keeps the whole descriptor and has no ref', () {
      final parsed = parseMessage(creditSample, Bank.hdfc)!;
      expect(parsed.type, TransactionType.credit);
      expect(parsed.amountPaise, 12345600);
      expect(parsed.accountLast4, '4321');
      expect(
        parsed.counterparty,
        'NEFT Cr-BANK0000001-DEMO PAY PRIVATE LIMITED-SAMPLE PERSONS-'
        'BANKN00000000001',
      );
      expect(parsed.date, DateTime(2026, 10, 28));
      expect(parsed.refNo, isNull);
      expect(parsed.balancePaise, 23456789);
    });

    test('HDFC UPI credit', () {
      final parsed = parseMessage(upiCreditSample, Bank.hdfc)!;
      expect(parsed.type, TransactionType.credit);
      expect(parsed.amountPaise, 250050);
      expect(parsed.accountLast4, '1111');
      expect(parsed.counterparty, 'sample.person@okbank');
      expect(parsed.date, DateTime(2026, 10, 31));
      expect(parsed.refNo, '600000000123');
      expect(parsed.balancePaise, isNull);
    });
  });

  test('a balance that is missing or cut off does not lose the credit', () {
    for (final (end, paise) in [
      ('', null),
      (' INR', null),
      (' INR 500', 50000),
      (' INR 500.5.', 50050),
    ]) {
      final text = creditSample.replaceFirst(' INR 2,34,567.89.', end);
      final parsed = parseMessage(text, Bank.hdfc)!;
      expect(parsed.amountPaise, 12345600, reason: end);
      expect(parsed.balancePaise, paise, reason: end);
    }
  });

  test('the debit as it arrives on several lines parses once normalised', () {
    final message = normaliseMessage(
      'Sent Rs.120.00\nFrom HDFC Bank A/C *4321\nTo ON THE GO\n'
      'On 30/10/26\nRef 600000000001\nNot You?\nCall 18002586161',
    );
    final parsed = parseMessage(message, Bank.hdfc)!;
    expect(parsed.counterparty, 'ON THE GO');
    expect(parsed.refNo, '600000000001');
  });

  test('other text, and impossible amounts or dates, do not parse', () {
    expect(parseMessage('Your HDFC Bank OTP is 123456', Bank.hdfc), isNull);
    expect(
      parseMessage(debitSample.replaceFirst('30/10/26', '31/02/26'), Bank.hdfc),
      isNull,
    );
    expect(
      parseMessage(debitSample.replaceFirst('120.00', '120.001'), Bank.hdfc),
      isNull,
    );
  });

  group('messageWords', () {
    test('drops tags, entities and invisible characters', () {
      expect(
        messageWords(
          '<html><body><!-- x --><p>Dear\u00A0Customer,</p>'
          '<td>Rs.<b>1,200</b>.50</td><td>A\u200B&amp;B&nbsp;&#8377;5 '
          '&#x20B9;6 &copy; 3 < 4</td><br/>\r\n end</body></html>',
        ),
        'Dear Customer, Rs.1,200.50 A&B ₹5 ₹6 &copy; 3 < 4 end',
      );
    });

    test('leaves the messages of today as they were', () {
      for (final text in [debitSample, creditSample, upiCreditSample]) {
        expect(messageWords(text), text);
      }
    });

    test('a known message inside an email is read', () {
      final parsed = parseMessage(
        '<div>Dear&nbsp;Customer,</div>\u200B<div>'
        '${debitSample.replaceAll(' ', '&nbsp;\n').replaceFirst('120.00', '<b>120.00</b>')}'
        '</div><div>${'Never share your OTP. ' * 500}</div>',
        Bank.hdfc,
      )!;
      expect(parsed.amountPaise, 12000);
      expect(parsed.counterparty, 'SAMPLE ENTERPRISES');
      expect(parsed.refNo, '600000000001');
    });

    test('a long message is cut between words', () {
      final cut = 'x ' * ((maxMessageLength - debitSample.length) ~/ 2 + 3);
      // The limit falls inside the reference number.
      expect((cut + debitSample).length, greaterThan(maxMessageLength));
      expect(parseMessage(cut + debitSample, Bank.hdfc), isNull);
      expect(messageWords('x' * (maxMessageLength + 1)), isEmpty);
    });
  });

  test('no pattern hangs on a long text made to be slow', () {
    // Each repeats the start of a format, or a run its parts could backtrack in.
    for (final part in [
      'Sent Rs.1 From HDFC Bank A/C *4321 To ',
      'INR 1 deposited in HDFC Bank A/c XX4321 on 28-OCT-26 for ',
      'Rs.1 credited to HDFC Bank A/c XX1111 on 31-10-26 from a (UPI ',
      'Rs.1111111111',
      '1',
      ' ',
      '<',
      '<a',
      '&#',
      '&nbsp;',
      '<b>',
      '<!--',
      '<!---',
    ]) {
      final clock = Stopwatch()..start();
      expect(
        parseMessage(part * (maxMessageLength ~/ part.length), Bank.hdfc),
        isNull,
        reason: part,
      );
      expect(clock.elapsed, lessThan(const Duration(seconds: 1)), reason: part);
    }
  });

  group('parseMessageDate', () {
    test('all three formats, two-digit years as 20YY', () {
      expect(parseMessageDate('30/10/26'), DateTime(2026, 10, 30));
      expect(parseMessageDate('28-OCT-26'), DateTime(2026, 10, 28));
      expect(parseMessageDate('28-oct-26'), DateTime(2026, 10, 28));
      expect(parseMessageDate('05-01-27'), DateTime(2027, 1, 5));
    });

    test('dates that do not exist are null', () {
      for (final bad in ['31/02/26', '00/10/26', '10/13/26', '10-XXX-26']) {
        expect(parseMessageDate(bad), isNull, reason: bad);
      }
    });
  });

  test('fingerprint ignores whitespace differences only', () {
    final fingerprint = fingerprintOf(normaliseMessage(' a \n  b\t'));
    expect(fingerprint, fingerprintOf(normaliseMessage('a b')));
    expect(fingerprint, isNot(fingerprintOf(normaliseMessage('a c'))));
    // SHA-256 of "abc", so the fingerprint stays stable across releases.
    expect(
      fingerprintOf('abc'),
      'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
    );
  });
}
