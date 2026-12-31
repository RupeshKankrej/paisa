import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/amount_dialog.dart';
import '../../app/glass.dart';
import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/period.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/providers.dart';
import '../../domain/budget.dart';
import '../../domain/buy_check.dart';
import '../../domain/goals.dart';
import '../../domain/models.dart';
import '../budgets/category_edit_sheet.dart';
import '../budgets/category_picker.dart';
import '../expenses/transaction_sheet.dart';
import '../goals/goal_sheet.dart';
import '../settings/account_picker.dart';

/// What was done in the sheet, to say so once it has closed.
typedef _Done = ({String text, Future<void> Function()? undo});

/// Checks something against [account]'s money (SPEC 5.31), or [wish] from the
/// waiting list again, with today's figures.
Future<void> openBuyCheck(
  BuildContext context,
  WidgetRef ref, {
  required int account,
  Wish? wish,
}) async {
  final open = ref.read(buySheetOpenProvider.notifier);
  if (open.state && wish == null) return;
  open.state = true;
  final messenger = ScaffoldMessenger.of(context);
  final done = await showAppSheet<_Done>(
    context,
    useSafeArea: true,
    builder: (_) => _BuySheet(account, wish),
  ).whenComplete(() => open.state = false);
  if (done == null || !messenger.mounted) return;
  messenger
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(
        content: Text(done.text),
        duration: const Duration(seconds: 5),
        persist: false, // an action otherwise keeps it up indefinitely
        action: switch (done.undo) {
          final undo? => SnackBarAction(label: 'Undo', onPressed: undo),
          null => null,
        },
      ),
    );
}

class _BuySheet extends ConsumerStatefulWidget {
  const _BuySheet(this.account, this.existing);

  final int account;
  final Wish? existing;

  @override
  ConsumerState<_BuySheet> createState() => _BuySheetState();
}

class _BuySheetState extends ConsumerState<_BuySheet> with LookFields {
  final _price = TextEditingController();
  late var _accountId = widget.existing?.accountId ?? widget.account;
  late var _categoryId = widget.existing?.categoryId;
  late var _isNeed = widget.existing?.isNeed ?? false;

  /// Whether the answer is up, not the fields.
  late var _checked = (widget.existing?.pricePaise ?? 0) > 0;
  var _busy = false; // a second tap during the pop would close the page below

  @override
  void initState() {
    super.initState();
    final wish = widget.existing;
    name.text = wish?.name ?? '';
    emoji = wish?.emoji ?? defaultWishEmoji;
    _price.text = (wish?.pricePaise ?? 0) == 0
        ? ''
        : Money.keypadText(wish!.pricePaise);
  }

  @override
  void dispose() {
    _price.dispose();
    super.dispose();
  }

  int get _paise => Money.tryParse(_price.text) ?? 0;

  WishesCompanion get _row => WishesCompanion(
    accountId: Value(_accountId),
    name: Value(name.text.trim()),
    emoji: Value(emoji),
    pricePaise: Value(_paise),
    categoryId: Value(_categoryId),
    isNeed: Value(_isNeed),
  );

  /// Closes the sheet once [action] says what it did, and not when it returns
  /// null or fails.
  Future<void> _run(Future<_Done?> Function(AppDatabase db) action) async {
    if (_busy) return;
    setState(() => _busy = true);
    _Done? done;
    try {
      done = await action(ref.read(databaseProvider));
    } finally {
      if (mounted && done == null) setState(() => _busy = false);
    }
    if (mounted && done != null) Navigator.of(context).pop(done);
  }

  Future<void> _remind(DateTime? askOn, DateTime suggested) => _run((db) async {
    final today = ref.read(nowProvider);
    final day =
        askOn ??
        await showDatePicker(
          context: context,
          helpText: 'Ask me again on',
          initialDate: suggested,
          firstDate: DateTime(today.year, today.month, today.day + 1),
          lastDate: DateTime(2100),
        );
    if (day == null) return null;
    HapticFeedback.mediumImpact();
    // Before saving, as iOS takes no reminder until it is allowed.
    final allowed = await ref.read(reminderPermissionProvider)();
    await db.saveWish(
      _row.copyWith(
        state: const Value(WishState.waiting),
        askOn: Value(DateTime(day.year, day.month, day.day, 12)),
        decidedAt: const Value(null),
      ),
      existing: widget.existing,
    );
    final on = Period.shortDate(day);
    return (
      text: allowed
          ? 'Paisa asks you again on $on'
          : 'On your waiting list for $on. Notifications are off, so look here.',
      undo: null,
    );
  });

