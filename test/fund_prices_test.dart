import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/domain/fund_prices.dart';

/// Invented funds in the format AMFI's file had on 2026-12-29.
final sample = File('test/fixtures/nav_sample.txt').readAsStringSync();

void main() {
  group('the list', () {
    test('reads good lines and leaves out bad ones', () {
      final funds = parseNavFile(sample)!;
      expect(funds.keys, ['100001', '100002', '100003', '100004', '100011']);
      expect(funds['100001'], (
        code: '100001',
        name: 'Sample Index Fund · Direct Plan · Growth',
        priceE4: 524100,
        on: DateTime(2026, 12, 28),
      ));
      expect(funds['100003']!.priceE4, 12345679); // five decimals, rounded
      expect(funds['100004']!.name, 'Sample Children’s Fund'); // no plan
      expect(funds['100004']!.priceE4, 360000);
    });

    test('is found by its column names, in any order', () {
      final funds = parseNavFile(
        'Date;Net Asset Value;Scheme Name;Scheme Code\n'
        '28-Dec-2026;1.5;Sample Fund;7\n',
      )!;
      expect(funds['7']!.priceE4, 15000);
    });

    test('is refused when cut short, empty or something else', () {
      for (var cut = 1; cut < 40; cut++) {
        final text = sample.substring(0, sample.length - cut);
        if (!text.endsWith('\n')) expect(parseNavFile(text), isNull);
      }
      for (final text in [
        '',
        '\n',
        '<html><body>Sorry</body></html>\n',
        '${sample.split('\n').first}\n',
        sample.replaceFirst('Net Asset Value', 'Price'),
      ]) {
        expect(parseNavFile(text), isNull);
      }
    });
  });

  test('a price is a plain positive decimal', () {
    expect(parseNav('31.3614'), 313614);
    expect(parseNav('31'), 310000);
    expect(parseNav('0.0001'), 1);
    expect(parseNav('1.00005'), 10001);
    expect(parseNav('1.00004999'), 10000);
    expect(parseNav('99999999.9999'), 999999999999);
    for (final bad in [
      '', 'N.A.', '-', '0', '0.0000', '0.00001', '-1', '+1', '1e5', '.5', '1.',
      '1,000', '1 000', '₹1', '0x10', 'NaN', 'Infinity', '100000000',
      '99999999.99999', '1.1.1', '१', //
    ]) {
      expect(parseNav(bad), isNull, reason: bad);
    }
  });

  group('the rule', () {
    final now = DateTime(2026, 12, 29, 9);
    FundNav nav({int price = 100000, int day = 28}) =>
        (code: '1', name: 'x', priceE4: price, on: DateTime(2026, 12, day));
    KnownPrice known(int day, {int price = 99000, bool fetched = false}) =>
        (priceE4: price, at: DateTime(2026, 12, day, 18), fetched: fetched);

    test('stores a first price and a newer one', () {
      expect(stepFor(nav(), [], now), PriceStep.store);
      expect(stepFor(nav(), [known(27)], now), PriceStep.store);
      expect(
        stepFor(nav(), [known(27, fetched: true), known(20)], now),
        PriceStep.store,
      );
      expect(stepFor(nav(day: 29), [known(28)], now), PriceStep.store);
    });

    test('keeps one typed in for that day or later', () {
      expect(stepFor(nav(), [known(28)], now), PriceStep.keep);
      expect(stepFor(nav(), [known(29)], now), PriceStep.keep);
      expect(stepFor(nav(), [known(29), known(1)], now), PriceStep.keep);
      expect(stepFor(nav(), [known(29, price: 1)], now), PriceStep.keep);
    });

    test('takes a correction of the same day, not an older list', () {
      expect(
        stepFor(nav(), [known(28, price: 100000, fetched: true)], now),
        PriceStep.keep,
      );
      expect(stepFor(nav(), [known(28, fetched: true)], now), PriceStep.store);
      expect(stepFor(nav(), [known(29, fetched: true)], now), PriceStep.keep);
    });

    test('refuses a future day and ten times up or down', () {
      expect(stepFor(nav(day: 30), [], now), PriceStep.refuse);
      for (final (price, step) in [
        (990000, PriceStep.store),
        (990001, PriceStep.refuse),
        (9900, PriceStep.store),
        (9899, PriceStep.refuse),
      ]) {
        expect(stepFor(nav(price: price), [known(27)], now), step);
      }
      // Against the day before, not the wrong price it corrects.
      expect(
        stepFor(nav(), [known(28, price: 1, fetched: true), known(27)], now),
        PriceStep.store,
      );
    });
  });

  test('search needs every word, and finds a code', () {
    final funds = parseNavFile(sample)!.values;
    List<String> found(String q) => [
      for (final f in searchFunds(funds, q)) f.code,
    ];
    expect(found('sample index'), ['100001', '100002']);
    expect(found('INDEX, regular'), ['100002']);
    expect(found('100011'), ['100011']);
    expect(found('sample gold'), isEmpty);
    expect(found('  '), isEmpty);
  });
}
