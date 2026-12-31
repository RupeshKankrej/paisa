import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/amount_keypad.dart';
import '../../app/glass.dart';
import '../../app/keypad_sheet.dart';
import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/ledger.dart';
import '../../data/providers.dart';
import '../../domain/holdings.dart';
import '../../domain/models.dart';
import '../expenses/entries.dart';
import '../budgets/category_picker.dart';
import '../settings/account_picker.dart';
import 'holding_edit_sheet.dart';
import 'holdings_screen.dart';

/// What an entry of a holding can be: a [TradeType], or a price.
enum EntryKind {
  opening('Starting units', TradeType.opening),
  buy('Buy', TradeType.buy),
  sell('Sell', TradeType.sell),
  price('Price', null);

  const EntryKind(this.title, this.type);

  static EntryKind of(TradeType type) =>
      values.firstWhere((kind) => kind.type == type);

  final String title;
  final TradeType? type;
}

/// Adds a purchase, sale or price to [holding], or edits [trade] or [price].
/// [onDelete] adds a delete button.
Future<void> openHoldingEntry(
  BuildContext context,
  WidgetRef ref,
  HoldingFigures holding,
  EntryKind kind, {
  Trade? trade,
  HoldingPrice? price,
  VoidCallback? onDelete,
}) async {
  final open = ref.read(transactionSheetOpenProvider.notifier);
  if (open.state) return;
  open.state = true;
  await showAppSheet<void>(
    context,
    useSafeArea: true,
    color: context.palette.bg, // so the keys and chips stand out on it
    builder: (_) => _EntrySheet(holding, kind, trade, price, onDelete),
  ).whenComplete(() => open.state = false);
}

/// Edits [trade] from an account's list, where only the trade is known.
void openTradeSheet(
  BuildContext context,
  WidgetRef ref,
  Trade trade,
  VoidCallback onDelete,
) {
  final holding = ref
      .read(holdingsProvider)
      ?.where((h) => h.holding.id == trade.holdingId)
      .firstOrNull;
  if (holding == null) return;
  openHoldingEntry(
    context,
    ref,
    holding,
    EntryKind.of(trade.type),
    trade: trade,
    onDelete: onDelete,
  );
}

/// One of the figures the keypad fills in.
class _Figure {
  _Figure(this.label, this.symbol, this.decimals, this.text);

  final String label;
  final String symbol;
  final int decimals;
  String text;

  int? get value =>
      decimals == 2 ? Money.tryParse(text) : Money.tryParseUnits(text);
}

class _EntrySheet extends ConsumerStatefulWidget {
  const _EntrySheet(
    this.holding,
    this.kind,
    this.trade,
    this.price,
    this.onDelete,
  );

  final HoldingFigures holding;
  final EntryKind kind;
  final Trade? trade;
  final HoldingPrice? price;
  final VoidCallback? onDelete;

  @override
  ConsumerState<_EntrySheet> createState() => _EntrySheetState();
}

class _EntrySheetState extends ConsumerState<_EntrySheet> {
  static String _typed(int? tenThousandths) => tenThousandths == null
      ? ''
      : Money.units(tenThousandths).replaceAll(',', '');

  late final _amount = _Figure(
    switch (widget.kind) {
      EntryKind.opening => 'Paid in all',
      EntryKind.buy => 'Amount paid',
      _ => 'Amount received',
    },
    '₹',
    2,
    widget.trade == null ? '' : Money.keypadText(widget.trade!.amountPaise),
  );
  late final _units = _Figure(
    'Units',
    '',
    4,
    widget.trade?.unitsE4 == 0 ? '' : _typed(widget.trade?.unitsE4),
  );
  late final _price = _Figure(
    'Price of one unit',
    '₹',
    4,
    _typed(widget.price?.priceE4),
  );
  late final _figures = widget.kind == EntryKind.price
      ? [_price]
      : [_amount, _units];
  late var _active = _figures.first;
  late var _accountId = widget.trade?.accountId;
  // Holds the time of day too: kept on edit, and "now" for a new one.
  late var _date =
      widget.trade?.occurredAt ?? widget.price?.at ?? DateTime.now();
  late final _message = widget.trade?.row;
  var _showMessage = false;
  String? _error;
  var _busy = false;

