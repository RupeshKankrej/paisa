import '../core/period.dart';
import '../domain/balances.dart';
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
TransferTotals transferTotals(Iterable<Transfer> transfers, int? account) {
  var (into, out) = (0, 0);
  for (final t in transfersOf(transfers, account)) {
    final effect = t.effectOn(account!);
    effect < 0 ? out -= effect : into += effect;
  }
  return (into: into, out: out);
}

/// Everything that makes up a savings account's balance (SPEC 5.21).
class Ledger {
  /// The three lists may hold other accounts' rows too.
  Ledger(
    this.account,
    Iterable<TransactionRow> rows,
    Iterable<Transfer> transfers,
    Iterable<BalancePoint> points,
  ) : _moves = [
        ...rows.where((r) => r.accountId == account.id),
        ...transfersOf(transfers, account.id),
      ],
      _points = [...points.where((p) => p.accountId == account.id)];

  final Account account;
  final List<Object> _moves; // transactions, then transfers
  final List<BalancePoint> _points;

  late final List<Dated> _datedPoints = [
    for (final p in _points) (at: p.at, paise: p.amountPaise),
  ];
  late final List<Dated> _datedMoves = [
    for (final m in _moves)
      switch (m) {
        final Transfer t => (at: t.occurredAt, paise: t.effectOn(account.id)),
        final TransactionRow r => (at: r.occurredAt, paise: r.effect),
        _ => throw StateError('Not a move: $m'),
      },
  ];

  /// Newest first. Each entry is a [TransactionRow], [Transfer] or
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
