import 'package:flutter/material.dart' show Color;
import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/core/period.dart';
import 'package:paisa/core/theme/tokens.dart';
import 'package:paisa/domain/bills.dart';
import 'package:paisa/domain/safe_to_spend.dart';

void main() {
  BillSchedule bill({
    int day = 5,
    DateTime? starts,
    int? instalments,
    Map<String, bool> settled = const {},
    bool archived = false,
  }) => BillSchedule(
    dueDay: day,
    startsOn: starts ?? DateTime(2026, 12, 1),
    instalments: instalments,
    settled: settled,
    isArchived: archived,
  );

  group('due months', () {
    test('the first is on or after the day it starts', () {
      expect(bill(starts: DateTime(2026, 12, 5, 18)).firstMonth, '2026-12');
      expect(bill(starts: DateTime(2026, 12, 6)).firstMonth, '2027-01');
    });

    test('a short month is due on its last day', () {
      expect(bill(day: 31).dueIn('2027-02'), DateTime(2027, 2, 28));
      expect(bill(day: 31).dueIn('2028-02'), DateTime(2028, 2, 29));
      expect(bill(day: 31).dueIn('2027-01'), DateTime(2027, 1, 31));
    });

    test('overdue ones count, and one due on the end does not', () {
      final b = bill(day: 28, settled: {'2027-01': true});
      expect(b.unpaidBefore(DateTime(2027, 2, 28)), ['2026-12']);
      expect(b.unpaidBefore(DateTime(2027, 3, 1)), ['2026-12', '2027-02']);
    });

    test('a loan ends, and only a payment lowers it', () {
      final end = DateTime(2030);
      final b = bill(instalments: 3, settled: {'2026-12': true});
      expect(b.instalmentsLeft, 2);
      expect(b.unpaidBefore(end), ['2027-01', '2027-02']);
      final skipped = bill(
        instalments: 3,
        settled: {'2026-12': true, '2027-01': false},
      );
      expect(skipped.instalmentsLeft, 2);
      expect(skipped.unpaidBefore(end), ['2027-02', '2027-03']);
      final done = bill(instalments: 1, settled: {'2026-12': true});
      expect(done.isFinished, isTrue);
      expect(done.nextMonth, isNull);
    });

    test('an archived one has nothing due', () {
      expect(bill(archived: true).unpaidBefore(DateTime(2030)), isEmpty);
    });

    test('a payment fits from 10 days before to the day before the next', () {
      final b = bill();
      expect(b.covers('2027-01', DateTime(2026, 12, 25, 23)), isFalse);
      expect(b.covers('2027-01', DateTime(2026, 12, 26)), isTrue);
      expect(b.covers('2027-01', DateTime(2027, 2, 4, 23)), isTrue);
      expect(b.covers('2027-01', DateTime(2027, 2, 5)), isFalse);
      // Of two that fit, the oldest.
      expect(b.monthFor(DateTime(2026, 12, 28)), '2026-12');
      expect(
        bill(settled: {'2026-12': true}).monthFor(DateTime(2026, 12, 28)),
        '2027-01',
      );
      expect(
        bill(settled: {'2026-12': true}).monthFor(DateTime(2026, 12, 25)),
        isNull,
      );
    });

    test('a new due day brings back no old month', () {
      // Added on the 10th for the 5th, so January was never due.
      final b = bill(starts: DateTime(2027, 1, 10), settled: {'2027-02': true});
      final start = b.startForDay(DateTime(2027, 2, 20));
      final moved = bill(day: 15, starts: start, settled: b.settled);
      expect(moved.nextMonth, '2027-03');
      // Not begun yet: a wrong day put right the same day counts at once.
      final fresh = bill(starts: DateTime(2027, 1, 10));
      expect(fresh.startForDay(DateTime(2027, 1, 10)), DateTime(2027, 1, 10));
    });
  });

  test('payees match without case or punctuation, never when unknown', () {
    expect(samePayee('SAMPLE LANDLORD', 'Sample-Landlord.'), isTrue);
    expect(samePayee('SAMPLE LANDLORD', 'SAMPLE LANDLADY'), isFalse);
    expect(samePayee(null, null), isFalse);
    expect(samePayee('--', '..'), isFalse);
  });

  test('billFit', () {
    BillFit fit(bool payee, bool amount, bool varies) =>
        billFit(byPayee: payee, sameAmount: amount, varies: varies);
    expect(fit(true, true, false), BillFit.yes);
    expect(fit(true, false, true), BillFit.yes);
    expect(fit(true, false, false), BillFit.no);
    expect(fit(false, true, false), BillFit.ask);
    expect(fit(false, true, true), BillFit.ask);
    expect(fit(false, false, true), BillFit.no);
  });

  group('safe to spend', () {
    final period = Period.forMonthKey('2027-01', 28); // 28 Dec to 27 Jan
    SafeToSpend? sums(DateTime today, {int? left = 7765433, int? aside = 0}) =>
        safeToSpend(left: left, setAside: aside, period: period, today: today);

    test('today counts, and a day is a whole rupee rounded down', () {
      final s = sums(DateTime(2027, 1, 8, 23, 59), aside: 3250000)!;
      expect((s.safe, s.days, s.aDay), (4515433, 20, 225700));
      final last = sums(DateTime(2027, 1, 27), left: 199, aside: 0)!;
      expect((last.days, last.aDay), (1, 100));
    });

    test('nothing for another period, no salary or nothing planned', () {
      expect(sums(DateTime(2026, 12, 27, 23)), isNull);
      expect(sums(DateTime(2026, 12, 28)), isNotNull);
      expect(sums(DateTime(2027, 1, 28)), isNull);
      expect(sums(DateTime(2027, 1, 8), left: null), isNull);
      expect(sums(DateTime(2027, 1, 8), aside: null), isNull);
    });

    test('short has no daily amount, and exactly nothing left has', () {
      final today = DateTime(2027, 1, 8);
      expect(sums(today, left: 100, aside: 101)!.aDay, isNull);
      expect(sums(today, left: 100, aside: 100)!.aDay, 0);
    });
  });

  test('the set aside colour is at least 3:1 on the page', () {
    double contrast(Color a, Color b) {
      final (x, y) = (a.computeLuminance(), b.computeLuminance());
      return ((x > y ? x : y) + 0.05) / ((x > y ? y : x) + 0.05);
    }

    for (final p in [AppPalette.light, AppPalette.dark]) {
      expect(contrast(p.setAside, p.bg), greaterThanOrEqualTo(3));
    }
  });
}
