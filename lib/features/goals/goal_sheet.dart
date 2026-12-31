import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/glass.dart';
import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/ledger.dart';
import '../../data/providers.dart';
import '../../domain/categories.dart';
import '../../domain/goals.dart';
import '../../domain/models.dart';
import '../budgets/category_edit_sheet.dart';
import '../budgets/category_picker.dart';
import '../settings/account_edit_sheet.dart';
import '../settings/account_picker.dart';

const _goalEmoji = '🎯';

/// No larger than the account's own name.
const _nestedText = TextStyle(fontSize: 15, fontWeight: FontWeight.w400);

String _savedOf(GoalPlan plan) =>
    '${Money.short(plan.saved)} of ${Money.short(plan.target)}';

/// What the user picked: a goal, or none.
typedef GoalChoice = ({int? id});

/// Null when dismissed. [none] adds a first row that picks no goal.
Future<GoalChoice?> showGoalPicker(
  BuildContext context, {
  required List<GoalFigures> goals,
  int? selected,
  bool none = false,
}) => showAppSheet<GoalChoice>(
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
            if (none)
              ListTile(
                leading: const RingAvatar('🚫', null),
                title: const Text('No goal'),
                trailing: check(null),
                onTap: () => Navigator.of(sheet).pop((id: null)),
              ),
            for (final GoalFigures(:goal, :plan) in goals)
              ListTile(
                leading: RingAvatar(goal.emoji, goal.color),
                title: Text(
                  goal.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  _savedOf(plan),
                  style: Theme.of(sheet).textTheme.bodySmall,
                ),
                trailing: none ? check(goal.id) : null,
                onTap: () => Navigator.of(sheet).pop((id: goal.id)),
              ),
          ],
        ),
      ),
    );
  },
);

/// A goal with its bar. A tap edits it. [nested] is for one under its account,
/// which must not look like another account.
class GoalTile extends ConsumerWidget {
  const GoalTile(this.figures, {super.key, this.note, this.nested = false});

  final GoalFigures figures;
  final String? note;
  final bool nested;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final GoalFigures(:goal, :plan) = figures;
    final caption = Theme.of(context).textTheme.bodySmall;
    return ListTile(
      contentPadding: nested
          ? const EdgeInsets.only(left: 28, right: 16)
          : null,
      leading: nested
          ? Text(
              goal.emoji,
              style: const TextStyle(fontSize: 20),
              semanticsLabel: '',
            )
          : RingAvatar(goal.emoji, goal.color),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 6,
        children: [
          NameAndAmounts(
            name: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  goal.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: nested ? _nestedText : null,
                ),
                Text(_savedOf(plan), style: caption),
              ],
            ),
            amounts: Text(
              '${plan.percent}%',
              style: nested ? _nestedText : null,
            ),
          ),
          LinearProgressIndicator(
            value: plan.percent / 100,
            color: context.palette.income,
            backgroundColor: context.palette.surfaceRaised,
          ),
          if (note case final note?) Text(note, style: caption),
        ],
      ),
      onTap: () => editGoal(context, ref, figures),
    );
  }
}

/// What the goal sheet did. [deleted] has the transfers it unmarked.
typedef GoalResult = ({int id, List<int>? deleted});

/// Changes a goal, starting on another [planned] if given, or deletes it with
/// Undo.
Future<void> editGoal(
  BuildContext context,
  WidgetRef ref,
  GoalFigures figures, {
  int? planned,
}) async {
  final goal = figures.goal;
  final db = ref.read(databaseProvider);
  final messenger = ScaffoldMessenger.of(context);
  final result = await showGoalSheet(
    context,
    account: goal.fromAccountId,
    existing: figures,
    planned: planned,
  );
  final ids = result?.deleted;
  if (ids == null || !messenger.mounted) return;
  messenger
    ..clearSnackBars()
    ..showSnackBar(
      SnackBar(
        content: Text('${goal.name} deleted. Its transfers are kept.'),
        duration: const Duration(seconds: 5),
        persist: false, // an action otherwise keeps it up indefinitely
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () => db.restoreGoal(goal, ids),
        ),
      ),
    );
}

