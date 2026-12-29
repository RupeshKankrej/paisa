import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/amount_keypad.dart';
import '../../app/glass.dart';
import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/period.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/providers.dart';
import '../budgets/category_picker.dart';
import '../settings/account_picker.dart';

/// Adds a transfer starting on [from] and [to], or edits [existing] (SPEC
/// 5.21), then shows the month it is in. [onDelete] adds a delete button.
Future<void> openTransferSheet(
  BuildContext context,
  WidgetRef ref, {
  Transfer? existing,
  int? from,
  int? to,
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
  const _TransferSheet(this.existing, this.from, this.to, this.onDelete);

  final Transfer? existing;
  final int from;
  final int to;
  final VoidCallback? onDelete;

  @override
  ConsumerState<_TransferSheet> createState() => _TransferSheetState();
}

class _TransferSheetState extends ConsumerState<_TransferSheet> {
  late final _note = TextEditingController(text: widget.existing?.note);
  late var _amount = widget.existing == null
      ? ''
      : Money.keypadText(widget.existing!.amountPaise);
  late var _from = widget.from;
  late var _to = widget.to;
  // Holds the time of day too: kept on edit, and "now" for a new one.
  late var _date = widget.existing?.occurredAt ?? DateTime.now();
  late final _messages = [
    ?widget.existing?.fromRow?.rawText,
    ?widget.existing?.toRow?.rawText,
  ];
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
    final row = TransfersCompanion(
      fromAccount: Value(_from),
      toAccount: Value(_to),
      amountPaise: Value(paise),
      occurredAt: Value(_date),
      note: Value(note.isEmpty ? null : note),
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
    final small = MediaQuery.sizeOf(context).height < 700; // iPhone SE
    // The keyboard only comes for the note. It slides over the keypad, and
    // whatever it covers above that is given back to the scroll view.
    final keyboard =
        MediaQuery.viewInsetsOf(context).bottom -
        MediaQuery.viewPaddingOf(context).bottom -
        (small ? AmountKeypad.compactHeight : AmountKeypad.height);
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

    final date = Period.shortDate(_date);
    final title = widget.existing == null ? 'Transfer' : 'Edit transfer';
    return FractionallySizedBox(
      heightFactor: 0.97, // leaves a sliver of scrim to tap away on
      child: SafeArea(
        top: false,
        maintainBottomViewPadding: true,
        minimum: const EdgeInsets.only(bottom: 16),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              Row(
                spacing: 8,
                children: [
                  _RoundIcon(
                    Icons.close,
                    'Close',
                    () => Navigator.of(context).pop(),
                  ),
                  Expanded(
                    child: Text(
                      title,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (widget.onDelete == null)
                    const SizedBox(width: 48) // balances the close button
                  else
                    _RoundIcon(Icons.delete_outline, 'Delete', () {
                      Navigator.of(context).pop();
                      widget.onDelete!();
                    }),
                ],
              ),
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 12,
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
                            avatar: const Icon(
                              Icons.calendar_today_outlined,
                              size: 18,
                            ),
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
                          if (_messages.isNotEmpty)
                            ActionChip(
                              avatar: const Icon(Icons.sms_outlined, size: 18),
                              label: const Text('from SMS'),
                              onPressed: () => setState(
                                () => _showMessages = !_showMessages,
                              ),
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
                          _messages.join('\n\n'),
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
                  ),
                ),
              ),
              Padding(
                padding: EdgeInsets.only(bottom: math.max(0, keyboard)),
                child: AmountKeypad(
                  compact: small,
                  onKey: (key) => _setAmount(Money.keypadPress(_amount, key)),
                  onSubmit: _save,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RoundIcon extends StatelessWidget {
  const _RoundIcon(this.icon, this.tooltip, this.onPressed);

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    style: IconButton.styleFrom(backgroundColor: context.palette.surface),
    icon: Icon(icon, color: context.palette.textSecondary),
    onPressed: onPressed,
  );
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
