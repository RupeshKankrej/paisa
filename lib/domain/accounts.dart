import 'models.dart';

const salaryAccountName = 'Salary account';

/// What a new account of each kind starts with.
const accountDefaults = {
  AccountKind.salary: (emoji: '💼', color: 0xFF5AA9F5),
  AccountKind.savings: (emoji: '🏦', color: 0xFF4CC38A),
};

String kindLabel(AccountKind kind) =>
    kind == AccountKind.salary ? 'Salary' : 'Savings';

/// Whether a message or row from [otherBank] with the same last 4 digits is
/// this account's. Accounts made in the app name no bank, so they match any.
bool sameBank(Bank? bank, Bank? otherBank) =>
    bank == null || otherBank == null || bank == otherBank;

/// 'Salary · A/c 0000'.
String accountDetail(AccountKind kind, String? last4) =>
    [kindLabel(kind), if (last4 != null) 'A/c $last4'].join(' · ');
