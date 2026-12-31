import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/amount_keypad.dart';
import '../../app/glass.dart';
import '../../app/keypad_sheet.dart';
import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/period.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/ledger.dart';
import '../../data/providers.dart';
import '../expenses/entries.dart';
import '../budgets/category_picker.dart';
import '../goals/goal_sheet.dart';
import '../settings/account_picker.dart';

/// Adds a transfer starting on [from] and [to], or edits [existing] (SPEC
/// 5.21), then shows the month it is in. A new one can start on [amount] and
/// [goal]. [onDelete] adds a delete button.
Future<void> openTransferSheet(
  BuildContext context,
  WidgetRef ref, {
  Transfer? existing,
  int? from,
  int? to,
  int? amount,
  int? goal,
  VoidCallback? onDelete,
}) async {
  final open = ref.read(transactionSheetOpenProvider.notifier);
  if (open.state) return;
  open.state = true;
  final savedAt = await showAppSheet<DateTime>(
    context,
    useSafeArea: true,
    color: context.palette.bg, // so the keys and chips stand out on it
    builder: (_) => _TransferSheet(
      existing,
      from ?? existing!.fromAccount,
      to ?? existing!.toAccount,
      amount ?? existing?.amountPaise,
      goal ?? existing?.goalId,
      onDelete,
    ),
  ).whenComplete(() => open.state = false);
  if (savedAt == null || !context.mounted) return;
  ref.read(pickedMonthProvider.notifier).state = Period.containing(
    savedAt,
    ref.read(salaryDayProvider).value,
  ).key;
}

class _TransferSheet extends ConsumerStatefulWidget {
  const _TransferSheet(
    this.existing,
    this.from,
    this.to,
    this.amount,
    this.goal,
    this.onDelete,
  );

  final Transfer? existing;
  final int from;
  final int to;
  final int? amount;
  final int? goal;
  final VoidCallback? onDelete;

  @override
  ConsumerState<_TransferSheet> createState() => _TransferSheetState();
}

class _TransferSheetState extends ConsumerState<_TransferSheet> {
  late final _note = TextEditingController(text: widget.existing?.note);
  late var _amount = widget.amount == null
      ? ''
      : Money.keypadText(widget.amount!);
  late var _goalId = widget.goal;
  late var _from = widget.from;
  late var _to = widget.to;
  // Holds the time of day too: kept on edit, and "now" for a new one.
  late var _date = widget.existing?.occurredAt ?? DateTime.now();
  late final _messages = [?widget.existing?.fromRow, ?widget.existing?.toRow];
  late final _marked =
      widget.existing?.fromMessage != null ||
      widget.existing?.toMessage != null;
  var _showMessages = false;
  String? _error;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  void _setAmount(String amount) => setState(() {
    _amount = amount;
    _error = null;
  });

  void _swap() => setState(() {
    final from = _from;
    _from = _to;
    _to = from;
  });

  Future<void> _pickAccount(
    List<Account> accounts, {
    required bool from,
  }) async {
    final picked = await showAccountPicker(
      context,
      accounts: accounts,
      selected: from ? _from : _to,
    );
    if (picked == null || !mounted) return;
    // Picking the other side's account swaps them, as both cannot be the same.
    if (picked == (from ? _to : _from)) return _swap();
    setState(() => from ? _from = picked : _to = picked);
  }

  /// The goals kept in either account, and the one it has.
  List<GoalFigures> _goalsHere(List<GoalFigures>? all) => [
    for (final g in all ?? const <GoalFigures>[])
      if (g.goal.accountId == _from || g.goal.accountId == _to)
        if (!g.goal.isArchived || g.goal.id == _goalId) g,
  ];

