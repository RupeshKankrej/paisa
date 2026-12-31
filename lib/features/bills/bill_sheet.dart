import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/glass.dart';
import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/period.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/ledger.dart';
import '../../data/providers.dart';
import '../../domain/bills.dart';
import '../../domain/models.dart';
import '../budgets/category_edit_sheet.dart';
import '../budgets/category_picker.dart';
import '../settings/account_picker.dart';

const _billEmoji = '🧾';

/// Add a bill to [account], or edit [existing] (SPEC 5.29).
Future<void> showBillSheet(
  BuildContext context, {
  required int account,
  BillFigures? existing,
  int? amount,
}) => showAppSheet<void>(
  context,
  useSafeArea: true,
  builder: (_) => _BillSheet(account, existing, amount),
);

class _BillSheet extends ConsumerStatefulWidget {
  const _BillSheet(this.account, this.existing, this.amount);

  final int account;
  final BillFigures? existing;
  final int? amount;

  @override
  ConsumerState<_BillSheet> createState() => _BillSheetState();
}

class _BillSheetState extends ConsumerState<_BillSheet> with LookFields {
  final _amount = TextEditingController();
  final _instalments = TextEditingController();
  late final _today = DateUtils.dateOnly(ref.read(nowProvider));
  late var _accountId = widget.existing?.bill.accountId ?? widget.account;
  late var _varies = widget.existing?.bill.amountVaries ?? false;
  late var _dueDay = widget.existing?.bill.dueDay ?? _today.day;
  late var _categoryId = widget.existing?.bill.categoryId;
  DateTime? _pickedStart;
  var _busy = false; // a second tap during the pop would close the page below

  @override
  void initState() {
    super.initState();
    final bill = widget.existing?.bill;
    name.text = bill?.name ?? '';
    emoji = bill?.emoji ?? _billEmoji;
    final amount = widget.amount ?? bill?.amountPaise;
    _amount.text = amount == null ? '' : Money.keypadText(amount);
    _instalments.text = '${widget.existing?.schedule.instalmentsLeft ?? ''}';
  }

  @override
  void dispose() {
    _amount.dispose();
    _instalments.dispose();
    super.dispose();
  }

  DateTime get _start {
    if (_pickedStart case final picked?) return picked;
    final existing = widget.existing;
    if (existing == null) return _today;
    return _dueDay == existing.bill.dueDay
        ? existing.bill.startsOn
        : existing.schedule.startForDay(_today);
  }

  /// As saved: the field has what is left, and those paid come on top.
  int? get _instalmentsSaved {
    final left = int.tryParse(_instalments.text);
    final paid = widget.existing?.payments
        .where((p) => p.transactionId != null)
        .length;
    return left == null ? null : left + (paid ?? 0);
  }

