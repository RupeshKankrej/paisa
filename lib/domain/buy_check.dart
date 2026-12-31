import '../core/money.dart';
import '../core/period.dart';
import 'safe_to_spend.dart';

enum BuyAnswer { notNow, wait, sleepOnIt, goAhead }

/// The rules of SPEC 5.31, in the order they are tried.
enum BuyRule {
  overSafe(BuyAnswer.notNow),
  delaysGoal(BuyAnswer.wait),
  overLimit(BuyAnswer.wait),
  overWholeLimit(BuyAnswer.wait),
  dailyAmount(BuyAnswer.wait),
  bigWant(BuyAnswer.sleepOnIt),
  none(BuyAnswer.goAhead);

  const BuyRule(this.answer);
  final BuyAnswer answer;
}

const defaultWishEmoji = '🛍️';

/// From what price a want is slept on, until the user sets another.
const defaultSleepFrom = 200000;

/// Whether something fits the money (SPEC 5.31). It knows nothing of whether
/// the price is fair or the thing any good.
class BuyCheck {
  const BuyCheck({
    required this.price,
    required this.isNeed,
    required this.now,
    this.goalsAside = 0,
    this.limitLeft,
    this.wholeLimit,
    this.sleepFrom = defaultSleepFrom,
    this.slept = false,
  });

  final int price;
  final bool isNeed;
  final SafeToSpend now;

  /// The part of what is set aside that is for goals.
  final int goalsAside;

  /// What is left of the category's limit, and all of it; null without one.
  final int? limitLeft;
  final int? wholeLimit;
  final int sleepFrom;

  /// On the waiting list since an earlier day: it is not put off again only for
  /// its price, or a big want would never get another answer.
  final bool slept;

  SafeToSpend get after => SafeToSpend(
    left: now.left - price,
    setAside: now.setAside,
    days: now.days,
  );

  int? get limitAfter => limitLeft == null ? null : limitLeft! - price;

  bool get fitsSafe => price <= now.safe;

  /// Whether it would fit without this period's goals, so with bills and trips
  /// still covered.
  bool get fitsWithoutGoals => price <= now.safe + goalsAside;
  bool get fitsLimit => limitLeft == null || price <= limitLeft!;

  /// Whether the daily amount falls by a quarter or more. The days are the same
  /// before and after, so the price against safe to spend tells it exactly.
  bool get cutsDaily => now.safe <= 0 || price * 4 >= now.safe;

  bool get isBigWant => !isNeed && price >= sleepFrom;

  /// By how much the daily amount falls, rounded down; null once it is gone.
  int? get dailyDrop =>
      now.safe <= 0 || !fitsSafe ? null : price * 100 ~/ now.safe;

  BuyRule get rule {
    if (!fitsSafe) {
      return fitsWithoutGoals ? BuyRule.delaysGoal : BuyRule.overSafe;
    }
    if (!fitsLimit) {
      return price > wholeLimit! ? BuyRule.overWholeLimit : BuyRule.overLimit;
    }
    if (!isNeed && cutsDaily) return BuyRule.dailyAmount;
    if (isBigWant && !slept) return BuyRule.bigWant;
    return BuyRule.none;
  }

  /// The first day worth asking again; null when no day is known to help.
  DateTime? askOn(Period period, DateTime today) => switch (rule) {
    BuyRule.overLimit || BuyRule.dailyAmount => period.end,
    BuyRule.bigWant => DateTime(today.year, today.month, today.day + 1),
    BuyRule.overSafe ||
    BuyRule.delaysGoal ||
    BuyRule.overWholeLimit ||
    BuyRule.none => null,
  };

  /// The rule in words. [category] is the one with the limit, and [goals] are
  /// those with something set aside.
  String reason(String category, [List<String> goals = const []]) =>
      switch (rule) {
        BuyRule.overSafe =>
          '${Money.short(price - now.safe)} more than is safe to spend',
        BuyRule.delaysGoal =>
          'It would delay ${goals.length == 1 ? goals.single : 'your goals'}',
        BuyRule.overLimit =>
          '${Money.short(-limitAfter!)} past your $category limit',
        BuyRule.overWholeLimit => 'More than your whole $category limit',
        BuyRule.dailyAmount =>
          'It takes $dailyDrop% off what you can spend a day',
        BuyRule.bigWant => 'It is a want of ${Money.short(sleepFrom)} or more',
        BuyRule.none => 'It fits what is safe to spend',
      };
}

/// '3.4 days of salary', a day being a thirtieth of it.
String daysOfSalary(int price, int salary) {
  // In two steps so that no price can overflow.
  final tenths =
      price ~/ salary * 300 + (price % salary * 300 + salary ~/ 2) ~/ salary;
  return tenths == 0
      ? 'Under 0.1 days of salary'
      : '${tenths ~/ 10}.${tenths % 10} days of salary';
}

/// Longest name taken from a shared text.
const _nameLength = 100;

/// The first line of a shared text that has anything on it. A link in it stays
/// as text. Null when there is nothing.
String? wishName(String text) {
  final line = text
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .firstOrNull;
  if (line == null || line.runes.length <= _nameLength) return line;
  return '${String.fromCharCodes(line.runes.take(_nameLength)).trim()}…';
}

final _amounts = RegExp(
  r'(₹|\bRs\.?|\bINR)\s*\d[\d,.]*(/-)?|\d[\d,.]*\s*(₹|/-|\bRs\b|\bINR\b|\brupees\b)',
  caseSensitive: false,
);

/// A reminder's text: the item, and no amount, though a shared name can have
/// one in it.
String reminderText(String name) {
  final plain = name
      .replaceAll(_amounts, '')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  return plain.isEmpty ? 'Something on your waiting list' : plain;
}
