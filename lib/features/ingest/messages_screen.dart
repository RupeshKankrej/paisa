import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/shell_widgets.dart';
import '../../core/money.dart';
import '../../core/period.dart';
import '../../data/database.dart';
import '../../data/providers.dart';
import '../../domain/models.dart';
import '../../domain/parser/parser.dart';
import '../../domain/row_title.dart';
import '../bills/bill_matching.dart';
import 'ingest.dart';

/// On Activity while a payment of the current account may be in twice, or may
/// pay a bill.
class QuestionsNotice extends ConsumerWidget {
  const QuestionsNotice({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(currentAccountProvider)?.id;
    final count = (ref.watch(questionsProvider).value ?? const <Question>[])
        .where((q) => q.row.accountId == account)
        .length;
    final bills =
        (ref.watch(billQuestionsProvider).value ?? const <BillQuestion>[])
            .where((q) => q.row.accountId == account)
            .length;
    if (count + bills == 0) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: GroupedCard(
        children: [
          for (final (title, detail) in [
            if (count > 0)
              (
                count == 1
                    ? 'Is this the same payment?'
                    : '$count payments to check',
                'A bank message may repeat an entry.',
              ),
            if (bills > 0)
              (
                bills == 1
                    ? 'Did this pay a bill?'
                    : '$bills payments may be bills',
                'A bill stays set aside until you say.',
              ),
          ])
            ListTile(
              leading: const Icon(Icons.help_outline),
              title: Text(title),
              subtitle: Text(
                detail,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context, rootNavigator: true).push(
                MaterialPageRoute<void>(builder: (_) => const MessagesScreen()),
              ),
            ),
        ],
      ),
    );
  }
}

/// Bank messages that need the user: payments that may be in twice, and those
/// no format reads.
class MessagesScreen extends ConsumerWidget {
  const MessagesScreen({super.key});

  Future<void> _readAgain(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final read = await readUnparsedAgain(ref.read(databaseProvider));
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(switch (read) {
            0 => 'No more could be read.',
            1 => '1 message read.',
            _ => '$read messages read.',
          }),
        ),
      );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final questions = ref.watch(questionsProvider).value ?? const [];
    final bills = ref.watch(billQuestionsProvider).value ?? const [];
    final asked = {for (final q in questions) q.message.id};
    final unread = [
      for (final m
          in ref.watch(failedMessagesProvider).value ?? const <IngestLogRow>[])
        if (!asked.contains(m.id)) m,
    ];
    final caption = Theme.of(context).textTheme.bodySmall;
    Widget heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(32, 24, 32, 8),
      child: Text(text, style: caption),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('Bank messages')),
      body: questions.isEmpty && bills.isEmpty && unread.isEmpty
          ? const Center(child: Text('No messages to check'))
          : ListView(
              padding: const EdgeInsets.only(bottom: 32),
              children: [
                if (questions.isNotEmpty) heading('Is this the same payment?'),
                for (final q in questions)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: _QuestionCard(q),
                  ),
                if (bills.isNotEmpty) heading('Did this pay a bill?'),
                for (final q in bills)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: _BillQuestionCard(q),
                  ),
                if (unread.isNotEmpty) ...[
                  heading('Not read, so not in any figure'),
                  GroupedCard(
                    children: [
                      for (final m in unread)
                        _UnreadTile(messageWords(m.rawText ?? '')),
                      ListTile(
                        leading: const Icon(Icons.refresh),
                        title: const Text('Read again'),
                        onTap: () => _readAgain(context, ref),
                      ),
                    ],
                  ),
                ],
              ],
            ),
    );
  }
}

/// The start of a message no format reads; an email can be long.
class _UnreadTile extends StatelessWidget {
  const _UnreadTile(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => ListTile(
    title: Text(
      text,
      maxLines: 6,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.bodySmall,
    ),
    onTap: () => showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Message'),
        content: SingleChildScrollView(child: SelectableText(text)),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Done'),
          ),
        ],
      ),
    ),
  );
}

/// A payment and the bills it may be, one button each.
class _BillQuestionCard extends ConsumerWidget {
  const _BillQuestionCard(this.question);

  final BillQuestion question;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final row = question.row;
    final caption = Theme.of(context).textTheme.bodySmall;
    void answer(BillMatch? match) =>
        answerBillQuestion(ref.read(databaseProvider), question, match);
    String due(BillMatch m) =>
        Period.shortDate(Period.dayIn(m.month, m.bill.dueDay));
    return GroupedCard(
      children: [
        ListTile(
          title: NameAndAmounts(
            name: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  rowTitle(
                    name: row.counterparty,
                    note: row.note,
                    type: row.type,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(Period.shortDate(row.occurredAt), style: caption),
              ],
            ),
            amounts: Text(Money.format(row.amountPaise)),
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              for (final m in question.matches) ...[
                if (m.typed case final typed?)
                  Text(
                    'You entered ${Money.format(typed.amountPaise)} for '
                    '${m.bill.name} yourself. Yes makes the two one entry and '
                    'keeps what you typed.',
                    textAlign: TextAlign.center,
                    style: caption,
                  ),
                FilledButton(
                  onPressed: () => answer(m),
                  child: Text('Yes, ${m.bill.name} due ${due(m)}'),
                ),
              ],
              OutlinedButton(
                onPressed: () => answer(null),
                child: const Text('Not a bill'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _QuestionCard extends ConsumerWidget {
  const _QuestionCard(this.question);

  final Question question;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final accounts = ref.watch(accountsProvider).value ?? const <Account>[];
    final caption = Theme.of(context).textTheme.bodySmall;
    String accountName(int? id) =>
        accounts.where((a) => a.id == id).firstOrNull?.name ?? '';

    Widget line(String title, String from, DateTime at, int paise) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: MergeSemantics(
        child: NameAndAmounts(
          name: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
              Text('$from · ${Period.shortDate(at)}', style: caption),
            ],
          ),
          amounts: Text(Money.format(paise)),
        ),
      ),
    );
    Widget rowLine(TransactionRow r) => line(
      rowTitle(name: r.counterparty, note: r.note, type: r.type),
      switch (r.source) {
        TransactionSource.manual => 'Typed in',
        TransactionSource.email => 'Email',
        TransactionSource.sms => 'SMS',
        TransactionSource.share => 'Shared message',
      },
      r.occurredAt,
      r.amountPaise,
    );

    final deleted = question.other == null;
    void answer(bool same) =>
        answerQuestion(ref.read(databaseProvider), question, same: same);
    return GroupedCard(
      children: [
        rowLine(question.row),
        switch (question.other) {
          final TransactionRow r => rowLine(r),
          final Transfer t => line(
            '${accountName(t.fromAccount)} to ${accountName(t.toAccount)}',
            'Transfer',
            t.occurredAt,
            t.amountPaise,
          ),
          final Trade t => line(
            t.type == TradeType.sell ? 'Sale' : 'Purchase',
            'Investment',
            t.occurredAt,
            t.amountPaise,
          ),
          _ => const ListTile(title: Text('An entry you deleted')),
        },
        Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [
              Text(
                question.message.status == IngestStatus.failed
                    ? 'The message is not added yet.'
                    : 'Both are counted until you say.',
                textAlign: TextAlign.center,
                style: caption,
              ),
              FilledButton(
                onPressed: () => answer(true),
                child: Text(deleted ? 'Leave it out' : 'Same payment'),
              ),
              OutlinedButton(
                onPressed: () => answer(false),
                child: Text(deleted ? 'Add it' : 'Two payments'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