  Future<void> _pickGoal(List<GoalFigures> goals, int? selected) async {
    final picked = await showGoalPicker(
      context,
      goals: goals,
      selected: selected,
      none: true,
    );
    if (picked != null && mounted) setState(() => _goalId = picked.id);
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked == null) return;
    setState(
      () => _date = _date.copyWith(
        year: picked.year,
        month: picked.month,
        day: picked.day,
      ),
    );
  }

  Future<void> _unmark() async {
    await ref.read(databaseProvider).unmarkTransfer(widget.existing!);
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _save() async {
    final paise = Money.tryParse(_amount);
    if (paise == null || paise == 0) {
      setState(() => _error = 'Enter an amount');
      return;
    }
    final db = ref.read(databaseProvider);
    final note = _note.text.trim();
    // One kept in neither account, as after changing them, is dropped.
    final goals = _goalsHere(ref.read(goalsProvider));
    final row = TransfersCompanion(
      fromAccount: Value(_from),
      toAccount: Value(_to),
      amountPaise: Value(paise),
      occurredAt: Value(_date),
      note: Value(note.isEmpty ? null : note),
      goalId: Value(goals.any((g) => g.goal.id == _goalId) ? _goalId : null),
    );
    final existing = widget.existing;
    existing == null
        ? await db.addTransfer(row)
        : await db.updateTransfer(existing.id, row);
    if (mounted) Navigator.of(context).pop(_date);
  }

  @override
  Widget build(BuildContext context) {
    final accounts = [
      for (final a in ref.watch(accountsProvider).value ?? const <Account>[])
        if (!a.isArchived || a.id == _from || a.id == _to) a,
    ];
    Widget side(String label, int id, {required bool from}) {
      final account = accounts.where((a) => a.id == id).firstOrNull;
      return ListTile(
        leading: RingAvatar(account?.emoji, account?.color),
        title: Text(
          account?.name ?? '',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(label, style: Theme.of(context).textTheme.bodySmall),
        trailing: const Icon(Icons.expand_more),
        onTap: () => _pickAccount(accounts, from: from),
      );
    }

    final goals = _goalsHere(ref.watch(goalsProvider));
    final goal = goals.where((g) => g.goal.id == _goalId).firstOrNull?.goal;
    final date = Period.shortDate(_date);
    final title = widget.existing == null ? 'Transfer' : 'Edit transfer';
    return KeypadSheet(
      title: title,
      onDelete: widget.onDelete,
      onKey: (key) => _setAmount(Money.keypadPress(_amount, key)),
      onSubmit: _save,
      children: [
        KeypadAmount(_amount, onChanged: _setAmount),
        if (_error case final error?)
          Text(
            error,
            textAlign: TextAlign.center,
            style: TextStyle(color: context.palette.debit),
          ),
        GroupedCard(
          margin: EdgeInsets.zero,
          children: [
            side('From', _from, from: true),
            side('To', _to, from: false),
          ],
        ),
        Wrap(
          spacing: 8,
          children: [
            ActionChip(
              avatar: const Icon(Icons.calendar_today_outlined, size: 18),
              label: Text(
                _date.year == DateTime.now().year
                    ? date
                    : '$date ${_date.year}',
              ),
              onPressed: _pickDate,
            ),
            ActionChip(
              avatar: const Icon(Icons.swap_vert, size: 18),
              label: const Text('Swap'),
              onPressed: _swap,
            ),
            if (goals.isNotEmpty)
              ActionChip(
                avatar: goal == null
                    ? const Icon(Icons.savings_outlined, size: 18)
                    : Text(goal.emoji, semanticsLabel: ''),
                label: Text(
                  goal?.name ?? 'Goal',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                onPressed: () => _pickGoal(goals, goal?.id),
              ),
            if (_messages.isNotEmpty)
              ActionChip(
                avatar: const Icon(Icons.sms_outlined, size: 18),
                label: Text(_messages.first.messageLabel),
                onPressed: () => setState(() => _showMessages = !_showMessages),
              ),
            if (_marked)
              ActionChip(
                avatar: const Icon(Icons.undo, size: 18),
                label: const Text('Not a transfer'),
                onPressed: _unmark,
              ),
          ],
        ),
        if (_showMessages)
          SelectableText(
            _messages.map((m) => m.messageText).join('\n\n'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        TextField(
          key: const Key('transfer-note'),
          controller: _note,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            hintText: 'Note (optional)',
            filled: true,
            fillColor: context.palette.surface,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(AppRadii.chip),
              borderSide: BorderSide.none,
            ),
          ),
        ),
      ],
    );
  }
}

/// Turns a bank message's row into a transfer. True when it did.
Future<bool> showMarkTransferSheet(
  BuildContext context,
  TransactionRow row,
) async =>
    await showAppSheet<bool>(
      context,
      useSafeArea: true,
      builder: (_) => _MarkSheet(row),
    ) ??
    false;

class _MarkSheet extends ConsumerStatefulWidget {
  const _MarkSheet(this.row);

  final TransactionRow row;

  @override
  ConsumerState<_MarkSheet> createState() => _MarkSheetState();
}

class _MarkSheetState extends ConsumerState<_MarkSheet> {
  late final _accounts = [
    for (final a in ref.read(accountsProvider).value ?? const <Account>[])
      if (!a.isArchived && a.id != widget.row.accountId) a,
  ];
  late int? _other = _accounts.firstOrNull?.id;

  /// Null until looked up; then each other account's match, if it has one.
  Map<int, TransferMatch>? _matches;
  var _join = true;
  var _busy = false;

  @override
  void initState() {
    super.initState();
    _findMatches();
  }

  Future<void> _findMatches() async {
    final db = ref.read(databaseProvider);
    final matches = <int, TransferMatch>{};
    for (final a in _accounts) {
      if (await db.transferMatch(widget.row, a.id) case final match?) {
        matches[a.id] = match;
      }
    }
    if (!mounted) return;
    setState(() {
      _matches = matches;
      _other = matches.keys.firstOrNull ?? _other;
    });
  }

  Future<void> _mark() async {
    setState(() => _busy = true);
    HapticFeedback.mediumImpact();
    await ref
        .read(databaseProvider)
        .markAsTransfer(widget.row, _other!, _join ? _matches![_other] : null);
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final debit = row.effect < 0;
    final own = (ref.watch(accountsProvider).value ?? const <Account>[])
        .where((a) => a.id == row.accountId)
        .firstOrNull;
    final amount = Money.format(row.amountPaise);
    final match = _matches?[_other];
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            const Text(
              'Mark as transfer',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            Text(
              '$amount ${debit ? 'from' : 'into'} ${own?.name ?? ''}. '
              'It stops counting as ${debit ? 'spending' : 'income'}. '
              '${debit ? 'Where did it go?' : 'Where did it come from?'}',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            GroupedCard(
              margin: EdgeInsets.zero,
              children: [
                for (final a in _accounts)
                  ListTile(
                    leading: RingAvatar(a.emoji, a.color),
                    title: Text(
                      a.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: a.id == _other
                        ? const Icon(Icons.check, semanticLabel: 'Selected')
                        : null,
                    onTap: () => setState(() => _other = a.id),
                  ),
              ],
            ),
            if (match != null)
              GroupedCard(
                margin: EdgeInsets.zero,
                children: [
                  CheckboxListTile(
                    value: _join,
                    title: Text(
                      match.transfer != null
                          ? 'Join the transfer you added'
                          : 'Join the matching '
                                '${match.row!.rawText == null ? 'entry' : 'message'}',
                    ),
                    subtitle: Text(
                      '$amount ${debit ? 'in' : 'out'}, '
                      '${Period.shortDate(match.row?.occurredAt ?? match.transfer!.occurredAt)}. '
                      'Left alone, it counts a second time.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    onChanged: (value) => setState(() => _join = value!),
                  ),
                ],
              ),
            FilledButton(
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
              ),
              onPressed: _busy || _matches == null || _other == null
                  ? null
                  : _mark,
              child: const Text('Mark as transfer'),
            ),
          ],
        ),
      ),
    );
  }
}
