import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/core/period.dart';
import 'package:paisa/domain/balances.dart';
import 'package:paisa/domain/models.dart';

Dated on(int month, int day, int paise, {int hour = 9}) =>
    (at: DateTime(2026, month, day, hour), paise: paise);

void main() {
  group('two months worked by hand', () {
    // ₹1,00,000.00 set on 1 Nov at 10:00; the salary day is the 28th.
    final points = [on(11, 1, 10000000, hour: 10)];
    final moves = [
      on(10, 30, -99900), //    before the point, already in it
      on(11, 5, -120050), //    98,799.50
      on(11, 27, 2000000), // 1,18,799.50, the last day of a period
      on(11, 28, -80000), //  1,17,999.50, the first of the next
      on(12, 10, 34525), //   1,18,344.75
      on(12, 29, -500000), // 1,13,344.75, a third period
    ];
    const after = [null, 9879950, 11879950, 11799950, 11834475, 11334475];

    test('the balance after each entry, and today', () {
      final lines = balanceHistory(points, moves);
      expect(lines.map((l) => (l.isPoint, l.index)), [
        (false, 0),
        (true, 0),
        for (var i = 1; i < 6; i++) (false, i),
      ]);
      expect([
        for (final l in lines)
          if (!l.isPoint) l.balance,
      ], after);
      expect(balanceOf(points, moves), 11334475);
    });

    test('it carries over the salary day instead of starting again', () {
      final periods = {for (final m in moves) Period.containing(m.at, 28).key};
      expect(periods, ['2026-11', '2026-12', '2027-01']);
      for (var n = 1; n < moves.length; n++) {
        expect(balanceOf(points, moves.sublist(0, n + 1)), after[n]);
      }
    });

    test('the order the rows come in does not matter', () {
      expect(balanceOf(points, moves.reversed.toList()), 11334475);
    });
  });

  test('without a point there is no balance, whatever the entries', () {
    expect(balanceOf([], [on(11, 1, 500)]), isNull);
    expect(balanceOf([], []), isNull);
    expect(balanceOf([on(11, 1, 0)], []), 0);
  });

  test('an entry at the same moment as a point is already in it', () {
    final point = on(11, 1, 1000);
    expect(balanceOf([point], [on(11, 1, -300)]), 1000);
    final next = (at: point.at.add(const Duration(seconds: 1)), paise: -300);
    expect(balanceOf([point], [next]), 700);
  });

  test('a later point wins; entries before it keep the earlier one', () {
    final points = [on(11, 10, 5000), on(11, 1, 1000)];
    final moves = [on(11, 5, -100), on(11, 12, -200)];
    expect(balanceHistory(points, moves).map((l) => l.balance), [
      1000,
      900,
      5000,
      4800,
    ]);
    // Of two set at one moment, the one set last.
    expect(balanceOf([on(11, 1, 1), on(11, 1, 2)], []), 2);
  });

  group('the bank\'s own figure', () {
    final points = [on(11, 1, 1000)];
    final moves = [on(11, 5, 500), on(11, 6, -200)];

    test('nothing to say when it agrees at that moment', () {
      expect(bankDifference(points, moves, [on(11, 5, 1500)]), isNull);
      expect(bankDifference(points, moves, []), isNull);
    });

    test('says what both had when it differs', () {
      expect(bankDifference(points, moves, [on(11, 5, 1700)]), (
        at: DateTime(2026, 11, 5, 9),
        stated: 1700,
        computed: 1500,
      ));
      // Only the newest counts.
      expect(
        bankDifference(points, moves, [on(11, 6, 1300), on(11, 5, 9)]),
        isNull,
      );
    });

    test('with no balance yet it is still offered', () {
      expect(bankDifference([], moves, [on(11, 5, 1500)])!.computed, isNull);
    });

    test('a balance set at or after it settles it', () {
      for (final hour in [9, 10]) {
        expect(
          bankDifference(
            [...points, on(11, 5, 1, hour: hour)],
            moves,
            [on(11, 5, 1700)],
          ),
          isNull,
        );
      }
    });
  });

  test('what is left of a salary', () {
    expect(leftThisMonth(10000, 2500, (into: 0, out: 0)), 7500);
    expect(leftThisMonth(10000, 2500, (into: 300, out: 4000)), 3800);
    expect(leftThisMonth(1000, 900, (into: 0, out: 200)), -100);
    expect(leftThisMonth(null, 900, (into: 0, out: 200)), isNull);
  });

  group('the combined total', () {
    AccountFigure figure(
      String name,
      int? paise, {
      AccountKind kind = AccountKind.savings,
      bool isArchived = false,
    }) => (name: name, kind: kind, isArchived: isArchived, paise: paise);

    test('adds both kinds and names everything it leaves out', () {
      final sum = CombinedTotal([
        figure('Pay', 3000, kind: AccountKind.salary),
        figure('Pay 2', -500, kind: AccountKind.salary),
        figure('Pay 3', null, kind: AccountKind.salary),
        figure('Rainy', 10000),
        figure('Trip', null),
        figure('Old', 7777, isArchived: true),
      ]);
      expect(sum.savings, 10000);
      expect(sum.left, 2500);
      expect(sum.total, 12500);
      expect(sum.leftOut, [
        'Pay 3 (no salary set)',
        'Trip (no balance yet)',
        'Old (archived)',
      ]);
    });

    test('with nothing known it is unknown, not zero', () {
      expect(CombinedTotal([figure('Trip', null)]).total, isNull);
      expect(CombinedTotal([figure('Trip', 0)]).total, 0);
    });
  });
}
