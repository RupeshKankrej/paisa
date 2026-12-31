enum TransactionType { debit, credit }

/// SPEC 5.20: salary works month to month; savings is not measured against it.
enum AccountKind { salary, savings }

enum HoldingKind { fund, stock }

/// SPEC 5.22: [opening] is what was held when the user started, apart from the
/// purchases and sales that follow it.
enum TradeType { opening, buy, sell }

enum CategoryType { expense, income }

enum TransactionSource { sms, manual, share, email }

enum IngestStatus { parsed, ignored, failed }

/// SPEC 5.31: what became of something the user thought of buying.
enum WishState { waiting, bought, skipped }

enum Bank { hdfc }

enum ExpenseFilter {
  all,
  expenses,
  income,
  uncategorised;

  bool matches(TransactionType type, int? categoryId) => switch (this) {
    all => true,
    expenses => type == TransactionType.debit,
    income => type == TransactionType.credit,
    uncategorised => categoryId == null,
  };
}
