import 'dart:math' as math;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/amount_keypad.dart';
import '../../core/money.dart';
import '../../core/period.dart';
import '../../core/theme/motion.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/providers.dart';
import '../../domain/categories.dart';
import '../../domain/models.dart';
import 'entries.dart';
import '../budgets/category_picker.dart';
import '../events/event_sheet.dart';
import '../investments/holding_entry_sheet.dart';
import '../settings/account_picker.dart';
import '../transfers/transfer_sheet.dart';
import '../../app/glass.dart';
import '../../app/shell_widgets.dart';

typedef SavedTransaction = ({
  DateTime occurredAt,
  TransactionType type,
  int? categoryId,
  int? accountId,
});

/// The month of a bill that a new expense pays (SPEC 5.29).
typedef BillToPay = ({Bill bill, String month});

/// Something from the buying check that a new expense buys (SPEC 5.31): [row]
/// has all of it, and changes [existing] if it was on the waiting list.
typedef WishToBuy = ({Wish? existing, WishesCompanion row});

/// Add when [existing] is null, otherwise edit (SPEC 5.3, 5.4). Returns what
/// was saved, or null if dismissed.
Future<SavedTransaction?> showTransactionSheet(
  BuildContext context, {
  TransactionRow? existing,
  VoidCallback? onDelete,
  TransactionType? startType,
  int? startCategory,
  int? startAccount,
  BillToPay? pays,
  WishToBuy? buys,
}) => showAppSheet<SavedTransaction>(
  context,
  useSafeArea: true,
  color: context.palette.bg, // so the keys and chips stand out on it
  builder: (_) => _TransactionSheet(
    existing,
    onDelete,
    startType,
    startCategory,
    startAccount,
    pays,
    buys,
  ),
);

/// Opens the sheet unless one is already up, then shows the saved row, which may
/// be in another month or filtered out. [onDelete] adds a delete button. Returns
/// whether anything was saved.
Future<bool> openTransactionSheet(
  BuildContext context,
  WidgetRef ref, [
  TransactionRow? row,
  VoidCallback? onDelete,
  TransactionType? startType,
  int? startCategory,
  int? startAccount,
  BillToPay? pays,
  WishToBuy? buys,
]) async {
  final open = ref.read(transactionSheetOpenProvider.notifier);
  if (open.state) return false;
  open.state = true;
  final saved = await showTransactionSheet(
    context,
    existing: row,
    onDelete: onDelete,
    startType: startType,
    startCategory: startCategory,
    startAccount: startAccount,
    pays: pays,
    buys: buys,
  ).whenComplete(() => open.state = false);
  if (saved == null || !context.mounted) return saved != null;
  ref.read(pickedMonthProvider.notifier).state = Period.containing(
    saved.occurredAt,
    ref.read(salaryDayProvider).value,
  ).key;
  if (!ref.read(expenseFilterProvider).matches(saved.type, saved.categoryId)) {
    ref.read(expenseFilterProvider.notifier).state = ExpenseFilter.all;
  }
  if (!filterMatches(
    ref.read(categoryFilterProvider).value,
    saved.categoryId,
  )) {
    await ref.read(databaseProvider).setCategoryFilter(null);
  }
  final account = saved.accountId;
  if (account != null && account != ref.read(currentAccountProvider)?.id) {
    await ref.read(databaseProvider).setCurrentAccount(account);
  }
  return true;
}

class _TransactionSheet extends ConsumerStatefulWidget {
  const _TransactionSheet(
    this.existing,
    this.onDelete,
    this.startType,
    this.startCategory,
    this.startAccount,
    this.pays,
    this.buys,
  );

  final TransactionRow? existing;
  final VoidCallback? onDelete;
  final TransactionType? startType;
  final int? startCategory;
  final int? startAccount;
  final BillToPay? pays;
  final WishToBuy? buys;

  @override
  ConsumerState<_TransactionSheet> createState() => _TransactionSheetState();
}

enum _Field { name, note }