/// Add a goal that [account] pays for, starting on what is given, or edit
/// [existing] (SPEC 5.33). Null when dismissed or only archived.
Future<GoalResult?> showGoalSheet(
  BuildContext context, {
  required int account,
  GoalFigures? existing,
  String? name,
  String? emoji,
  int? target,
  int? planned,
}) => showAppSheet<GoalResult>(
  context,
  useSafeArea: true,
  builder: (_) => _GoalSheet(
    account: account,
    existing: existing,
    name: name,
    emoji: emoji,
    target: target,
    planned: planned,
  ),
);

class _GoalSheet extends ConsumerStatefulWidget {
  const _GoalSheet({
    required this.account,
    required this.existing,
    required this.name,
    required this.emoji,
    required this.target,
    required this.planned,
  });

  final int account;
  final GoalFigures? existing;
  final String? name;
  final String? emoji;
  final int? target;
  final int? planned;

  @override
  ConsumerState<_GoalSheet> createState() => _GoalSheetState();
}

class _GoalSheetState extends ConsumerState<_GoalSheet> with LookFields {
  final _target = TextEditingController();
  final _start = TextEditingController();
  final _planned = TextEditingController();
  late final _goal = widget.existing?.goal;
  late var _payer = _goal?.fromAccountId ?? widget.account;

  /// Null until picked, which means the first savings account.
  late var _keptIn = _goal?.accountId;
  var _busy = false; // a second tap during the pop would close the page below

  @override
  void initState() {
    super.initState();
    String text(int? paise) =>
        (paise ?? 0) == 0 ? '' : Money.keypadText(paise!);
    name.text = _goal?.name ?? widget.name ?? '';
    emoji = _goal?.emoji ?? widget.emoji ?? _goalEmoji;
    color = _goal?.color ?? defaultCategoryColor;
    _target.text = text(_goal?.targetPaise ?? widget.target);
    _start.text = text(_goal?.startPaise);
    _planned.text = text(widget.planned ?? _goal?.plannedPaise);
  }

  @override
  void dispose() {
    _target.dispose();
    _start.dispose();
    _planned.dispose();
    super.dispose();
  }

  /// Blank is nothing; null is not an amount.
  static int? _paise(TextEditingController field) =>
      field.text.trim().isEmpty ? 0 : Money.tryParse(field.text);

  /// What is typed so far, null while it is not all amounts or has no target.
  GoalPlan? get _plan => switch ((
    _paise(_target),
    _paise(_start),
    _paise(_planned),
  )) {
    (final target?, final start?, final planned?) when target > 0 => GoalPlan(
      target: target,
      start: start,
      planned: planned,
      moves: widget.existing?.plan.moves ?? const [],
    ),
    _ => null,
  };

  Future<void> _run(Future<GoalResult?> Function(AppDatabase db) action) async {
    if (_busy) return;
    setState(() => _busy = true);
    var done = false;
    GoalResult? result;
    try {
      result = await action(ref.read(databaseProvider));
      done = true;
    } finally {
      if (mounted && !done) setState(() => _busy = false);
    }
    if (mounted) Navigator.of(context).pop(result);
  }

  Future<GoalResult> _save(AppDatabase db, GoalPlan plan, int keptIn) async {
    HapticFeedback.mediumImpact();
    final id = await db.saveGoal(
      GoalsCompanion(
        accountId: Value(keptIn),
        fromAccountId: Value(_payer),
        name: Value(name.text.trim()),
        emoji: Value(emoji),
        color: Value(color),
        targetPaise: Value(plan.target),
        startPaise: Value(plan.start),
        plannedPaise: Value(plan.planned),
      ),
      existing: _goal,
    );
    return (id: id, deleted: null);
  }

  Future<void> _pick(
    List<Account> accounts,
    int? selected,
    ValueChanged<int> onPicked,
  ) async {
    closeEmojiKeyboard();
    final picked = await showAccountPicker(
      context,
      accounts: accounts,
      selected: selected,
    );
    if (picked != null && mounted) setState(() => onPicked(picked));
  }

