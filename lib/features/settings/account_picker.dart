import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/glass.dart';
import '../../data/database.dart';
import '../../data/providers.dart';
import '../../domain/accounts.dart';
import '../budgets/category_picker.dart';

/// One tap picks. The result's id is null for All accounts; the whole result is
/// null when dismissed.
Future<({int? id})?> showAccountPicker(
  BuildContext context, {
  required List<Account> accounts,
  required int? selected,
  bool offerAll = false,
}) => showAppSheet<({int? id})>(
  context,
  useSafeArea: true,
  builder: (sheet) {
    Widget? tick(int? id) => id == selected
        ? const Icon(Icons.check, semanticLabel: 'Selected')
        : null;
    void pick(int? id) => Navigator.of(sheet).pop((id: id));
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(
          children: [
            if (offerAll)
              ListTile(
                leading: const SizedBox(
                  width: 44,
                  child: Icon(Icons.account_balance),
                ),
                title: const Text('All accounts'),
                trailing: tick(null),
                onTap: () => pick(null),
              ),
            for (final a in accounts)
              ListTile(
                leading: RingAvatar(a.emoji, a.color),
                title: Text(
                  a.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  [
                    accountDetail(a.kind, a.last4),
                    if (a.isArchived) 'Archived',
                  ].join(' · '),
                  style: Theme.of(sheet).textTheme.bodySmall,
                ),
                trailing: tick(a.id),
                onTap: () => pick(a.id),
              ),
          ],
        ),
      ),
    );
  },
);

/// Activity and Summary's account filter, shown with [severalAccountsProvider].
class AccountFilterChip extends ConsumerWidget {
  const AccountFilterChip({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accounts = ref.watch(accountsProvider).value ?? const <Account>[];
    final filtered = ref.watch(filteredAccountProvider);
    return GlassChip(
      child: ChoiceChip(
        label: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 140),
          child: Text(
            filtered?.name ?? 'All accounts',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        selected: filtered != null,
        onSelected: (_) async {
          final picked = await showAccountPicker(
            context,
            accounts: accounts,
            selected: filtered?.id,
            offerAll: true,
          );
          if (picked == null || !context.mounted) return;
          ref.read(accountFilterProvider.notifier).state = picked.id;
        },
      ),
    );
  }
}
