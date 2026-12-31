import 'package:flutter_test/flutter_test.dart';
import 'package:paisa/core/period.dart';
import 'package:paisa/domain/buy_check.dart';
import 'package:paisa/domain/safe_to_spend.dart';

/// The rules of SPEC 5.31, worked by hand on both sides of each limit. Salary
/// 50,000 from the 28th; on 11 January 5,000 is spent and 10,000 of rent is to
/// pay, so 35,000 is safe over 17 days. Amounts in paise.
void main() {
  const now = SafeToSpend(left: 4500000, setAside: 1000000, days: 17);
  final period = Period.forMonthKey('2027-01', 28);
  final today = DateTime(2027, 1, 11, 9);

  BuyCheck check(
    int price, {
    bool need = false,
    int? whole,
    int? left,
    bool slept = false,
    int sleepFrom = defaultSleepFrom,
    SafeToSpend money = now,
    int goals = 0,
  }) => BuyCheck(
    price: price,
    isNeed: need,
    now: money,
    goalsAside: goals,
    wholeLimit: whole,
    limitLeft: left,
    slept: slept,
    sleepFrom: sleepFrom,
  );

  void expectRule(BuyCheck c, BuyRule rule, String reason, [DateTime? ask]) {
    expect(c.rule, rule);
    expect(c.reason('Shopping'), reason);
    expect(c.askOn(period, today), ask);
  }

  test('1: more than is safe to spend is Not now', () {
    expect(BuyRule.overSafe.answer, BuyAnswer.notNow);
    for (final need in [true, false]) {
      expectRule(
        check(3500001, need: need),
        BuyRule.overSafe,
        '₹0.01 more than is safe to spend',
      );
    }
    expectRule(
      check(3500000, need: true),
      BuyRule.none,
      'It fits what is safe to spend',
    );
    // Already short by 500: even a little is more.
    expectRule(
      check(
        10000,
        need: true,
        money: const SafeToSpend(left: 950000, setAside: 1000000, days: 17),
      ),
      BuyRule.overSafe,
      '₹600 more than is safe to spend',
    );
  });

  test('1: what would fit without the goals is Wait, and names the goal', () {
    expect(BuyRule.delaysGoal.answer, BuyAnswer.wait);
    // 4,000 of the 10,000 set aside is for goals: 39,000 without them.
    for (final need in [true, false]) {
      expectRule(
        check(3500001, need: need, goals: 400000),
        BuyRule.delaysGoal,
        'It would delay your goals',
      );
    }
    final most = check(3900000, goals: 400000);
    expect(most.reason('', ['Goa trip']), 'It would delay Goa trip');
    expect(most.rule, BuyRule.delaysGoal);
    expectRule(
      check(3900001, goals: 400000),
      BuyRule.overSafe,
      '₹4,000.01 more than is safe to spend',
    );
    expect(check(3500000, need: true, goals: 400000).rule, BuyRule.none);
  });

  test('2: past the category limit is Wait, dated only if it could fit', () {
    expect(BuyRule.overLimit.answer, BuyAnswer.wait);
    expect(BuyRule.overWholeLimit.answer, BuyAnswer.wait);
    // 7,000 for Shopping, 1,500 of it spent.
    BuyCheck shop(int price) =>
        check(price, need: true, whole: 700000, left: 550000);
    expect(shop(550000).rule, BuyRule.none);
    expectRule(
      shop(550001),
      BuyRule.overLimit,
      '₹0.01 past your Shopping limit',
      DateTime(2027, 1, 28),
    );
    expect(shop(700000).rule, BuyRule.overLimit);
    expectRule(
      shop(700001),
      BuyRule.overWholeLimit,
      'More than your whole Shopping limit',
    );
    // The first rule still comes first.
    expect(shop(3500001).rule, BuyRule.overSafe);
  });

  test('3: a quarter off the daily amount is Wait, for a want', () {
    expect(BuyRule.dailyAmount.answer, BuyAnswer.wait);
    expectRule(
      check(875000),
      BuyRule.dailyAmount,
      'It takes 25% off what you can spend a day',
      DateTime(2027, 1, 28),
    );
    expect(check(874999).rule, BuyRule.bigWant);
    expect(check(874999).dailyDrop, 24);
    expect(check(875000, need: true).rule, BuyRule.none);
    expect(check(875000, slept: true).rule, BuyRule.dailyAmount);
    // 26,250 over 17 days, down from 2,058.
    expect((now.aDay, check(875000).after.aDay), (205800, 154400));
  });

  test("4: a want from the user's amount is slept on, once", () {
    expect(BuyRule.bigWant.answer, BuyAnswer.sleepOnIt);
    expectRule(
      check(200000),
      BuyRule.bigWant,
      'It is a want of ₹2,000 or more',
      DateTime(2027, 1, 12),
    );
    expect(check(199999).rule, BuyRule.none);
    expect(check(200000, need: true).rule, BuyRule.none);
    expect(check(200000, slept: true).rule, BuyRule.none);
    expect(check(200000, sleepFrom: 200001).rule, BuyRule.none);
    expect(check(1, sleepFrom: 0).rule, BuyRule.bigWant);
  });

  test('5: none of these is Go ahead', () {
    expect(BuyRule.none.answer, BuyAnswer.goAhead);
    expectRule(check(100), BuyRule.none, 'It fits what is safe to spend');
  });

  test('days of salary, to one decimal', () {
    // 50,000 is 1,666.67 a day.
    expect(daysOfSalary(500000, 5000000), '3.0 days of salary');
    expect(daysOfSalary(575000, 5000000), '3.5 days of salary'); // 3.45
    expect(daysOfSalary(574999, 5000000), '3.4 days of salary');
    expect(daysOfSalary(8333, 5000000), 'Under 0.1 days of salary');
    // The most the price field takes.
    expect(
      daysOfSalary(99999999999999999, 5000000),
      startsWith('600000000000.0'),
    );
  });

  test('the name of a shared product is its first line, link and all', () {
    expect(
      wishName('\n  Sample Headphones \nhttps://shop.example/1'),
      'Sample Headphones',
    );
    expect(wishName('https://shop.example/1'), 'https://shop.example/1');
    expect(wishName(' \n '), isNull);
    expect(wishName('🎧' * 101), '${'🎧' * 100}…');
  });

  test('a reminder names the item and no amount', () {
    for (final (name, text) in [
      ('Headphones', 'Headphones'),
      ('Headphones ₹2,999.00 only', 'Headphones only'),
      ('Buy Rs. 1,499/- kettle', 'Buy kettle'),
      ('Lamp for INR 500', 'Lamp for'),
      ('Pan 799 rupees', 'Pan'),
      ('iPhone 17 case', 'iPhone 17 case'),
      ('₹2,999', 'Something on your waiting list'),
    ]) {
      expect(reminderText(name), text);
    }
  });
}