  Widget _amount(
    String key,
    TextEditingController field,
    String label, [
    String? helper,
  ]) => TextField(
    key: Key(key),
    controller: field,
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
    inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[\d.,]'))],
    decoration: InputDecoration(
      labelText: label,
      prefixText: '₹',
      helperText: helper,
      helperMaxLines: 3,
      filled: true,
      fillColor: context.palette.surfaceRaised,
      // Not an outline, on whose edge the label would sit.
      border: UnderlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadii.chip),
        borderSide: BorderSide.none,
      ),
    ),
    onTap: closeEmojiKeyboard,
    onChanged: (_) => setState(() {}),
  );

  static String _pace(GoalPlan? plan) => switch (plan) {
    null => 'Kept back from what is safe to spend until you transfer it.',
    GoalPlan(isReached: true) => 'It is reached.',
    GoalPlan(periodsLeft: null) => 'Blank keeps nothing back.',
    GoalPlan(periodsLeft: 1) => 'Reached in 1 month at this pace.',
    GoalPlan(:final periodsLeft) =>
      'Reached in $periodsLeft months at this pace.',
  };

  @override
  Widget build(BuildContext context) {
    final goal = _goal;
    List<Account> of(AccountKind kind, int? selected) => [
      for (final a in ref.watch(accountsProvider).value ?? const <Account>[])
        if (a.id == selected || a.kind == kind && !a.isArchived) a,
    ];
    final savings = of(AccountKind.savings, _keptIn);
    final payers = of(AccountKind.salary, _payer);
    String nameOf(List<Account> accounts, int? id) =>
        accounts.where((a) => a.id == id).firstOrNull?.name ?? '';
    final keptIn = _keptIn ?? savings.firstOrNull?.id;
    // Its transfers went to that account, and would no longer count.
    final fixed = widget.existing?.transfers.isNotEmpty ?? false;
    final plan = _plan;
    final canSave =
        name.text.trim().isNotEmpty && plan != null && keptIn != null && !_busy;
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
                goal == null ? 'Add goal' : 'Edit goal',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (keptIn == null) ...[
                const Text(
                  'A goal is kept in a savings account, and you have none yet. '
                  'Add one first.',
                  textAlign: TextAlign.center,
                ),
                FilledButton(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(52),
                  ),
                  onPressed: () => showAccountSheet(context),
                  child: const Text('Add account'),
                ),
              ] else ...[
                lookRow(
                  hint: 'Name, such as New laptop',
                  autofocus: false,
                  taken: false,
                ),
                if (showPalette) swatches(),
                _amount('goal-target', _target, 'Target'),
                _amount(
                  'goal-start',
                  _start,
                  'Already saved',
                  'Without what you transfer to it in Paisa.',
                ),
                _amount('goal-planned', _planned, 'Every month', _pace(plan)),
                GroupedCard(
                  margin: EdgeInsets.zero,
                  children: [
                    ListTile(
                      title: const Text('Kept in'),
                      subtitle: fixed
                          ? Text('Fixed, as it has transfers', style: caption)
                          : null,
                      trailing: value(nameOf(savings, keptIn)),
                      onTap: fixed || savings.length < 2
                          ? null
                          : () => _pick(savings, keptIn, (id) => _keptIn = id),
                    ),
                    if (payers.length > 1)
                      ListTile(
                        title: const Text('Paid by'),
                        trailing: value(nameOf(payers, _payer)),
                        onTap: () => _pick(payers, _payer, (id) => _payer = id),
                      ),
                  ],
                ),
                Row(
                  spacing: 8,
                  children: [
                    if (goal != null)
                      Expanded(
                        child: SecondaryButton(
                          label: 'Delete',
                          onPressed: () => _run(
                            (db) async => (
                              id: goal.id,
                              deleted: await db.deleteGoal(goal.id),
                            ),
                          ),
                        ),
                      ),
                    Expanded(
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(52),
                        ),
                        onPressed: canSave
                            ? () => _run((db) => _save(db, plan, keptIn))
                            : null,
                        child: Text(goal == null ? 'Add' : 'Save'),
                      ),
                    ),
                  ],
                ),
                if (goal != null)
                  TextButton(
                    onPressed: () => _run((db) async {
                      await db.setGoalArchived(goal.id, !goal.isArchived);
                      return null;
                    }),
                    child: Text(goal.isArchived ? 'Unarchive' : 'Archive'),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
