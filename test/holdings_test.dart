import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/core/money.dart';
import 'package:paisa/domain/balances.dart';
import 'package:paisa/domain/holdings.dart';
import 'package:paisa/domain/models.dart';

void main() {
  TradeEntry entry(TradeType type, int day, int units, int paise) =>
      (type: type, at: DateTime(2026, 12, day), units: units, paise: paise);
  const opening = TradeType.opening, buy = TradeType.buy, sell = TradeType.sell;

  test('a fund worked by hand: four decimals and a partial sale', () {
    // 100.1234 units for ₹5,000.00, then 50.5678 for ₹3,000.00:
    // 150.6912 units for ₹8,000.00.
    final bought = [
      entry(opening, 1, 1001234, 500000),
      entry(buy, 5, 505678, 300000),
    ];
    final before = Position(bought);
    expect((before.units, before.invested), (1506912, 800000));
    // ₹8,000 / 150.6912 = ₹53.08870060...
    expect(perUnit(before.invested, before.units), 530887);

    // 40.0001 sold leave 110.6911, which cost 8,000 x 110.6911 / 150.6912
    // = ₹5,876.4466... The ₹2,500 received does not come into it.
    final after = Position([...bought, entry(sell, 9, 400001, 250000)]);
    expect((after.units, after.invested), (1106911, 587645));
    // At ₹61.2345: 110.6911 x 61.2345 = ₹6,778.1141...
    final value = after.value(612345)!;
    expect(value, 677811);
    // ₹901.66 on ₹5,876.45 is 15.3436...%
    expect(value - after.invested, 90166);
    expect(gainPercent(90166, 587645), 1534);
    expect(gainPercent(-90166, 587645), -1534);
  });

  test('halves round away from zero, once', () {
    // 0.5 units at ₹0.01 is half a paisa.
    expect(Position([entry(buy, 1, 5000, 1)]).value(100), 1);
    // 0.4999 units is just under it.
    expect(Position([entry(buy, 1, 4999, 1)]).value(100), 0);
    expect(gainPercent(-1, 20000), -1); // -0.5 hundredths
  });

  test('many small sales do not round the cost away', () {
    // 3 units for ₹1.00, sold in 29,999 steps of a ten-thousandth. Rounding
    // each time would lose far more than the third of a paisa that is left.
    final p = Position([
      entry(buy, 1, 30000, 100),
      for (var i = 0; i < 20000; i++) entry(sell, 2, 1, 0),
    ]);
    expect((p.units, p.invested), (10000, 33));
  });

  test('very large numbers do not overflow', () {
    // 9,99,99,999.9999 units at ₹9,99,99,999.9999, the most the keypad takes.
    const most = 999999999999;
    expect(Money.tryParseUnits('99999999.9999'), most);
    final p = Position([entry(buy, 1, most, 99999999999999999)]);
    expect(p.invested, 99999999999999999);
    // most² / 10⁶ = 999999999998000000.000001
    expect(p.value(most), 999999999998000000);
    final half = Position([
      entry(buy, 1, most, 99999999999999999),
      entry(sell, 2, most - 1, 1),
    ]);
    expect((half.units, half.invested), (1, 100000)); // ₹1,000 a ten-thousandth
  });

  test('selling all leaves nothing, and a later purchase starts afresh', () {
    final sold = [entry(buy, 1, 30000, 1000), entry(sell, 2, 30000, 900)];
    final p = Position(sold);
    expect((p.units, p.invested, p.value(null)), (0, 0, 0));
    final again = Position([...sold, entry(buy, 3, 10000, 700)]);
    expect((again.units, again.invested), (10000, 700));
  });

  test('no price is no value', () {
    expect(Position([entry(buy, 1, 10000, 100)]).value(null), isNull);
    expect(gainPercent(100, 0), isNull); // bonus shares
  });

  group('refuses', () {
    test('selling more than is held, then or later', () {
      final over = [entry(buy, 1, 10000, 100), entry(sell, 2, 10001, 1)];
      expect(Position(over).problem, contains('More units'));
      // Enough in the end, but not on the day of the sale.
      expect(
        Position([entry(sell, 1, 5000, 1), entry(buy, 2, 10000, 100)]).problem,
        contains('More units'),
      );
      // On one day at one moment, the purchase comes first.
      expect(
        Position([entry(sell, 1, 5000, 1), entry(buy, 1, 5000, 1)]).problem,
        isNull,
      );
    });

    test('a purchase with no units, unless the opening has them', () {
      expect(Position([entry(buy, 1, 0, 100)]).problem, isNotNull);
      final held = Position([
        entry(buy, 3, 0, 5000),
        entry(opening, 5, 20000, 9000),
      ]);
      expect(held.problem, isNull);
      expect((held.units, held.invested), (20000, 9000));
    });
  });

  test('the opening holds everything up to its moment', () {
    final p = Position([
      entry(buy, 4, 10000, 500),
      entry(sell, 5, 99999, 500), // at the same moment
      entry(opening, 5, 20000, 9000),
      entry(buy, 6, 10000, 1000),
    ]);
    expect((p.units, p.invested, p.problem), (30000, 10000, null));
  });

  test('several holdings: those without a price are named, not valued', () {
    final sum = HoldingsSum([
      (name: 'A', units: 1, invested: 1000, value: 1500),
      (name: 'B', units: 1, invested: 9000, value: null),
      (name: 'Sold', units: 0, invested: 0, value: 0),
    ]);
    expect((sum.count, sum.value, sum.gain), (2, 1500, 500));
    expect(sum.unpriced, ['B']);
    final none = HoldingsSum(const []);
    expect((none.value, none.gain), (null, null));

    final total = CombinedTotal([
      (
        name: 'Rainy day',
        kind: AccountKind.savings,
        isArchived: false,
        paise: 100,
      ),
    ], holdings: sum);
    expect((total.total, total.investments), (1600, 1500));
    expect(total.leftOut, ['B (no price yet)']);
    expect(CombinedTotal(const [], holdings: none).total, isNull);
    expect(CombinedTotal(const [], holdings: sum).total, 1500);
  });

  test('units, prices and percentages as text, and back', () {
    expect(Money.units(12345000), '1,234.5');
    expect(Money.units(1000000000), '1,00,000');
    expect(Money.units(1), '0.0001');
    expect(Money.price(1234567), '₹123.4567');
    expect(Money.price(1230000), '₹123.00');
    expect(Money.price(1235000), '₹123.50');
    expect(Money.signed(120000), '+₹1,200.00');
    expect(Money.signed(-120000), '-₹1,200.00');
    expect(Money.signed(0), '₹0.00');
    expect(Money.percent(909), '+9.09%');
    expect(Money.percent(-5), '-0.05%');
    expect(Money.percent(12345678), '+1,23,456.78%');
    expect(Money.tryParseUnits('1,234.5'), 12345000);
    expect(Money.tryParseUnits('.0001'), 1);
    for (final bad in ['', '.', '1.23456', '1.2.3', '-1', '123456789']) {
      expect(Money.tryParseUnits(bad), isNull, reason: bad);
    }
    expect(Money.tryParse('1.234'), isNull);
    expect(Money.keypadPress('1.234', '5', decimals: 4), '1.2345');
    expect(Money.keypadPress('1.2345', '6', decimals: 4), '1.2345');
    expect(Money.keypadPress('1.23', '4'), '1.23');
  });
}