  Future<void> _skip() => _run((db) async {
    HapticFeedback.mediumImpact();
    await db.saveWish(
      _row.copyWith(
        state: const Value(WishState.skipped),
        askOn: const Value(null),
        decidedAt: Value(DateTime.now()),
      ),
      existing: widget.existing,
    );
    return (text: 'Skipped. It is on your waiting list.', undo: null);
  });

  /// Bought only once the add sheet has saved it; that also marks it.
  Future<void> _buy() async {
    if (_busy) return;
    final saved = await openTransactionSheet(
      context,
      ref,
      null,
      null,
      null,
      null,
      null,
      null,
      (existing: widget.existing, row: _row),
    );
    if (saved && mounted) Navigator.of(context).pop();
  }

  /// The goal takes the item's place on the waiting list.
  Future<void> _makeGoal(int salary) => _run((db) async {
    final wish = widget.existing;
    final title = name.text.trim();
    final made = await showGoalSheet(
      context,
      account: _accountId,
      name: title,
      emoji: emoji,
      target: _paise,
      planned: proposedPlan(_paise, salary),
    );
    if (made == null) return null;
    if (wish != null) await db.deleteWish(wish.id);
    return (
      text: '$title is a goal now. It is on the Plan page.',
      undo: () => db.transaction(() async {
        await db.deleteGoal(made.id);
        if (wish != null) await db.restoreWish(wish);
      }),
    );
  });

  Future<void> _delete(Wish wish) => _run((db) async {
    await db.deleteWish(wish.id);
    return (text: 'Deleted', undo: () => db.restoreWish(wish));
  });

  Future<void> _pickCategory() async {
    closeEmojiKeyboard();
    final picked = await showCategoryPicker(context, CategoryType.expense);
    // The grid can switch to income, which buys nothing.
    if (picked != null && picked.type == CategoryType.expense && mounted) {
      setState(() => _categoryId = picked.id);
    }
  }

  Future<void> _pickAccount(List<Account> accounts) async {
    closeEmojiKeyboard();
    final picked = await showAccountPicker(
      context,
      accounts: accounts,
      selected: _accountId,
    );
    if (picked != null && mounted) setState(() => _accountId = picked);
  }

  Future<void> _setSalary(Account account) async {
    final result = await showAmountDialog(
      context,
      title: 'Salary for ${account.name}',
      fields: [(label: 'Every month', initial: null, helper: null)],
    );
    if (result?.single case final paise?) {
      await ref.read(databaseProvider).setSalary(account.id, null, paise);
    }
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    final accounts = [
      for (final a in ref.watch(accountsProvider).value ?? const <Account>[])
        if (a.id == _accountId || !a.isArchived) a,
    ];
    final account = accounts.where((a) => a.id == _accountId).firstOrNull;
    final category = (ref.watch(categoriesProvider).value ?? const <Category>[])
        .where((c) => c.id == _categoryId)
        .firstOrNull;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          0,
          16,
          MediaQuery.viewInsetsOf(context).bottom + 16,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 16,
            children: [
              Row(
                children: [
                  SizedBox(
                    width: 48,
                    child: _checked
                        ? IconButton(
                            tooltip: 'Change',
                            icon: const Icon(Icons.edit_outlined),
                            onPressed: () => setState(() => _checked = false),
                          )
                        : null,
                  ),
                  const Expanded(
                    child: Text(
                      'Should I buy it?',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 48,
                    child: existing == null
                        ? null
                        : IconButton(
                            tooltip: 'Delete',
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => _delete(existing),
                          ),
                  ),
                ],
              ),
              if (_checked)
                ..._answer(account, category)
              else
                ..._fields(accounts, account, category),
              Text(
                'Paisa knows whether it fits your money, not whether the price '
                'is fair or the thing is any good.',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _fields(
    List<Account> accounts,
    Account? account,
    Category? category,
  ) {
    Widget value(String text) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 160),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: Theme.of(context).textTheme.bodySmall,
      ),
    );
    return [
      lookRow(
        hint: 'What is it?',
        autofocus: false,
        taken: false,
        withColour: false,
      ),
      TextField(
        key: const Key('buy-price'),
        controller: _price,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[\d.,]'))],
        decoration: InputDecoration(
          hintText: 'Price',
          prefixText: '₹',
          filled: true,
          fillColor: context.palette.surfaceRaised,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(AppRadii.chip),
            borderSide: BorderSide.none,
          ),
        ),
        onTap: closeEmojiKeyboard,
        onChanged: (_) => setState(() {}),
      ),
      Row(
        spacing: 8,
        children: [
          for (final (need, label, detail) in const [
            (false, 'I want it', 'It would be nice'),
            (true, 'I need it', 'I cannot do without'),
          ])
            Expanded(
              child: ChoiceTile(
                label: label,
                detail: detail,
                selected: _isNeed == need,
                onTap: () => setState(() => _isNeed = need),
              ),
            ),
        ],
      ),
      GroupedCard(
        margin: EdgeInsets.zero,
        children: [
          ListTile(
            title: const Text('Category'),
            trailing: value(category?.name ?? 'None'),
            onTap: _pickCategory,
          ),
          if (accounts.length > 1)
            ListTile(
              title: const Text('Account'),
              trailing: value(account?.name ?? ''),
              onTap: () => _pickAccount(accounts),
            ),
        ],
      ),
      FilledButton(
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        onPressed: name.text.trim().isEmpty || _paise == 0
            ? null
            : () {
                closeEmojiKeyboard();
                FocusScope.of(context).unfocus();
                setState(() => _checked = true);
              },
        child: const Text('Check'),
      ),
    ];
  }