class _TransactionSheetState extends ConsumerState<_TransactionSheet>
    with SingleTickerProviderStateMixin {
  final _strip = ScrollController();
  final _title = TextEditingController();
  final _note = TextEditingController();
  // Taps here keep the field open: the field and its recent-values row.
  final _fieldGroup = Object();
  _Field? _editing;
  // The field drawn open or closing; stays set until the close animation ends.
  _Field? _shown;
  // SPEC 5.18 timing: one controller drives the field width, its outline,
  // the sibling chips' opacity and the recent-values row; closing also
  // decelerates, so it mirrors opening.
  late final _morph = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  late final _t = CurvedAnimation(
    parent: _morph,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeOutCubic.flipped,
  );
  final _focus = {_Field.name: FocusNode(), _Field.note: FocusNode()};
  late String _amount;
  late TransactionType _type;
  late int? _categoryId;
  // The one last used for this title. In force only until one is picked, and
  // only in a new row: a bank message is never categorised without a tap.
  int? _suggested;
  // Null until one is picked, which means the current one for a new row.
  late int? _accountId;
  // Null until the user picks one, or none.
  EventChoice? _pickedEvent;
  // Shown first in the strip. Not moved by a tap on the strip, so rows don't jump.
  late int? _stripFirst;
  // Holds the time of day too: kept on edit, and "now" for a new row.
  late DateTime _date;
  var _showRawText = false;
  String? _error;

  // An SMS row can stay uncategorised; SPEC 5.3 requires a category for manual.
  bool get _categoryRequired => !const [
    TransactionSource.sms,
    TransactionSource.email,
  ].contains(widget.existing?.source);

  @override
  void initState() {
    super.initState();
    _load();
    _title.addListener(_suggest);
    _note.addListener(_suggest);
  }

  int? get _category => _categoryId ?? _suggested;

  void _suggest() {
    if (widget.existing != null || _categoryId != null) return;
    final found = ref
        .read(categorySuggestionsProvider)
        .categoryFor(_type, name: _title.text, note: _note.text);
    if (found == _suggested) return;
    setState(() {
      _suggested = found;
      _error = null;
    });
    if (_strip.hasClients) _strip.jumpTo(0);
  }

  void _load() {
    final existing = widget.existing;
    final bill = widget.pays?.bill;
    final wish = widget.buys?.row;
    final paise =
        existing?.amountPaise ?? bill?.amountPaise ?? wish?.pricePaise.value;
    _amount = paise == null ? '' : Money.keypadText(paise);
    _title.text =
        existing?.counterparty ?? bill?.name ?? wish?.name.value ?? '';
    _note.text = existing?.note ?? '';
    _editing = _shown = null;
    _morph.value = 0;
    _type = existing?.type ?? widget.startType ?? TransactionType.debit;
    _categoryId = _stripFirst =
        existing?.categoryId ??
        widget.startCategory ??
        bill?.categoryId ??
        wish?.categoryId.value;
    _accountId =
        existing?.accountId ??
        widget.startAccount ??
        bill?.accountId ??
        wish?.accountId.value;
    _pickedEvent = null;
    _date = existing?.occurredAt ?? DateTime.now();
    _error = null;
    _suggested = null;
    _suggest();
  }

  @override
  void dispose() {
    _strip.dispose();
    _t.dispose();
    _morph.dispose();
    for (final node in _focus.values) {
      node.dispose();
    }
    _title.dispose();
    _note.dispose();
    super.dispose();
  }

  CategoryType get _categoryType => _type == TransactionType.debit
      ? CategoryType.expense
      : CategoryType.income;

  // The strip now lists the other type, so its selection would be invisible.
  void _toggleType() => setState(() {
    _type = _type == TransactionType.debit
        ? TransactionType.credit
        : TransactionType.debit;
    _categoryId = _stripFirst = _suggested = null;
    _suggest();
  });

  void _setAmount(String amount) => setState(() {
    _amount = amount;
    _error = null;
  });

  // Picking a category also confirms an open Name or Note (SPEC 5.18).
  void _setCategory(int id) {
    _collapse();
    setState(() {
      _categoryId = id;
      _error = null;
    });
  }

  void _open(_Field field) {
    if (_editing == field) return;
    // Another field still closing snaps shut, so only one row moves.
    if (_shown != field) _morph.value = 0;
    setState(() => _editing = _shown = field);
    // Focus, and so the keyboard, only once the field has widened, as in
    // reference 28. Bringing the keyboard up blocks frames on iOS, and doing it
    // at the start swallowed the whole widening on the iPhone.
    void focus() {
      if (mounted && _editing == field) _focus[field]!.requestFocus();
    }

    if (context.reduceMotion) {
      _morph.value = 1;
      focus();
    } else {
      _morph.forward().then((_) => focus());
    }
  }

  void _collapse() {
    final field = _editing;
    if (field == null) return;
    _focus[field]!.unfocus();
    setState(() => _editing = null);
    void done() {
      if (mounted && _editing == null) setState(() => _shown = null);
    }

    if (context.reduceMotion) {
      _morph.value = 0;
      done();
    } else {
      _morph.reverse().then((_) => done());
    }
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked != null) {
      setState(
        () => _date = _date.copyWith(
          year: picked.year,
          month: picked.month,
          day: picked.day,
        ),
      );
    }
  }

  Future<void> _pickFromGrid() async {
    final category = await showCategoryPicker(context, _categoryType);
    if (category == null || !mounted) return;
    _stripFirst = category.id;
    // The grid has its own Expense/Income toggle; the row follows it.
    _type = category.type == CategoryType.income
        ? TransactionType.credit
        : TransactionType.debit;
    _setCategory(category.id);
    if (_strip.hasClients) _strip.jumpTo(0);
  }

  Future<void> _pickAccount(List<Account> accounts, int? selected) async {
    final picked = await showAccountPicker(
      context,
      accounts: accounts,
      selected: selected,
    );
    if (picked != null && mounted) setState(() => _accountId = picked);
  }

  /// The trip this is saved in. A new expense joins the one on its day by
  /// itself, unless it pays a bill; income is only ever put in one by hand.
  ({int? id, bool auto}) _event(List<Event> events) {
    if (_pickedEvent case final picked?) return (id: picked.id, auto: false);
    final debit = _type == TransactionType.debit;
    if (widget.existing case final existing?) {
      return existing.eventAuto && !debit
          ? (id: null, auto: false)
          : (id: existing.eventId, auto: existing.eventAuto);
    }
    final id = debit && widget.pays == null
        ? autoEventIn(events, _date, _date)?.id
        : null;
    return (id: id, auto: id != null);
  }

  Future<void> _pickEvent(List<Event> events, int? selected) async {
    final picked = await showEventPicker(
      context,
      events: events,
      selected: selected,
    );
    if (picked != null && mounted) setState(() => _pickedEvent = picked);
  }

  void _delete() {
    Navigator.of(context).pop();
    widget.onDelete!();
  }

  /// A bank message can be money that was moved or invested, not spent.
  Future<void> _mark({required bool canTransfer}) async {
    final mark = !canTransfer
        ? showMarkInvestmentSheet
        : await showAppSheet<
            Future<bool> Function(BuildContext, TransactionRow)
          >(
            context,
            useSafeArea: true,
            builder: (sheet) => SafeArea(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(bottom: 16),
                child: Column(
                  children: [
                    for (final (icon, label, detail, action) in [
                      (
                        Icons.sync_alt,
                        'Mark as transfer',
                        'Between two of your accounts',
                        showMarkTransferSheet,
                      ),
                      (
                        Icons.show_chart,
                        'Mark as investment',
                        'A stock or fund you bought or sold',
                        showMarkInvestmentSheet,
                      ),
                    ])
                      ListTile(
                        leading: Icon(icon),
                        title: Text(label),
                        subtitle: Text(
                          detail,
                          style: Theme.of(sheet).textTheme.bodySmall,
                        ),
                        onTap: () => Navigator.of(sheet).pop(action),
                      ),
                  ],
                ),
              ),
            ),
          );
    if (mark == null || !mounted) return;
    final marked = await mark(context, widget.existing!);
    if (marked && mounted) Navigator.of(context).pop();
  }

  Future<void> _save() async {
    final paise = Money.tryParse(_amount);
    if (paise == null || paise == 0) {
      setState(() => _error = 'Enter an amount');
      return;
    }
    if (_category == null && _categoryRequired) {
      setState(() => _error = 'Pick a category');
      return;
    }
    final db = ref.read(databaseProvider);
    final accountId = _accountId ?? ref.read(currentAccountProvider)?.id;
    final event = _event(ref.read(eventListProvider).value ?? const []);
    final row = TransactionsCompanion(
      type: Value(_type),
      amountPaise: Value(paise),
      occurredAt: Value(_date),
      counterparty: Value(
        _title.text.trim().isEmpty ? null : _title.text.trim(),
      ),
      categoryId: Value(_category),
      note: Value(_note.text.trim().isEmpty ? null : _note.text.trim()),
      accountId: Value.absentIfNull(accountId),
      eventId: Value(event.id),
      eventAuto: Value(event.auto),
    );
    final existing = widget.existing;
    if (existing == null) {
      await db.transaction(() async {
        final id = await db.addTransaction(
          row.copyWith(source: const Value(TransactionSource.manual)),
        );
        final pays = widget.pays;
        if (pays != null && _type == TransactionType.debit) {
          await db.linkPayment(pays.bill.id, pays.month, id, byUser: true);
        }
        final buys = widget.buys;
        if (buys != null && _type == TransactionType.debit) {
          await db.saveWish(
            buys.row.copyWith(
              state: const Value(WishState.bought),
              askOn: const Value(null),
              decidedAt: Value(DateTime.now()),
            ),
            existing: buys.existing,
          );
        }
      });
    } else {
      await db.updateTransaction(existing.id, row);
    }
    if (mounted) {
      Navigator.of(context).pop((
        occurredAt: _date,
        type: _type,
        categoryId: _category,
        accountId: accountId,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    // They may load after the sheet has opened, with a name already in it.
    ref.listen(categorySuggestionsProvider, (_, _) => _suggest());
    final existing = widget.existing;
    final rawText = existing?.messageText;
    final last4 = existing?.accountLast4;
    final accountId = _accountId ?? ref.watch(currentAccountProvider)?.id;
    final accounts = [
      for (final a in ref.watch(accountsProvider).value ?? const <Account>[])
        if (!a.isArchived || a.id == accountId) a,
    ];
    final account = accounts.where((a) => a.id == accountId).firstOrNull;
    final canMark = existing?.rawText != null; // only a bank message
    // With another account for the money to be in.
    final canTransfer =
        canMark &&
        accounts.any((a) => a.id != existing!.accountId && !a.isArchived);
    final date = Period.shortDate(_date);
    final events = ref.watch(eventListProvider).value ?? const <Event>[];
    final eventId = _event(events).id;
    final event = events.where((e) => e.id == eventId).firstOrNull;
    final today = ref.watch(nowProvider);
    final showEvent =
        event != null || events.any((e) => e.runsOn(_date) || e.runsOn(today));
    final hero = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        KeypadAmount(_amount, onChanged: _setAmount),
        if (_error case final error?)
          Text(
            error,
            textAlign: TextAlign.center,
            style: TextStyle(color: context.palette.debit),
          ),
        if (_showRawText && rawText != null)
          SelectableText(
            rawText,
            maxLines: 4, // scrolls inside, never under the chips
            style: Theme.of(context).textTheme.bodySmall,
          ),
      ],
    );
    final chips = AnimatedBuilder(
      animation: _t,
      builder: (context, _) {
        double t(_Field f) => _shown == f ? _t.value : 0;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 4,
          children: [
            _withRecents(_Field.name, t(_Field.name), [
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
                label: Text(
                  _type == TransactionType.debit ? 'Expense' : 'Income',
                ),
                onPressed: _toggleType,
              ),
              if (rawText != null)
                ActionChip(
                  avatar: const Icon(Icons.sms_outlined, size: 18),
                  label: Text(existing!.messageLabel),
                  onPressed: () => setState(() => _showRawText = !_showRawText),
                ),
              if (showEvent)
                ActionChip(
                  avatar: event == null
                      ? const Icon(Icons.luggage_outlined, size: 18)
                      : Text(event.emoji, semanticsLabel: ''),
                  label: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 120),
                    child: Text(
                      event?.name ?? 'No trip',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  onPressed: () => _pickEvent(events, eventId),
                ),
            ]),
            _withRecents(_Field.note, t(_Field.note), [
              _morphRow(_Field.name, t(_Field.name), [
                if (accounts.length > 1)
                  ActionChip(
                    avatar: const Icon(Icons.account_balance, size: 18),
                    label: ConstrainedBox(
                      // Leaves Name its share of the row on a small iPhone.
                      constraints: const BoxConstraints(maxWidth: 120),
                      child: Text(
                        account?.name ?? 'Account',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    onPressed: () => _pickAccount(accounts, accountId),
                  )
                else if (last4 != null)
                  Chip(
                    avatar: const Icon(Icons.account_balance, size: 18),
                    label: Text('A/c $last4'),
                  ),
              ]),
            ]),
            _morphRow(_Field.note, t(_Field.note), const []),
          ],
        );
      },
    );
    Widget keypad({bool compact = false}) => ExcludeSemantics(
      excluding: _editing != null,
      child: AmountKeypad(
        compact: compact,
        onKey: (key) => _setAmount(Money.keypadPress(_amount, key)),
        onSubmit: _save,
      ),
    );
    // The keyboard's top edge above the body's bottom, which stays put
    // (maintainBottomViewPadding). Only the small-screen layout uses it.
    final keyboard = math.max(
      0.0,
      MediaQuery.viewInsetsOf(context).bottom -
          math.max(MediaQuery.viewPaddingOf(context).bottom, 16),
    );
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
              Semantics(
                label: existing == null
                    ? 'Add transaction'
                    : 'Edit transaction',
                container: true,
                child: Row(
                  spacing: 8,
                  children: [
                    _RoundIcon(Icons.refresh, 'Reset', () => setState(_load)),
                    Expanded(
                      child: Center(
                        child: canMark
                            ? TextButton.icon(
                                icon: Icon(
                                  canTransfer
                                      ? Icons.sync_alt
                                      : Icons.show_chart,
                                  size: 18,
                                ),
                                label: Text(
                                  canTransfer
                                      ? 'Mark as…'
                                      : 'Mark as investment',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                onPressed: () =>
                                    _mark(canTransfer: canTransfer),
                              )
                            : null,
                      ),
                    ),
                    if (widget.onDelete != null)
                      _RoundIcon(Icons.delete_outline, 'Delete', _delete),
                  ],
                ),
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) {
                    // An iPhone SE, landscape or large text cannot fit the fixed
                    // layout, so the amount and chips scroll; the category
                    // strip stays in view, as a category is required.
                    final small = box.maxHeight < _minStackHeight;
                    if (small || largeText(context)) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 8,
                        children: [
                          Expanded(
                            child: SingleChildScrollView(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                spacing: 8,
                                children: [hero, chips],
                              ),
                            ),
                          ),
                          _categoryStrip(),
                          Padding(
                            padding: EdgeInsets.only(
                              bottom: math.max(
                                0,
                                keyboard -
                                    (small
                                        ? AmountKeypad.compactHeight
                                        : AmountKeypad.height),
                              ),
                            ),
                            child: keypad(compact: small),
                          ),
                        ],
                      );
                    }
                    // SPEC 5.18: nothing moves for the keyboard. The amount
                    // is pinned from the top, the keypad and chips from the
                    // bottom; the keyboard slides over the keypad and the
                    // lower part of the strip, as in reference 28.
                    return Stack(
                      children: [
                        Positioned(
                          top: _heroTop,
                          left: 0,
                          right: 0,
                          child: hero,
                        ),
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: keypad(),
                        ),
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: AmountKeypad.height + 8,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            spacing: 8,
                            children: [chips, _categoryStrip()],
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Where the amount sits below the header; clear of the chips with the
  /// keyboard up on an iPhone 15.
  static const _heroTop = 40.0;

  /// Below this the fixed layout would overlap.
  static const _minStackHeight = 560.0;

  /// Chips in a row; while [field] opens, its recent values fade in over them.
  /// The chips stay in the tree, so nothing around them moves.
  Widget _withRecents(_Field field, double t, List<Widget> chips) {
    // Recents start 20 ms of the 220 behind the field.
    final shown = ((t - 20 / 220) / (200 / 220)).clamp(0.0, 1.0);
    return Stack(
      children: [
        Opacity(
          opacity: _siblingOpacity(t),
          child: IgnorePointer(
            ignoring: t > 0,
            child: Wrap(spacing: 8, runSpacing: 4, children: chips),
          ),
        ),
        if (t > 0)
          Positioned.fill(
            child: Opacity(
              opacity: shown,
              child: Transform.translate(
                offset: Offset(0, 6 * (1 - shown)),
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: _RecentValues(
                    controller: field == _Field.name ? _title : _note,
                    groupId: _fieldGroup,
                    values:
                        ref
                            .watch(
                              recentTextsProvider((
                                type: _type,
                                notes: field == _Field.note,
                                accountId:
                                    _accountId ??
                                    ref.watch(currentAccountProvider)?.id,
                              )),
                            )
                            .value ??
                        const [],
                    onPicked: _collapse,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// Faded out by 150 ms of the 220.
  static double _siblingOpacity(double t) =>
      1 - (t * 220 / 150).clamp(0.0, 1.0);

  /// The [field] chip grows from its own place to the full row, over
  /// [siblings], which stay where they are and fade (SPEC 5.18 timing).
  Widget _morphRow(_Field field, double t, List<Widget> siblings) {
    final controller = field == _Field.name ? _title : _note;
    final label = field == _Field.name ? 'Name' : 'Note';
    final icon = field == _Field.name ? Icons.edit_note : Icons.notes;
    final palette = context.palette;
    // The field stays up while closing, so its outline can fade with the rest.
    final pill = _shown == field
        ? ConstrainedBox(
            // At least the chip's 48, so the rows do not move as it opens.
            constraints: const BoxConstraints(minHeight: 48),
            child: Align(
              alignment: Alignment.centerLeft,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(AppRadii.chip),
                child: TextField(
                  controller: controller,
                  focusNode: _focus[field],
                  groupId: _fieldGroup,
                  minLines: 1,
                  // One line while it moves, so nothing wraps mid-animation.
                  maxLines: field == _Field.note && t == 1 ? 4 : 1,
                  keyboardType: field == _Field.note
                      ? TextInputType.multiline
                      : TextInputType.text,
                  textInputAction: field == _Field.note
                      ? TextInputAction.newline
                      : TextInputAction.done,
                  textCapitalization: TextCapitalization.sentences,
                  // Chip-label size, so the text does not jump as it opens.
                  style: Theme.of(context).textTheme.labelLarge,
                  decoration: InputDecoration(
                    hintText: label,
                    hintMaxLines: 1,
                    hintStyle: Theme.of(context).textTheme.labelLarge?.copyWith(
                      color: palette.textSecondary,
                      overflow: TextOverflow.clip,
                    ),
                    isDense: true,
                    filled: true,
                    fillColor: palette.surface,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    prefixIcon: Icon(icon, size: 18),
                    prefixIconConstraints: const BoxConstraints(minWidth: 40),
                    // Shown while there is text; sized to the field's 36 so the
                    // field does not grow when it appears.
                    suffixIcon: ValueListenableBuilder(
                      valueListenable: controller,
                      builder: (context, value, _) => value.text.isEmpty
                          ? const SizedBox.shrink()
                          // In the field's tap group: TextField counts only its
                          // text as inside, so this tap would close it.
                          : TapRegion(
                              groupId: _fieldGroup,
                              child: IconButton(
                                tooltip: 'Clear',
                                iconSize: 18,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints.tightFor(
                                  width: 36,
                                  height: 36,
                                ),
                                color: palette.textSecondary,
                                style: IconButton.styleFrom(
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                                icon: const Icon(Icons.cancel),
                                onPressed: controller.clear,
                              ),
                            ),
                    ),
                    suffixIconConstraints: const BoxConstraints(),
                    enabledBorder: _fieldBorder(context, t),
                    focusedBorder: _fieldBorder(context, t),
                  ),
                  onTap: () => _open(field),
                  onSubmitted: (_) => _collapse(),
                  onTapOutside: (_) {
                    if (_editing == field) _collapse();
                  },
                ),
              ),
            ),
          )
        : _TextChip(
            icon,
            label,
            controller.text,
            onPressed: () => _open(field),
            onClear: () => setState(controller.clear),
          );
    return _MorphRow(
      t: t,
      siblings: Opacity(
        opacity: _siblingOpacity(t),
        child: IgnorePointer(
          ignoring: t > 0,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: siblings,
          ),
        ),
      ),
      rest: _TextChip(
        icon,
        label,
        controller.text,
        tooltip: false,
        onPressed: () {},
        onClear: () {},
      ),
      pill: pill,
    );
  }

  Widget _categoryStrip() {
    final all = ref.watch(categoriesProvider).value ?? const <Category>[];
    final categories = pickableCategories(all, _categoryType);
    final first = _stripFirst ?? _suggested;
    return Row(
      spacing: 8,
      children: [
        Expanded(
          child: Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              border: Border.all(color: context.palette.surfaceRaised),
              borderRadius: BorderRadius.circular(AppRadii.round),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(AppRadii.round),
              child: SingleChildScrollView(
                controller: _strip,
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final c in [
                      // First also when archived or of the other type: an older
                      // row may hold such a category.
                      ...all.where((c) => c.id == first),
                      ...categories.where((c) => c.id != first),
                    ])
                      _StripItem(
                        category: c,
                        selected: c.id == _category,
                        suggested: _categoryId == null && c.id == _suggested,
                        onTap: () => _setCategory(c.id),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        _RoundIcon(Icons.grid_view, 'All categories', _pickFromGrid),
      ],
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

class _StripItem extends StatelessWidget {
  const _StripItem({
    required this.category,
    required this.selected,
    required this.suggested,
    required this.onTap,
  });

  final Category category;
  final bool selected;
  final bool suggested;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: selected,
    child: Material(
      color: selected ? context.palette.surfaceRaised : Colors.transparent,
      borderRadius: BorderRadius.circular(AppRadii.round),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Text.rich(
            TextSpan(
              text: '${category.emoji}  ${category.name}',
              children: [
                if (suggested)
                  TextSpan(
                    text: '  Suggested',
                    style: TextStyle(
                      fontSize: 12,
                      color: context.palette.textSecondary,
                    ),
                  ),
              ],
            ),
            style: TextStyle(
              color: selected
                  ? context.palette.textPrimary
                  : context.palette.textSecondary,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ),
    ),
  );
}

/// Shows [value]'s first line, or [label] when empty. Long-press clears it.
class _TextChip extends StatelessWidget {
  const _TextChip(
    this.icon,
    this.label,
    this.value, {
    required this.onPressed,
    required this.onClear,
    this.tooltip = true,
  });

  final bool tooltip;

  final IconData icon;
  final String label;
  final String value;
  final VoidCallback onPressed;
  final VoidCallback onClear;

  // Drawn by hand, not an ActionChip, so the pill stretches to the width the
  // close animation gives it (reference 28); sized to match the other chips.
  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final chip = Theme.of(context).chipTheme;
    final pill = Semantics(
      button: true,
      onLongPressHint: value.isEmpty ? null : 'Clear',
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Material(
          color: chip.backgroundColor,
          shape: chip.shape,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            onLongPress: value.isEmpty ? null : onClear,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 16, 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 8,
                children: [
                  Icon(icon, size: 18, color: palette.textSecondary),
                  Flexible(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 140),
                      child: Text(
                        value.isEmpty ? label : value.split('\n').first,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(
                          color: value.isEmpty
                              ? palette.textSecondary
                              : palette.textPrimary,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return tooltip
        ? Tooltip(
            message: label,
            triggerMode: TooltipTriggerMode.manual,
            child: pill,
          )
        : pill;
  }
}

/// The focus outline fades in with the field's width ([t]).
OutlineInputBorder _fieldBorder(BuildContext context, double t) =>
    OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppRadii.chip),
      borderSide: BorderSide(
        color: context.palette.textSecondary.withValues(alpha: t),
      ),
    );

/// SPEC 5.18: past values for the open field, filtered by what is typed.
class _RecentValues extends StatelessWidget {
  const _RecentValues({
    required this.controller,
    required this.groupId,
    required this.values,
    required this.onPicked,
  });

  final TextEditingController controller;
  final Object groupId;
  final List<String> values;
  final VoidCallback onPicked;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: controller,
    builder: (context, value, _) {
      final typed = value.text.trim().toLowerCase();
      final matches = values
          .where(
            (v) =>
                v.toLowerCase() != typed && v.toLowerCase().startsWith(typed),
          )
          .take(10)
          .toList();
      if (matches.isEmpty) return const SizedBox.shrink();
      return TapRegion(
        groupId: groupId,
        child: SingleChildScrollView(
          key: const Key('recent-values'),
          scrollDirection: Axis.horizontal,
          child: Row(
            spacing: 8,
            children: [
              for (final v in matches)
                ActionChip(
                  // Outlined and see-through, as in reference 28.
                  backgroundColor: Colors.transparent,
                  side: BorderSide(color: context.palette.surfaceRaised),
                  visualDensity: VisualDensity.compact,
                  labelStyle: TextStyle(color: context.palette.textSecondary),
                  label: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 200),
                    child: Text(
                      v.split('\n').first,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  onPressed: () {
                    controller.text = v;
                    onPicked();
                  },
                ),
            ],
          ),
        ),
      );
    },
  );
}

/// Lays out [siblings] at the start, then [pill]: at t = 0 the pill sits after
/// the siblings at [rest]'s natural width; at t = 1 it covers the whole row.
/// The siblings never move, so the row's layout does not shift. [rest] is the
/// closed chip, laid out only to be measured and never shown.
class _MorphRow extends MultiChildRenderObjectWidget {
  _MorphRow({
    required this.t,
    required Widget siblings,
    required Widget rest,
    required Widget pill,
  }) : super(children: [siblings, rest, pill]);

  final double t;

  @override
  _RenderMorphRow createRenderObject(BuildContext context) =>
      _RenderMorphRow(t);

  @override
  void updateRenderObject(BuildContext context, _RenderMorphRow render) =>
      render.t = t;
}

class _MorphData extends ContainerBoxParentData<RenderBox> {}

class _RenderMorphRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _MorphData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _MorphData> {
  _RenderMorphRow(this._t);

  double _t;
  set t(double value) {
    if (value == _t) return;
    _t = value;
    markNeedsLayout();
  }

  RenderBox get _siblings => firstChild!;
  RenderBox get _rest => childAfter(_siblings)!;
  RenderBox get _pill => lastChild!;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _MorphData) child.parentData = _MorphData();
  }

  @override
  void performLayout() {
    final full = constraints.maxWidth;
    final loose = BoxConstraints(maxWidth: full);
    _siblings.layout(loose, parentUsesSize: true);
    _rest.layout(loose, parentUsesSize: true);
    final start = _siblings.size.width == 0 ? 0.0 : _siblings.size.width + 8;
    final rest = math.min(_rest.size.width, full - start);
    _pill.layout(
      BoxConstraints.tightFor(width: rest + (full - rest) * _t),
      parentUsesSize: true,
    );
    final height = math.max(_siblings.size.height, _pill.size.height);
    size = constraints.constrain(Size(full, height));
    (_siblings.parentData! as _MorphData).offset = Offset(
      0,
      (height - _siblings.size.height) / 2,
    );
    (_pill.parentData! as _MorphData).offset = Offset(
      start * (1 - _t),
      (height - _pill.size.height) / 2,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    for (final child in [_siblings, _pill]) {
      context.paintChild(
        child,
        offset + (child.parentData! as _MorphData).offset,
      );
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    for (final child in [_pill, _siblings]) {
      final at = (child.parentData! as _MorphData).offset;
      final hit = result.addWithPaintOffset(
        offset: at,
        position: position,
        hitTest: (result, local) => child.hitTest(result, position: local),
      );
      if (hit) return true;
    }
    return false;
  }

  @override
  void visitChildrenForSemantics(RenderObjectVisitor visitor) {
    visitor(_siblings);
    visitor(_pill);
  }
}
