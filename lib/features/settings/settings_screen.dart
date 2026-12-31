import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/amount_dialog.dart';
import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/price_updates.dart';
import '../../data/providers.dart';
import '../../domain/models.dart';
import '../bills/plan_screen.dart';
import '../budgets/manage_categories_screen.dart';
import '../ingest/messages_screen.dart';
import '../insights/insights_screen.dart';
import '../investments/prices_screen.dart';
import 'data_section.dart';
import '../../app/glass.dart';

// The day in the SPEC 5.1 sample.
const _defaultSalaryDay = 28;

/// Matches pubspec.yaml; a test holds them together.
const appVersion = '1.0.0';

const _appearanceLabels = {
  ThemeMode.system: 'System',
  ThemeMode.light: 'Light',
  ThemeMode.dark: 'Dark',
};

// SPEC 5.19: the intent is listed in Shortcuts without setup.
const _quickAddSteps =
    'Add an expense or income from the lock screen, without opening Paisa.\n\n'
    '1. Settings → Accessibility → Touch → Back Tap → Double Tap.\n'
    '2. Pick "Add expense in Paisa".\n\n'
    'If it is not listed, make a shortcut in the Shortcuts app with the one '
    'action "Add expense in Paisa", then pick that shortcut in step 2. '
    'The Action button works the same way.\n\n'
    'Entries appear in Activity the next time you open Paisa.';

// SPEC 5.24. Apple renamed these screens in iOS 27, so both ways are given.
const _newAutomation =
    'On iOS 26: Shortcuts → Automation → +.\n'
    'On iOS 27: Shortcuts → + for a new shortcut → Edit → Automation.';
const _runByItself =
    'Let it run without asking. On iOS 26 pick Run Immediately if it is '
    'offered. On iOS 27: the shortcut\'s info button → Privacy → Allow '
    'Running When Locked.';
const _smsSteps =
    'Paisa cannot read your messages. An automation in Apple\'s Shortcuts app '
    'hands it each SMS from the bank.\n\n'
    '1. $_newAutomation\n'
    '2. Pick Message. Under Message Contains, type HDFC Bank.\n'
    '3. $_runByItself\n'
    '4. Add the action "Ingest bank message". Set Message to Shortcut Input '
    'and Kind to SMS.\n\n'
    'Payments appear the next time you open Paisa.';
