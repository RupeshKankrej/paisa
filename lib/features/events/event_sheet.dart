import 'dart:math';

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
import '../../domain/categories.dart';
import '../../domain/models.dart';
import '../budgets/category_edit_sheet.dart';
import '../budgets/category_picker.dart';
import '../goals/goal_sheet.dart';
import '../settings/account_picker.dart';

const _eventEmoji = '🧳';

String _dates(DateTime start, DateTime end) => DateUtils.isSameDay(start, end)
    ? Period.shortDate(start)
    : '${Period.shortDate(start)} – ${Period.shortDate(end)}';

/// '25 Jan – 3 Feb'.
String eventDates(Event event) => _dates(event.startsOn, event.endsOn);

/// What the user picked for a transaction: an event, or none.
typedef EventChoice = ({int? id});

/// The event a transaction is part of (SPEC 5.30). Null when dismissed.
Future<EventChoice?> showEventPicker(
  BuildContext context, {
  required List<Event> events,
  required int? selected,
}) => showAppSheet<EventChoice>(
  context,
  useSafeArea: true,
  builder: (sheet) {
    Widget? check(int? id) => id == selected
        ? const Icon(Icons.check, semanticLabel: 'Selected')
        : null;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(
          children: [
            ListTile(
              leading: const RingAvatar('🚫', null),
              title: const Text('No trip'),
              trailing: check(null),
              onTap: () => Navigator.of(sheet).pop((id: null)),
            ),
            for (final e in events.reversed)
              ListTile(
                leading: RingAvatar(e.emoji, e.color),
                title: Text(
                  e.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  eventDates(e),
                  style: Theme.of(sheet).textTheme.bodySmall,
                ),
                trailing: check(e.id),
                onTap: () => Navigator.of(sheet).pop((id: e.id)),
              ),
          ],
        ),
      ),
    );
  },
);

/// What the event sheet did. [deleted] has the expenses it unmarked.
typedef EventResult = ({int id, List<TransactionRow>? deleted});

/// Add an event that [account] pays for, or edit [existing] (SPEC 5.30). Null
/// when dismissed.
Future<EventResult?> showEventSheet(
  BuildContext context, {
  required int account,
  Event? existing,
}) => showAppSheet<EventResult>(
  context,
  useSafeArea: true,
  builder: (_) => _EventSheet(account, existing),
);

class _EventSheet extends ConsumerStatefulWidget {
  const _EventSheet(this.account, this.existing);

  final int account;
  final Event? existing;

  @override
  ConsumerState<_EventSheet> createState() => _EventSheetState();
}

class _EventSheetState extends ConsumerState<_EventSheet> with LookFields {
  final _budget = TextEditingController();
  late var _accountId = widget.existing?.accountId ?? widget.account;
  late var _autoAdd = widget.existing?.autoAdd ?? true;
  late var _outsideLimits = widget.existing?.outsideLimits ?? true;
  late DateTimeRange? _range = switch (widget.existing) {
    final e? => DateTimeRange(
      start: DateUtils.dateOnly(e.startsOn),
      end: DateUtils.dateOnly(e.endsOn),
    ),
    null => null,
  };
  var _busy = false; // a second tap during the pop would close the page below

  @override
  void initState() {
    super.initState();
    final event = widget.existing;
    name.text = event?.name ?? '';
    emoji = event?.emoji ?? _eventEmoji;
    color = event?.color ?? defaultCategoryColor;
    _budget.text = event == null ? '' : Money.keypadText(event.budgetPaise);
  }

  @override
  void dispose() {
    _budget.dispose();
    super.dispose();
  }

  Future<void> _run(Future<EventResult> Function(AppDatabase db) action) async {
    setState(() => _busy = true);
    EventResult? result;
    try {
      result = await action(ref.read(databaseProvider));
    } finally {
      if (mounted && result == null) setState(() => _busy = false);
    }
    if (mounted) Navigator.of(context).pop(result);
  }

