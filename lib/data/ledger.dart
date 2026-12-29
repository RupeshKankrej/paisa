import '../core/period.dart';
import '../domain/balances.dart';
import '../domain/fund_prices.dart';
import '../domain/holdings.dart';
import '../domain/models.dart';
import '../domain/parser/parser.dart';
import 'database.dart';

List<Transfer> transfersOf(Iterable<Transfer> transfers, int? account) => [
  for (final t in transfers)
    if (t.fromAccount == account || t.toAccount == account) t,
];

List<Transfer> transfersIn(Iterable<Transfer> transfers, Period period) => [
  for (final t in transfers)
    if (!t.occurredAt.isBefore(period.start) &&
        t.occurredAt.isBefore(period.end))
      t,
];

/// What [transfers] brought into [account] and took out of it.
MovedTotals transferTotals(Iterable<Transfer> transfers, int? account) {
  var (into, out) = (0, 0);
  for (final t in transfersOf(transfers, account)) {
    final effect = t.effectOn(account!);
    effect < 0 ? out -= effect : into += effect;
  }
  return (into: into, out: out);
}

List<Trade> tradesOf(Iterable<Trade> trades, int? account) => [
  for (final t in trades)
    if (account != null && t.accountId == account) t,
];

List<Trade> tradesIn(Iterable<Trade> trades, Period period) => [
  for (final t in trades)
    if (!t.occurredAt.isBefore(period.start) &&
        t.occurredAt.isBefore(period.end))
      t,
];

/// What sales among [trades] brought into [account] and purchases took out.
MovedTotals tradeTotals(Iterable<Trade> trades, int? account) {
  var (into, out) = (0, 0);
  for (final t in tradesOf(trades, account)) {
    t.effect < 0 ? out -= t.effect : into += t.effect;
  }
  return (into: into, out: out);
}

/// Everything that lowers or raises what is left in [account] without being
/// spending or income.
MovedTotals movedTotals(
  Iterable<Transfer> transfers,
  Iterable<Trade> trades,
  int? account,
) => addMoved(transferTotals(transfers, account), tradeTotals(trades, account));

/// A holding with its history and what that comes to (SPEC 5.22).
class HoldingFigures {
  /// The lists may hold other holdings' too.
  HoldingFigures(
    this.holding,
    Iterable<Trade> trades,
    Iterable<HoldingPrice> prices,
  ) : trades = [...trades.where((t) => t.holdingId == holding.id)],
      prices = [...prices.where((p) => p.holdingId == holding.id)]
        ..sort((a, b) {
          final byDay = dayOnly(b.at).compareTo(dayOnly(a.at));
          if (byDay != 0) return byDay;
          // What the user typed for a day beats what was fetched for it.
          if (a.isFetched != b.isFetched) return a.isFetched ? 1 : -1;
          final byTime = b.at.compareTo(a.at);
          return byTime != 0 ? byTime : b.id.compareTo(a.id);
        });

  final Holding holding;
  final List<Trade> trades;

  /// The newest first.
  final List<HoldingPrice> prices;

  late final position = Position(trades.map((t) => t.entry));

  /// Null until there is one.
  HoldingPrice? get price => prices.firstOrNull;

  /// Null without a price, and then in no total.
  late final int? value = position.value(price?.priceE4);
  int? get gain => value == null ? null : value! - position.invested;

  Trade? get opening =>
      trades.where((t) => t.type == TradeType.opening).firstOrNull;
}

extension HoldingsOf on AppDatabase {
  Future<List<HoldingFigures>> holdingFigures() async {
    final (all, prices) = (
      await watchTrades().first,
      await watchHoldingPrices().first,
    );
    return [
      for (final h in await watchHoldings().first)
        HoldingFigures(h, all, prices),
    ];
  }
}

HoldingsSum sumOf(Iterable<HoldingFigures> holdings) => HoldingsSum([
  for (final h in holdings)
    (
      name: h.holding.name,
      units: h.position.units,
      invested: h.position.invested,
      value: h.value,
    ),
]);

/// Everything that makes up a savings account's balance (SPEC 5.21).
class Ledger {
  /// The lists may hold other accounts' rows too.
  Ledger(
    this.account,
    Iterable<TransactionRow> rows,
    Iterable<Transfer> transfers,
    Iterable<Trade> trades,
    Iterable<BalancePoint> points,
  ) : _moves = [
        ...rows.where((r) => r.accountId == account.id),
        ...transfersOf(transfers, account.id),
        ...tradesOf(trades, account.id),
      ],
      _points = [...points.where((p) => p.accountId == account.id)];

  final Account account;
  final List<Object> _moves; // transactions, transfers, trades
  final List<BalancePoint> _points;

  late final List<Dated> _datedPoints = [
    for (final p in _points) (at: p.at, paise: p.amountPaise),
  ];
  late final List<Dated> _datedMoves = [
    for (final m in _moves)
      switch (m) {
        final Transfer t => (at: t.occurredAt, paise: t.effectOn(account.id)),
        final Trade t => (at: t.occurredAt, paise: t.effect),
        final TransactionRow r => (at: r.occurredAt, paise: r.effect),
        _ => throw StateError('Not a move: $m'),
      },
  ];

  /// Newest first. Each entry is a [TransactionRow], [Transfer], [Trade] or
  /// [BalancePoint], with the balance after it.
  late final List<({Object entry, DateTime at, int? balance})> entries = [
    for (final line in balanceHistory(_datedPoints, _datedMoves).reversed)
      line.isPoint
          ? (
              entry: _points[line.index],
              at: _points[line.index].at,
              balance: line.balance,
            )
          : (
              entry: _moves[line.index],
              at: _datedMoves[line.index].at,
              balance: line.balance,
            ),
  ];

  /// Null until the user has said what the account holds.
  int? get balance => entries.firstOrNull?.balance;

  /// The bank's own latest figure, where it is not Paisa's.
  late final bank = bankDifference(_datedPoints, _datedMoves, [
    for (final (i, m) in _moves.indexed)
      if (_statedBalance(switch (m) {
            final TransactionRow r => r,
            final Transfer t =>
              t.fromAccount == account.id ? t.fromRow : t.toRow,
            final Trade t => t.row,
            _ => null,
          })
          case final paise?)
        // A joined message's own time can be just before its transfer's.
        (at: _datedMoves[i].at, paise: paise),
  ]);

  // Only of a message that names this account: one that matched no account
  // lands in the default one, and its balance is another account's.
  int? _statedBalance(TransactionRow? row) {
    final (text, bank) = (row?.rawText, row?.bank);
    if (text == null || bank == null || account.last4 == null) return null;
    if (row!.accountLast4 != account.last4 ||
        !text.toLowerCase().contains('bal')) {
      return null;
    }
    return parseMessage(normaliseMessage(text), bank)?.balancePaise;
  }
}