const _emailSteps =
    'Banks may stop sending an SMS for small payments. An automation in '
    'Apple\'s Shortcuts app hands Paisa their emails too. Paisa never signs in '
    'to your mail.\n\n'
    'First, the account these emails go to must be in Apple\'s Mail app: '
    'Settings → Apps → Mail → Mail Accounts.\n\n'
    '1. $_newAutomation\n'
    '2. Pick Email. Under Sender, add the address the bank\'s alerts come '
    'from, copied from one of them.\n'
    '3. $_runByItself\n'
    '4. Add the action "Ingest bank message". Set Message to Shortcut Input '
    'and Kind to Email.\n\n'
    'A payment told by both SMS and email is one entry. If Paisa cannot tell, '
    'it asks you. An email it cannot read waits in Unparsed messages.\n\n'
    'An email can arrive later than an SMS: Mail decides when to fetch it.';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  void _openMessages(BuildContext context) => Navigator.of(context)
      .push(MaterialPageRoute<void>(builder: (_) => const MessagesScreen()));

  // Back to the current period, as a month picked under the old rule means
  // different dates under the new one.
  Future<void> _setSalaryDay(WidgetRef ref, int? day) async {
    await ref.read(databaseProvider).setSalaryDay(day);
    ref.read(pickedMonthProvider.notifier).state = null;
    ref.invalidate(cardMonthProvider);
  }

  Future<void> _editSalary(
    BuildContext context,
    WidgetRef ref,
    Account account,
    int? salary,
  ) async {
    final result = await showAmountDialog(
      context,
      title: 'Salary for ${account.name}',
      fields: [
        (
          label: 'Default',
          initial: salary,
          helper: 'Tap the salary on the Budget tab to change a single month.',
        ),
      ],
    );
    if (result != null) {
      await ref
          .read(databaseProvider)
          .setSalary(account.id, null, result.single);
    }
  }

  Future<void> _pickAppearance(
    BuildContext context,
    WidgetRef ref,
    ThemeMode current,
  ) async {
    final picked = await showAppSheet<ThemeMode>(
      context,
      isScrollControlled: false,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final MapEntry(key: mode, value: label)
                in _appearanceLabels.entries)
              ListTile(
                title: Text(label),
                trailing: mode == current ? const Icon(Icons.check) : null,
                onTap: () => Navigator.of(context).pop(mode),
              ),
          ],
        ),
      ),
    );
    if (picked != null) {
      await ref.read(databaseProvider).setSetting(appearanceKey, picked.name);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final senders = ref.watch(trackedSendersProvider).value ?? const [];
    final imported = ref.watch(importedCountProvider).value ?? 0;
    final failed = ref.watch(failedMessagesProvider).value ?? const [];
    final salary = ref.watch(salaryAmountsProvider).value?[null];
    final account = ref.watch(currentAccountProvider);
    final salaryDay = ref.watch(salaryDayProvider).value;
    final mode = ref.watch(themeModeProvider).value ?? ThemeMode.system;
    final data = DataActions(context, ref);
    // Bills belong to a salary account: the one the tabs show, or the first.
    final billAccount = account?.kind == AccountKind.salary
        ? account
        : (ref.watch(accountsProvider).value ?? const <Account>[])
              .where((a) => a.kind == AccountKind.salary && !a.isArchived)
              .firstOrNull;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          const _SectionTitle('Preferences'),
          GroupedCard(
            children: [
              _Row(
                icon: Icons.contrast,
                title: 'Appearance',
                value: _appearanceLabels[mode]!,
                onTap: () => _pickAppearance(context, ref, mode),
              ),
              // Of the account the tabs show; a savings account has none.
              if (account != null && account.kind == AccountKind.salary)
                _Row(
                  icon: Icons.payments_outlined,
                  title: (ref.watch(accountsProvider).value?.length ?? 0) > 1
                      ? 'Salary, ${account.name}'
                      : 'Salary',
                  value: salary == null ? 'Not set' : Money.format(salary),
                  onTap: () => _editSalary(context, ref, account, salary),
                )
              else if (account != null)
                _Row(
                  icon: Icons.payments_outlined,
                  title: 'Salary',
                  value: 'None for ${account.name}',
                ),
              SwitchListTile(
                secondary: const _IconTile(Icons.calendar_month_outlined),
                title: const Text('Salary day to salary day'),
                subtitle: const Text('Off means calendar months.'),
                value: salaryDay != null,
                onChanged: (on) =>
                    _setSalaryDay(ref, on ? _defaultSalaryDay : null),
              ),
              if (salaryDay != null)
                ListTile(
                  leading: const _IconTile(Icons.event_outlined),
                  title: const Text('Salary day'),
                  trailing: DropdownButton<int>(
                    value: salaryDay,
                    underline: const SizedBox.shrink(),
                    items: [
                      for (var day = 1; day <= 31; day++)
                        DropdownMenuItem(value: day, child: Text('$day')),
                    ],
                    onChanged: (day) => _setSalaryDay(ref, day),
                  ),
                ),
              _Row(
                icon: Icons.category_outlined,
                title: 'Categories',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const ManageCategoriesScreen(),
                  ),
                ),
              ),
              // Budget has a way in only once something is planned.
              if (billAccount != null)
                _Row(
                  icon: Icons.receipt_outlined,
                  title: 'Bills, trips and goals',
                  onTap: () => openPlan(context, billAccount.id),
                ),
              _Row(
                icon: Icons.lightbulb_outline,
                title: 'Insights',
                onTap: () => openInsights(context),
              ),
            ],
          ),
          const _SectionTitle('Investments'),
          GroupedCard(
            children: [
              _Row(
                icon: Icons.sell_outlined,
                title: 'Automatic prices',
                value: ref.watch(autoPricesProvider).value ?? false
                    ? 'On'
                    : 'Off',
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(builder: (_) => const PricesScreen()),
                ),
              ),
            ],
          ),
          const _SectionTitle('Messages'),
          GroupedCard(
            children: [
              for (final sender in senders)
                ListTile(
                  leading: const _IconTile(Icons.account_balance_outlined),
                  title: Text(sender.label),
                  subtitle: Text(
                    '${sender.matchPattern} · ${sender.bank.name.toUpperCase()}',
                  ),
                ),
              _Row(
                icon: Icons.add,
                title: 'Add tracked sender',
                onTap: () => showDialog<void>(
                  context: context,
                  builder: (_) => _AddSenderDialog(ref.read(databaseProvider)),
                ),
              ),
              _Row(
                icon: Icons.mark_email_read_outlined,
                title: 'Imported messages',
                value: '$imported',
              ),
              if (ref.watch(questionsProvider).value case final asked?
                  when asked.isNotEmpty)
                _Row(
                  icon: Icons.help_outline,
                  title: 'Possible duplicates',
                  value: '${asked.length}',
                  onTap: () => _openMessages(context),
                ),
              if (ref.watch(billQuestionsProvider).value case final asked?
                  when asked.isNotEmpty)
                _Row(
                  icon: Icons.help_outline,
                  title: 'Possible bill payments',
                  value: '${asked.length}',
                  onTap: () => _openMessages(context),
                ),
              _Row(
                icon: Icons.sms_failed_outlined,
                title: 'Unparsed messages',
                value: '${failed.length}',
                onTap: () => _openMessages(context),
              ),
              for (final (icon, title, steps) in const [
                (Icons.sms_outlined, 'Set up bank SMS', _smsSteps),
                (Icons.mail_outline, 'Set up bank emails', _emailSteps),
                (Icons.bolt_outlined, 'Quick add', _quickAddSteps),
              ])
                _Row(
                  icon: icon,
                  title: title,
                  onTap: () => showDialog<void>(
                    context: context,
                    builder: (context) => AlertDialog(
                      scrollable: true,
                      title: Text(title),
                      content: Text(steps),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.of(context).pop(),
                          child: const Text('Done'),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(32, 8, 32, 0),
            child: Text(
              'Only messages containing a tracked pattern are read.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          const _SectionTitle('Data'),
          GroupedCard(
            children: [
              _Row(
                icon: Icons.table_chart_outlined,
                title: 'Export month to Excel',
                onTap: data.exportMonth,
              ),
              _Row(
                icon: Icons.table_view_outlined,
                title: 'Export all months to Excel',
                onTap: data.exportAllMonths,
              ),
              _Row(
                icon: Icons.description_outlined,
                title: 'Export CSV',
                onTap: data.exportCsvFile,
              ),
              _Row(
                icon: Icons.data_object,
                title: 'Export JSON',
                onTap: data.exportJsonFile,
              ),
              _Row(
                icon: Icons.auto_awesome_outlined,
                title: 'Export for AI analysis',
                onTap: data.exportForAi,
              ),
              _Row(
                icon: Icons.file_upload_outlined,
                title: 'Import CSV',
                onTap: data.importCsv,
              ),
              _Row(
                icon: Icons.backup_outlined,
                title: 'Back up',
                onTap: data.backup,
              ),
              _Row(
                icon: Icons.settings_backup_restore,
                title: 'Restore from backup',
                onTap: data.restore,
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(32, 8, 32, 0),
            child: Text(
              csvFormatNote,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          const _SectionTitle('About'),
          GroupedCard(
            children: [
              _Row(icon: Icons.info_outline, title: 'Paisa', value: appVersion),
            ],
          ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title);

  final String title;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(32, 24, 32, 8),
    child: Text(title, style: Theme.of(context).textTheme.bodySmall),
  );
}

class _IconTile extends StatelessWidget {
  const _IconTile(this.icon);

  final IconData icon;

  @override
  Widget build(BuildContext context) => Container(
    width: 40,
    height: 40,
    decoration: BoxDecoration(
      color: context.palette.surfaceRaised,
      borderRadius: BorderRadius.circular(AppRadii.chip),
    ),
    child: Icon(icon, size: 20, color: context.palette.textSecondary),
  );
}

/// Icon tile, title, trailing value and a chevron when it opens something.
class _Row extends StatelessWidget {
  const _Row({required this.icon, required this.title, this.value, this.onTap});

  final IconData icon;
  final String title;
  final String? value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final value = this.value;
    // Beside it, a value squeezes a large title into a column of letters.
    final below = value != null && largeText(context);
    return ListTile(
      leading: _IconTile(icon),
      title: Text(title),
      subtitle: below ? Text(value) : null,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 4,
        children: [
          if (value != null && !below)
            Text(value, style: Theme.of(context).textTheme.bodySmall),
          if (onTap != null)
            Icon(Icons.chevron_right, color: context.palette.textSecondary),
        ],
      ),
      onTap: onTap,
    );
  }
}

class _AddSenderDialog extends StatefulWidget {
  const _AddSenderDialog(this.db);

  final AppDatabase db;

  @override
  State<_AddSenderDialog> createState() => _AddSenderDialogState();
}

class _AddSenderDialogState extends State<_AddSenderDialog> {
  final _form = GlobalKey<FormState>();
  final _label = TextEditingController();
  final _pattern = TextEditingController();
  Bank _bank = Bank.hdfc;

  @override
  void dispose() {
    _label.dispose();
    _pattern.dispose();
    super.dispose();
  }

  String? _required(String? value) =>
      value == null || value.trim().isEmpty ? 'Required' : null;

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    await widget.db
        .into(widget.db.trackedSenders)
        .insert(
          TrackedSendersCompanion(
            label: Value(_label.text.trim()),
            matchPattern: Value(_pattern.text.trim()),
            bank: Value(_bank),
          ),
        );
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add tracked sender'),
      content: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              controller: _label,
              decoration: const InputDecoration(labelText: 'Label'),
              validator: _required,
            ),
            TextFormField(
              controller: _pattern,
              decoration: const InputDecoration(labelText: 'Message contains'),
              validator: _required,
            ),
            DropdownButtonFormField<Bank>(
              initialValue: _bank,
              decoration: const InputDecoration(labelText: 'Bank'),
              items: [
                for (final bank in Bank.values)
                  DropdownMenuItem(
                    value: bank,
                    child: Text(bank.name.toUpperCase()),
                  ),
              ],
              onChanged: (bank) => setState(() => _bank = bank!),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Add')),
      ],
    );
  }
}
