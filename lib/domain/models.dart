enum TransactionType { debit, credit }

/// SPEC 5.20: salary works month to month; savings is not measured against it.
enum AccountKind { salary, savings }

enum CategoryType { expense, income }

enum TransactionSource { sms, manual, share }

enum IngestStatus { parsed, ignored, failed }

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
