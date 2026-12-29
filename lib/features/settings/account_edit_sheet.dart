import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/glass.dart';
import '../../core/money.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/ledger.dart';
import '../../data/providers.dart';
import '../../domain/accounts.dart';
import '../../domain/categories.dart';
import '../../domain/models.dart';
import '../budgets/category_edit_sheet.dart';

/// Add an account, or edit [existing] (SPEC 5.20).
Future<void> showAccountSheet(BuildContext context, {Account? existing}) =>
    showAppSheet<void>(
      context,
      useSafeArea: true,
      builder: (_) => _AccountSheet(existing),
    );

class _AccountSheet extends ConsumerStatefulWidget {
  const _AccountSheet(this.existing);

  final Account? existing;

  @override
  ConsumerState<_AccountSheet> createState() => _AccountSheetState();
}

class _AccountSheetState extends ConsumerState<_AccountSheet> with LookFields {
  late final _last4 = TextEditingController(text: widget.existing?.last4);
  final _balance = TextEditingController();
  late var _kind = widget.existing?.kind ?? AccountKind.savings;
  var _busy = false; // a second tap during the pop would close the page below

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    final look = accountDefaults[_kind]!;
    name.text = existing?.name ?? '';
    emoji = existing?.emoji ?? look.emoji;
    color = existing?.color ?? look.color;
  }

  @override
  void dispose() {
    _last4.dispose();
    _balance.dispose();
    super.dispose();
  }

  /// SPEC 5.21: a savings account counts from a balance the user gives.
  bool get _asksBalance {
    if (_kind != AccountKind.savings) return false;
    final id = widget.existing?.id;
    return id == null || ref.read(ledgerProvider(id))?.balance == null;
  }

  // The kind's own emoji and colour follow it, unless the user picked others.
  void _setKind(AccountKind kind) => setState(() {
    final (old, next) = (accountDefaults[_kind]!, accountDefaults[kind]!);
    if (emoji == old.emoji) emoji = next.emoji;
    if (color == old.color) color = next.color;
    _kind = kind;
  });

  /// Runs [action] once and closes the sheet, unless it returns false.
  Future<void> _run(Future<bool> Function(AppDatabase db) action) async {
    setState(() => _busy = true);
    var close = false;
    try {
      close = await action(ref.read(databaseProvider));
    } finally {
      // Still busy while it closes.
      if (mounted && !close) setState(() => _busy = false);
    }
    if (close && mounted) Navigator.of(context).pop();
  }

  Future<bool> _save(AppDatabase db) async {
    HapticFeedback.mediumImpact();
    final existing = widget.existing;
    final last4 = _last4.text.isEmpty ? null : _last4.text;
    var move = false;
    if (last4 != null && last4 != existing?.last4) {
      final count = await db.countRowsToMove(
        last4,
        existing?.bank,
        existing?.id,
      );
      if (count > 0) {
        if (!mounted) return false;
        final answer = await _askToMove(count, last4);
        if (answer == null) return false;
        move = answer;
      }
    }
    await db.saveAccount(
      existing: existing,
      name: name.text,
      kind: _kind,
      emoji: emoji,
      color: color,
      last4: last4,
      moveRows: move,
      balance: _asksBalance ? Money.tryParse(_balance.text) : null,
    );
    return true;
  }

  /// Null when dismissed, which goes back to the sheet with nothing saved.
  Future<bool?> _askToMove(int count, String last4) => showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(
        'Move $count ${count == 1 ? 'transaction' : 'transactions'}?',
      ),
      content: Text(
        '${count == 1 ? 'One bank message' : '$count bank messages'} from '
        'A/c $last4 ${count == 1 ? 'is' : 'are'} in another account.'
        ' Moved, they show only in this one.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Leave'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Move'),
        ),
      ],
    ),
  );

  Future<bool> _delete(AppDatabase db, Account account) async {
    // A message can have arrived since the button was drawn.
    if (await db.countAccountEntries(account.id) > 0) return false;
    await db.deleteAccount(account.id);
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    final others = [
      for (final a in ref.watch(accountsProvider).value ?? const <Account>[])
        if (a.id != existing?.id) a,
    ];
    final taken = nameTaken(others.map((a) => a.name), name.text);
    final digits = _last4.text;
    final balance = _balance.text.trim();
    if (existing != null) ref.watch(ledgerProvider(existing.id));
    final sameDigits = others
        .where((a) => a.last4 == digits && sameBank(a.bank, existing?.bank))
        .firstOrNull;
    final canSave =
        name.text.trim().isNotEmpty &&
        !taken &&
        (digits.isEmpty || digits.length == 4) &&
        sameDigits == null &&
        (!_asksBalance || balance.isEmpty || Money.tryParse(balance) != null) &&
        !_busy;
    final caption = Theme.of(context).textTheme.bodySmall;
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
                existing == null ? 'Add account' : 'Edit account',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: [
                  for (final (kind, detail) in const [
                    (
                      AccountKind.salary,
                      'Works month to month against a salary.',
                    ),
                    (
                      AccountKind.savings,
                      'Keeps a running balance that never resets.',
                    ),
                  ])
                    _KindTile(
                      label: kindLabel(kind),
                      detail: detail,
                      selected: kind == _kind,
                      onTap: () => _setKind(kind),
                    ),
                ],
              ),
              lookRow(hint: 'Account name', autofocus: false, taken: taken),
              if (showPalette) swatches(),
              TextField(
                key: const Key('account-last4'),
                controller: _last4,
                keyboardType: TextInputType.number,
                maxLength: 4,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: InputDecoration(
                  hintText: 'Last 4 digits (optional)',
                  counterText: '',
                  helperText: 'Bank messages with these digits land here.',
                  helperMaxLines: 2,
                  errorText: sameDigits == null
                      ? null
                      : 'Already on ${sameDigits.name}',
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
              if (_asksBalance)
                TextField(
                  key: const Key('account-balance'),
                  controller: _balance,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[\d.,]')),
                  ],
                  decoration: InputDecoration(
                    hintText: 'Balance today',
                    prefixText: '₹',
                    helperText:
                        'What it holds now. Paisa counts from there. Left '
                        'blank, no balance is shown until you set one.',
                    helperMaxLines: 3,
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
                  if (existing != null) ...?_removal(existing),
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
              if (existing != null && !existing.isArchived)
                if (ref.watch(defaultAccountIdProvider).value == existing.id)
                  Text(
                    'This is the default account: new entries go here, so it '
                    'cannot be archived or deleted.',
                    textAlign: TextAlign.center,
                    style: caption,
                  )
                else
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => _run((db) async {
                            await db.setDefaultAccount(existing.id);
                            return true;
                          }),
                    child: const Text('Make default'),
                  ),
            ],
          ),
        ),
      ),
    );
  }

  /// Archive with transactions, Delete without, neither for the default.
  List<Widget>? _removal(Account account) {
    final used =
        (ref.watch(everyAccountProvider).value ?? const []).any(
          (r) => r.accountId == account.id,
        ) ||
        transfersOf(
          ref.watch(everyTransferProvider).value ?? const [],
          account.id,
        ).isNotEmpty;
    if (ref.watch(defaultAccountIdProvider).value == account.id) return null;
    final (label, action) = account.isArchived
        ? ('Unarchive', (AppDatabase db) => _setArchived(db, account, false))
        : used
        ? ('Archive', (AppDatabase db) => _setArchived(db, account, true))
        : ('Delete', (AppDatabase db) => _delete(db, account));
    return [
      Expanded(
        child: SecondaryButton(
          label: label,
          onPressed: () {
            if (!_busy) _run(action);
          },
        ),
      ),
    ];
  }

  Future<bool> _setArchived(
    AppDatabase db,
    Account account,
    bool archived,
  ) async {
    await db.setAccountArchived(account.id, archived);
    return true;
  }
}

class _KindTile extends StatelessWidget {
  const _KindTile({
    required this.label,
    required this.detail,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final String detail;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    child: Material(
      color: context.palette.surfaceRaised,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.chip),
        side: selected
            ? BorderSide(color: context.palette.textPrimary, width: 2)
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 2,
            children: [
              Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
              Text(detail, style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
      ),
    ),
  );
}