  Future<void> _run(Future<void> Function(AppDatabase db) action) async {
    setState(() => _busy = true);
    var done = false;
    try {
      await action(ref.read(databaseProvider));
      done = true;
    } finally {
      if (mounted && !done) setState(() => _busy = false);
    }
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _save(AppDatabase db) {
    HapticFeedback.mediumImpact();
    return db.saveBill(
      BillsCompanion(
        accountId: Value(_accountId),
        name: Value(name.text.trim()),
        emoji: Value(emoji),
        categoryId: Value(_categoryId),
        amountPaise: Value(Money.tryParse(_amount.text)!),
        amountVaries: Value(_varies),
        dueDay: Value(_dueDay),
        startsOn: Value(_start),
        instalments: Value(_instalmentsSaved),
      ),
      existing: widget.existing?.bill,
    );
  }

  Future<void> _pickCategory() async {
    closeEmojiKeyboard();
    final picked = await showCategoryPicker(context, CategoryType.expense);
    // The grid can switch to income, which no bill is.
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

  Future<void> _pickStart() async {
    closeEmojiKeyboard();
    final picked = await showDatePicker(
      context: context,
      initialDate: _start,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null && mounted) setState(() => _pickedStart = picked);
  }

  InputDecoration _field(String hint, {String? helper, String? prefix}) =>
      InputDecoration(
        hintText: hint,
        prefixText: prefix,
        helperText: helper,
        helperMaxLines: 3,
        filled: true,
        fillColor: context.palette.surfaceRaised,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadii.chip),
          borderSide: BorderSide.none,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    final accounts = [
      for (final a in ref.watch(accountsProvider).value ?? const <Account>[])
        if (a.id == _accountId || a.kind == AccountKind.salary && !a.isArchived)
          a,
    ];
    final account = accounts.where((a) => a.id == _accountId).firstOrNull;
    final category = (ref.watch(categoriesProvider).value ?? const <Category>[])
        .where((c) => c.id == _categoryId)
        .firstOrNull;
    final amount = Money.tryParse(_amount.text) ?? 0;
    final left = int.tryParse(_instalments.text);
    final canSave =
        name.text.trim().isNotEmpty &&
        amount > 0 &&
        // A loan being paid off can reach zero, but not start there.
        (left != 0 || existing != null) &&
        !_busy;
    final caption = Theme.of(context).textTheme.bodySmall;
    final schedule = BillSchedule(dueDay: _dueDay, startsOn: _start);
    final first = schedule.dueIn(schedule.firstMonth);
    String date(DateTime d) => d.year == _today.year
        ? Period.shortDate(d)
        : '${Period.shortDate(d)} ${d.year}';
    Widget value(String text) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 160),
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: caption,
      ),
    );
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
              Text(
                existing == null ? 'Add bill' : 'Edit bill',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
              lookRow(
                hint: 'Bill name',
                autofocus: false,
                taken: false,
                withColour: false,
              ),
              TextField(
                key: const Key('bill-amount'),
                controller: _amount,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[\d.,]')),
                ],
                decoration: _field(
                  _varies ? 'Usual amount' : 'Amount',
                  prefix: '₹',
                ),
                onTap: closeEmojiKeyboard,
                onChanged: (_) => setState(() {}),
              ),
              GroupedCard(
                margin: EdgeInsets.zero,
                children: [
                  SwitchListTile(
                    title: const Text('Amount varies'),
                    subtitle: Text(
                      'Such as electricity. What you pay is what counts.',
                      style: caption,
                    ),
                    value: _varies,
                    onChanged: (on) => setState(() => _varies = on),
                  ),
                  ListTile(
                    title: const Text('Day of the month'),
                    trailing: DropdownButton<int>(
                      key: const Key('bill-day'),
                      value: _dueDay,
                      underline: const SizedBox.shrink(),
                      items: [
                        for (var day = 1; day <= 31; day++)
                          DropdownMenuItem(value: day, child: Text('$day')),
                      ],
                      onChanged: (day) => setState(() => _dueDay = day!),
                    ),
                  ),
                  ListTile(
                    title: const Text('Starts'),
                    subtitle: Text('First due ${date(first)}', style: caption),
                    trailing: value(date(_start)),
                    onTap: _pickStart,
                  ),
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
              TextField(
                key: const Key('bill-instalments'),
                controller: _instalments,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(3),
                ],
                decoration: _field(
                  'Instalments left (optional)',
                  helper: 'For a loan. It ends when they are paid.',
                ),
                onTap: closeEmojiKeyboard,
                onChanged: (_) => setState(() {}),
              ),
              Row(
                spacing: 8,
                children: [
                  if (existing != null)
                    Expanded(
                      child: SecondaryButton(
                        label: existing.bill.isArchived
                            ? 'Unarchive'
                            : existing.wasPaid
                            ? 'Archive'
                            : 'Delete',
                        onPressed: () {
                          if (_busy) return;
                          final bill = existing.bill;
                          _run(
                            (db) => bill.isArchived || existing.wasPaid
                                ? db.setBillArchived(bill.id, !bill.isArchived)
                                : db.deleteBill(bill.id),
                          );
                        },
                      ),
                    ),
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(52),
                      ),
                      onPressed: canSave ? () => _run(_save) : null,
                      child: Text(existing == null ? 'Add' : 'Save'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