  bool get _hasAccount =>
      widget.kind == EntryKind.buy || widget.kind == EntryKind.sell;

  DateTime? get _opening => widget.holding.opening?.occurredAt;

  /// Dated when the starting units already held it, so its units count nowhere.
  bool get _inOpening => _hasAccount && isInOpening(_date, _opening);

  void _type(String text) => setState(() {
    _active.text = text;
    _error = null;
  });

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(1980),
      // A price or a holding from the future is a slip.
      lastDate: _date.isAfter(now) ? _date : now,
    );
    if (picked == null) return;
    setState(() {
      _error = null;
      _date = _date.copyWith(
        year: picked.year,
        month: picked.month,
        day: picked.day,
      );
    });
  }

  Future<void> _pickAccount(List<Account> accounts) async {
    final picked = await showAccountPicker(
      context,
      accounts: accounts,
      selected: _accountId,
      none: 'No account',
    );
    if (picked == null || !mounted) return;
    setState(() => _accountId = picked == noAccount ? null : picked);
  }

  /// Runs [action] once and closes the sheet, or shows why it was refused.
  Future<void> _run(Future<void> Function(AppDatabase db) action) async {
    if (_busy) return;
    _busy = true;
    try {
      await action(ref.read(databaseProvider));
      if (mounted) Navigator.of(context).pop();
    } on HoldingException catch (e) {
      _busy = false;
      if (mounted) setState(() => _error = e.message);
    }
  }

  void _fail(String error, _Figure figure) => setState(() {
    _error = error;
    _active = figure;
  });

  void _save() {
    final holding = widget.holding.holding.id;
    if (widget.kind == EntryKind.price) {
      final price = _price.value ?? 0;
      if (price == 0) return _fail('Enter a price', _price);
      _run((db) => db.savePrice(holding, price, _date, existing: widget.price));
      return;
    }
    final (paise, units) = (_amount.value, _units.value ?? 0);
    // Free units, such as bonus shares, cost 0, but no account paid that.
    if (paise == null || (paise == 0 && _accountId != null)) {
      return _fail('Enter an amount', _amount);
    }
    if (units == 0 && !_inOpening) return _fail('Enter the units', _units);
    _run(
      (db) => db.saveTrade(
        TradesCompanion(
          holdingId: Value(holding),
          type: Value(widget.kind.type!),
          unitsE4: Value(units),
          amountPaise: Value(paise),
          occurredAt: Value(_date),
          accountId: Value(_accountId),
        ),
        existing: widget.trade,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final caption = Theme.of(context).textTheme.bodySmall;
    final editing = widget.trade != null || widget.price != null;
    final (paise, units) = (_amount.value, _units.value ?? 0);
    final hint = switch (widget.kind) {
      EntryKind.opening =>
        'What you held on this day. Purchases and sales dated up to then are '
            'already in it.',
      EntryKind.price => null,
      _ when _inOpening =>
        'Dated up to your starting units of ${dayOf(_opening!)}, so its units '
            'are already in them and are not added again.',
      _ when paise != null && paise > 0 && units > 0 =>
        '${Money.price(perUnit(paise, units)!)} a unit',
      EntryKind.sell =>
        'You hold ${unitsLabel(widget.holding.position.units)}.',
      _ => null,
    };
    return KeypadSheet(
      title: editing
          ? 'Edit ${widget.kind.title.toLowerCase()}'
          : widget.kind.title,
      onDelete: widget.onDelete,
      onKey: (key) => _type(
        Money.keypadPress(_active.text, key, decimals: _active.decimals),
      ),
      onSubmit: _save,
      children: [
        Text(
          widget.holding.holding.name,
          textAlign: TextAlign.center,
          style: caption,
        ),
        for (final figure in _figures)
          _FigureField(
            figure,
            active: figure == _active,
            onTap: () => setState(() => _active = figure),
            onChanged: _type,
          ),
        if (_error case final error?)
          Text(
            error,
            textAlign: TextAlign.center,
            style: TextStyle(color: context.palette.debit),
          )
        else if (hint != null)
          Text(hint, textAlign: TextAlign.center, style: caption),
        if (_hasAccount) _account(),
        Wrap(
          spacing: 8,
          children: [
            ActionChip(
              avatar: const Icon(Icons.calendar_today_outlined, size: 18),
              label: Text(dayOf(_date)),
              onPressed: _pickDate,
            ),
            if (_message != null) ...[
              ActionChip(
                avatar: const Icon(Icons.sms_outlined, size: 18),
                label: Text(_message.messageLabel),
                onPressed: () => setState(() => _showMessage = !_showMessage),
              ),
              ActionChip(
                avatar: const Icon(Icons.undo, size: 18),
                label: const Text('Not an investment'),
                onPressed: () => _run((db) => db.unmarkTrade(widget.trade!)),
              ),
            ],
          ],
        ),
        if (_showMessage)
          SelectableText(_message?.messageText ?? '', style: caption),
      ],
    );
  }

  Widget _account() {
    final accounts = [
      for (final a in ref.watch(accountsProvider).value ?? const <Account>[])
        if (!a.isArchived || a.id == _accountId) a,
    ];
    final account = accounts.where((a) => a.id == _accountId).firstOrNull;
    final buy = widget.kind == EntryKind.buy;
    return GroupedCard(
      margin: EdgeInsets.zero,
      children: [
        ListTile(
          leading: RingAvatar(account?.emoji ?? '🚫', account?.color),
          title: Text(
            account?.name ?? 'No account',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            account != null
                ? (buy ? 'Paid from' : 'Paid into')
                : 'No balance changes',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          // The bank's message says which account it was.
          trailing: _message == null ? const Icon(Icons.expand_more) : null,
          onTap: _message == null ? () => _pickAccount(accounts) : null,
        ),
      ],
    );
  }
}

/// A figure as typed, outlined while the keypad fills it in.
class _FigureField extends StatelessWidget {
  const _FigureField(
    this.figure, {
    required this.active,
    required this.onTap,
    required this.onChanged,
  });

  final _Figure figure;
  final bool active;
  final VoidCallback onTap;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: active,
    child: Material(
      color: context.palette.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadii.chip),
        side: active
            ? BorderSide(color: context.palette.textPrimary, width: 2)
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      figure.label,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        Money.keypadDisplay(figure.text, symbol: figure.symbol),
                        key: Key('figure-${figure.label}'),
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w700,
                          color: figure.text.isEmpty
                              ? context.palette.textSecondary
                              : context.palette.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              // Kept in the layout, so the figure does not jump.
              Visibility.maintain(
                visible: active,
                child: Backspace(figure.text, onChanged: onChanged),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Turns a bank message's row into a purchase, or a sale for money that came
/// in (SPEC 5.22). True when it did.
Future<bool> showMarkInvestmentSheet(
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
  final _units = TextEditingController();
  int? _holding;

  /// The entry typed in by hand for the same money, once looked up.
  Trade? _match;
  var _join = true;
  var _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _pickOnly();
  }

  Future<void> _pickOnly() async {
    final db = ref.read(databaseProvider);
    final all = await db.select(db.holdings).get();
    if (all.length == 1 && _holding == null && mounted) _pick(all.single.id);
  }

  @override
  void dispose() {
    _units.dispose();
    super.dispose();
  }

  Future<void> _pick(int id) async {
    _holding = id;
    _error = null;
    final match = await ref.read(databaseProvider).tradeMatch(widget.row, id);
    if (!mounted || _holding != id) return;
    setState(() => _match = match);
  }

  Future<void> _add() async {
    final id = await showHoldingSheet(context);
    if (id != null && mounted) await _pick(id);
  }

  Future<void> _mark(Trade? match, {required bool needsUnits}) async {
    final units = Money.tryParseUnits(_units.text) ?? 0;
    if (needsUnits && units == 0) {
      setState(() => _error = 'Enter the units');
      return;
    }
    setState(() => _busy = true);
    HapticFeedback.mediumImpact();
    try {
      await ref
          .read(databaseProvider)
          .markAsTrade(
            widget.row,
            _holding!,
            units: needsUnits ? units : 0,
            match: match,
          );
      if (mounted) Navigator.of(context).pop(true);
    } on HoldingException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final buy = tradeTypeOf(row) == TradeType.buy;
    final all = ref.watch(holdingsProvider) ?? const <HoldingFigures>[];
    final picked = all.where((h) => h.holding.id == _holding).firstOrNull;
    final opening = picked?.opening?.occurredAt;
    final inOpening = isInOpening(row.occurredAt, opening);
    final match = _join ? _match : null;
    final needsUnits = picked != null && !inOpening && match == null;
    final caption = Theme.of(context).textTheme.bodySmall;
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          16,
          0,
          16,
          MediaQuery.viewInsetsOf(context).bottom + 16,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 12,
          children: [
            const Text(
              'Mark as investment',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            Text(
              '${Money.format(row.amountPaise)} on ${dayOf(row.occurredAt)}. '
              'It stops counting as ${buy ? 'spending' : 'income'}. '
              '${buy ? 'What did it buy?' : 'What was sold?'}',
              textAlign: TextAlign.center,
              style: caption,
            ),
            GroupedCard(
              margin: EdgeInsets.zero,
              children: [
                for (final h in all)
                  ListTile(
                    leading: RingAvatar(
                      holdingKinds[h.holding.kind]!.emoji,
                      holdingKinds[h.holding.kind]!.color,
                    ),
                    title: Text(
                      h.holding.name,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: h.holding.id == _holding
                        ? const Icon(Icons.check, semanticLabel: 'Selected')
                        : null,
                    onTap: () => _pick(h.holding.id),
                  ),
                AddRow('Add investment', onTap: _add),
              ],
            ),
            if (_match case final match?)
              GroupedCard(
                margin: EdgeInsets.zero,
                children: [
                  CheckboxListTile(
                    value: _join,
                    title: Text(
                      'Join the ${buy ? 'purchase' : 'sale'} you added',
                    ),
                    subtitle: Text(
                      '${unitsLabel(match.unitsE4)}, '
                      '${dayOf(match.occurredAt)}. '
                      'Left alone, it counts a second time.',
                      style: caption,
                    ),
                    onChanged: (value) => setState(() => _join = value!),
                  ),
                ],
              )
            else if (inOpening)
              Text(
                'Dated up to your starting units of ${dayOf(opening!)}, so its '
                'units are already in them and are not added again.',
                key: const Key('mark-in-opening'),
                textAlign: TextAlign.center,
                style: caption,
              ),
            if (needsUnits)
              TextField(
                key: const Key('mark-units'),
                controller: _units,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[\d.,]')),
                ],
                decoration: InputDecoration(
                  labelText: buy ? 'Units bought' : 'Units sold',
                  helperText: 'As the fund or broker gives them.',
                  filled: true,
                  fillColor: context.palette.surfaceRaised,
                  // Not an outline, whose label would sit across the edge.
                  border: UnderlineInputBorder(
                    borderRadius: BorderRadius.circular(AppRadii.chip),
                    borderSide: BorderSide.none,
                  ),
                ),
                onChanged: (_) => setState(() => _error = null),
              ),
            if (_error case final error?)
              Text(
                error,
                textAlign: TextAlign.center,
                style: TextStyle(color: context.palette.debit),
              ),
            FilledButton(
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(52),
              ),
              onPressed: _busy || picked == null
                  ? null
                  : () => _mark(match, needsUnits: needsUnits),
              child: const Text('Mark as investment'),
            ),
          ],
        ),
      ),
    );
  }
}