  List<Widget> _answer(Account? account, Category? category) {
    final money = ref.watch(buyMoneyProvider(_accountId));
    final sleepFrom = ref.watch(sleepFromProvider).value;
    if (account == null || money == null || sleepFrom == null) {
      return const [Center(child: CircularProgressIndicator())];
    }
    final safe = money.safe;
    if (safe == null) {
      final savings = account.kind == AccountKind.savings;
      return [
        Text(
          savings
              ? '${account.name} is a savings account, with no salary to check '
                    'this against. Change it to a salary account.'
              : 'Paisa needs your salary to check this against.',
          textAlign: TextAlign.center,
        ),
        FilledButton(
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          onPressed: savings
              ? () => setState(() => _checked = false)
              : () => _setSalary(account),
          child: Text(savings ? 'Change' : 'Set salary'),
        ),
      ];
    }
    final today = ref.watch(nowProvider);
    final limit = money.limits[_categoryId];
    final added = widget.existing?.createdAt;
    final check = BuyCheck(
      price: _paise,
      isNeed: _isNeed,
      now: safe,
      goalsAside: sumPaise(money.goalsAside.map((g) => g.paise)),
      wholeLimit: limit,
      limitLeft: limit == null
          ? null
          : limit - (money.limitSpend[_categoryId] ?? 0),
      sleepFrom: sleepFrom,
      slept: added != null && added.isBefore(DateUtils.dateOnly(today)),
    );
    final askOn = check.askOn(money.period, today);
    final answer = check.rule.answer;
    final go = answer == BuyAnswer.goAhead;
    final palette = context.palette;
    final (icon, color, title) = switch (answer) {
      BuyAnswer.notNow => (Icons.block, palette.debit, 'Not now'),
      BuyAnswer.wait => (
        Icons.hourglass_empty,
        palette.setAside,
        askOn == null ? 'Wait' : 'Wait until ${Period.shortDate(askOn)}',
      ),
      BuyAnswer.sleepOnIt => (
        Icons.bedtime_outlined,
        palette.setAside,
        'Sleep on it until tomorrow',
      ),
      BuyAnswer.goAhead => (
        Icons.check_circle_outline,
        palette.income,
        'Go ahead',
      ),
    };
    final caption = Theme.of(context).textTheme.bodySmall;
    return [
      Column(
        spacing: 4,
        children: [
          Text(
            '$emoji  ${name.text.trim()}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
          ),
          Text(
            '${Money.short(_paise)} · ${daysOfSalary(_paise, money.salary!)}',
            textAlign: TextAlign.center,
            style: caption,
          ),
        ],
      ),
      Column(
        spacing: 4,
        children: [
          Icon(icon, size: 40, color: color),
          Text(
            title,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.headlineSmall
                ?.copyWith(fontWeight: FontWeight.w600),
          ),
          Text(
            check.reason(category?.name ?? '', [
              for (final g in money.goalsAside) g.name,
            ]),
            textAlign: TextAlign.center,
          ),
        ],
      ),
      GroupedCard(
        margin: EdgeInsets.zero,
        children: _figures(check, money, category),
      ),
      if (!money.knowsBills)
        Text(
          'Paisa knows of no bills, so this may be too hopeful.',
          textAlign: TextAlign.center,
          style: caption,
        ),
      Row(
        spacing: 8,
        children: [
          Expanded(
            child: SecondaryButton(label: 'Skip it', onPressed: _skip),
          ),
          Expanded(
            child: (go ? SecondaryButton.new : _PrimaryButton.new)(
              label: 'Remind me',
              onPressed: () => _remind(
                askOn,
                go
                    ? DateTime(today.year, today.month, today.day + 1)
                    : money.period.end,
              ),
            ),
          ),
        ],
      ),
      if (answer == BuyAnswer.notNow)
        SecondaryButton(
          label: 'Make it a goal',
          onPressed: () => _makeGoal(money.salary!),
        ),
      if (go)
        _PrimaryButton(label: 'I bought it', onPressed: _buy)
      else
        TextButton(onPressed: _buy, child: const Text('Buy anyway')),
    ];
  }