  Future<EventResult> _save(AppDatabase db) async {
    HapticFeedback.mediumImpact();
    final id = await db.saveEvent(
      EventsCompanion(
        accountId: Value(_accountId),
        name: Value(name.text.trim()),
        emoji: Value(emoji),
        color: Value(color),
        budgetPaise: Value(Money.tryParse(_budget.text)!),
        startsOn: Value(_range!.start),
        endsOn: Value(_range!.end),
        autoAdd: Value(_autoAdd),
        outsideLimits: Value(_outsideLimits),
      ),
      existing: widget.existing,
    );
    return (id: id, deleted: null);
  }

  Future<void> _pickDates() async {
    closeEmojiKeyboard();
    FocusScope.of(context).unfocus();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      currentDate: ref.read(nowProvider),
      initialDateRange: _range,
    );
    if (picked != null && mounted) setState(() => _range = picked);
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

  Future<void> _budgetFrom(List<GoalFigures> goals) async {
    closeEmojiKeyboard();
    final id = (await showGoalPicker(context, goals: goals))?.id;
    if (id == null || !mounted) return;
    final saved = goals.firstWhere((g) => g.goal.id == id).plan.saved;
    setState(() => _budget.text = Money.keypadText(max(0, saved)));
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    final accounts = [
      for (final a in ref.watch(accountsProvider).value ?? const <Account>[])
        if (a.id == _accountId || !a.isArchived) a,
    ];
    final account = accounts.where((a) => a.id == _accountId).firstOrNull;
    final goals = account?.kind == AccountKind.savings
        ? goalsIn(ref.watch(goalsProvider) ?? const [], account!.id)
        : const <GoalFigures>[];
    final range = _range;
    // Two that add by themselves cannot share a day.
    final other = range == null
        ? null
        : autoEventIn(
            ref.watch(eventListProvider).value ?? const [],
            range.start,
            range.end,
            except: existing?.id,
          );
    final canSave =
        name.text.trim().isNotEmpty &&
        (Money.tryParse(_budget.text) ?? 0) > 0 &&
        range != null &&
        !_busy;
    final caption = Theme.of(context).textTheme.bodySmall;
    Widget value(String text) => ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 200),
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
                existing == null ? 'Add trip or event' : 'Edit trip or event',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
              lookRow(
                hint: 'Name, such as Goa trip',
                autofocus: false,
                taken: false,
              ),
              if (showPalette) swatches(),
              TextField(
                key: const Key('event-budget'),
                controller: _budget,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[\d.,]')),
                ],
                decoration: InputDecoration(
                  hintText: 'Budget',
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
              GroupedCard(
                margin: EdgeInsets.zero,
                children: [
                  ListTile(
                    title: const Text('Dates'),
                    trailing: value(
                      range == null
                          ? 'First and last day'
                          : _dates(range.start, range.end),
                    ),
                    onTap: _pickDates,
                  ),
                  if (accounts.length > 1)
                    ListTile(
                      title: const Text('Paid by'),
                      trailing: value(account?.name ?? ''),
                      onTap: () => _pickAccount(accounts),
                    ),
                  if (goals.isNotEmpty)
                    ListTile(
                      title: const Text('Budget from a goal'),
                      subtitle: Text(
                        'Starts the budget at what it has saved.',
                        style: caption,
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: () => _budgetFrom(goals),
                    ),
                  SwitchListTile(
                    title: const Text('Add new expenses by itself'),
                    subtitle: Text(
                      other == null
                          ? 'Those dated on its days, from any account. Bills '
                                'stay out.'
                          : 'Off, as ${other.name} already does on some of '
                                'these days.',
                      style: caption,
                    ),
                    value: _autoAdd && other == null,
                    onChanged: other == null
                        ? (on) => setState(() => _autoAdd = on)
                        : null,
                  ),
                  SwitchListTile(
                    title: const Text('Keep out of monthly limits'),
                    subtitle: Text(
                      'It still counts in what the month spent.',
                      style: caption,
                    ),
                    value: _outsideLimits,
                    onChanged: (on) => setState(() => _outsideLimits = on),
                  ),
                ],
              ),
              Row(
                spacing: 8,
                children: [
                  if (existing != null)
                    Expanded(
                      child: SecondaryButton(
                        label: 'Delete',
                        onPressed: () {
                          if (_busy) return;
                          _run(
                            (db) async => (
                              id: existing.id,
                              deleted: await db.deleteEvent(existing.id),
                            ),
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
