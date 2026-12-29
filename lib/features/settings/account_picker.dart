import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/glass.dart';
import '../../core/theme/motion.dart';
import '../../core/theme/tokens.dart';
import '../../data/database.dart';
import '../../data/providers.dart';
import '../../domain/accounts.dart';
import '../budgets/category_picker.dart';

/// What [showAccountPicker] returns for its [none] row; ids start at 1.
const noAccount = 0;

/// One tap picks. Returns the account's id, or null when dismissed. [none] adds
/// a first row that picks no account.
Future<int?> showAccountPicker(
  BuildContext context, {
  required List<Account> accounts,
  required int? selected,
  String? none,
}) => showAppSheet<int>(
  context,
  useSafeArea: true,
  builder: (sheet) {
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(
          children: [
            if (none != null)
              ListTile(
                leading: const RingAvatar('🚫', null),
                title: Text(none),
                trailing: selected == null
                    ? const Icon(Icons.check, semanticLabel: 'Selected')
                    : null,
                onTap: () => Navigator.of(sheet).pop(noAccount),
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
                trailing: a.id == selected
                    ? const Icon(Icons.check, semanticLabel: 'Selected')
                    : null,
                onTap: () => Navigator.of(sheet).pop(a.id),
              ),
          ],
        ),
      ),
    );
  },
);

/// The current account in the top bar of the four tabs, which opens the picker.
/// Nothing while there is only one to show.
class AccountSwitcher extends ConsumerWidget {
  const AccountSwitcher({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(currentAccountProvider);
    final accounts = [
      for (final a in ref.watch(accountsProvider).value ?? const <Account>[])
        if (!a.isArchived || a.id == current?.id) a,
    ];
    if (current == null || accounts.length < 2) return const SizedBox.shrink();
    final palette = context.palette;
    return StayPut(
      child: GlassSurface(
        borderRadius: BorderRadius.circular(AppRadii.round),
        child: Semantics(
          button: true,
          hint: 'Switches account',
          child: InkWell(
            key: const Key('account-switcher'),
            onTap: () async {
              final id = await showAccountPicker(
                context,
                accounts: accounts,
                selected: current.id,
              );
              if (id == null || !context.mounted) return;
              await ref.read(databaseProvider).setCurrentAccount(id);
            },
            child: Container(
              constraints: const BoxConstraints(minHeight: 44),
              padding: const EdgeInsets.fromLTRB(14, 4, 8, 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 6,
                children: [
                  Text(
                    current.emoji,
                    style: const TextStyle(fontSize: 16),
                    semanticsLabel: '',
                  ),
                  Flexible(
                    child: Text(
                      current.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w500,
                        color: palette.textPrimary,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.expand_more,
                    size: 20,
                    color: palette.textSecondary,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