  /// Every figure the answer used, each saying whether it is fine.
  List<Widget> _figures(BuyCheck check, BuyMoney money, Category? category) {
    final (now, after) = (check.now, check.after);
    String amount(int paise) =>
        paise < 0 ? 'Short by ${Money.short(-paise)}' : Money.short(paise);
    final trips = now.setAside - money.billsAside - check.goalsAside;
    return [
      _Figure(
        ok: check.fitsSafe,
        label: 'Safe to spend after it',
        detail: '${amount(now.safe)} now',
        amount: amount(after.safe),
      ),
      if (after.aDay case final aDay?)
        _Figure(
          ok: _isNeed || !check.cutsDaily,
          label: 'Each day after it',
          detail: [
            '${Money.short(now.aDay!)} now, ${check.dailyDrop}% less',
            if (_isNeed && check.cutsDaily) 'fine for a need',
          ].join(' · '),
          amount: Money.short(aDay),
        ),
      if (check.limitAfter case final left?)
        _Figure(
          ok: check.fitsLimit,
          label: 'Left of ${category?.name ?? 'the category'} limit',
          detail:
              '${amount(check.limitLeft!)} of '
              '${Money.short(check.wholeLimit!)} now',
          amount: amount(left),
        ),
      if (money.billsAside > 0)
        _Figure(
          ok: after.left >= money.billsAside,
          label: 'Bills still to pay',
          detail: after.left >= money.billsAside
              ? 'Still covered'
              : 'No longer covered',
          amount: Money.short(money.billsAside),
        ),
      if (trips > 0)
        _Figure(
          ok: check.fitsWithoutGoals,
          label: 'Set aside for trips',
          detail: check.fitsWithoutGoals
              ? 'Still covered'
              : 'No longer covered',
          amount: Money.short(trips),
        ),
      if (check.goalsAside > 0)
        _Figure(
          ok: check.fitsSafe,
          label: 'Set aside for goals',
          detail: check.fitsSafe ? 'Still covered' : 'No longer covered',
          amount: Money.short(check.goalsAside),
        ),
      if (check.isBigWant)
        _Figure(
          ok: check.slept,
          label: 'Sleep on wants from',
          detail: check.slept
              ? 'On your list since an earlier day'
              : 'Not slept on yet',
          amount: Money.short(check.sleepFrom),
        ),
    ];
  }
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => FilledButton(
    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
    onPressed: onPressed,
    child: Text(label),
  );
}

class _Figure extends StatelessWidget {
  const _Figure({
    required this.ok,
    required this.label,
    required this.detail,
    required this.amount,
  });

  final bool ok;
  final String label;
  final String detail;
  final String amount;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Icon(
      ok ? Icons.check : Icons.close,
      color: ok ? context.palette.income : context.palette.debit,
      semanticLabel: ok ? 'Fits' : 'Does not fit',
    ),
    title: NameAndAmounts(
      name: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label),
          Text(detail, style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
      amounts: Text(amount),
    ),
  );
}

extension WishDays on Wish {
  /// Its day has come.
  bool isDue(DateTime today) =>
      state == WishState.waiting &&
      askOn != null &&
      !DateUtils.dateOnly(askOn!).isAfter(today);
}
