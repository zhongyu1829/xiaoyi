part of 'main.dart';

Future<void> _openLedger(HomeState home) async {
  home.voice.end();
  final add = await Navigator.of(
    home.context,
  ).push<bool>(MaterialPageRoute(builder: (_) => _Ledger(home)));
  if (add == true && home.mounted) await home.edit(loan: true);
}

class _Ledger extends StatelessWidget {
  const _Ledger(this.home);
  final HomeState home;

  Widget _total(String title, int amount, Color color) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: small),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            moneyLabel(amount),
            style: TextStyle(
              color: color,
              fontSize: 23,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('借还账本'),
      actions: [
        TextButton.icon(
          onPressed: () => Navigator.pop(context, true),
          icon: const Icon(Icons.add_rounded),
          label: const Text('记一笔'),
        ),
      ],
    ),
    body: SafeArea(
      child: ListenableBuilder(
        listenable: home.db,
        builder: (context, _) {
          final lib = home.db.library;
          final balance = lib.totalLoans;
          final people = lib.balances;
          final groups = <String, List<Memory>>{};
          for (final row in lib.ordered) {
            if (row.loan != null) (groups[row.person] ??= []).add(row);
          }
          final names = groups.keys.toList();
          return ListView.separated(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 24),
            separatorBuilder: (_, __) => const SizedBox(height: 12),
            itemCount: 2 + names.length,
            itemBuilder: (context, i) {
              if (i == 0) {
                return panel(
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          _total('待收回', balance.receivable, teal),
                          gap,
                          _total(
                            '待归还',
                            balance.payable,
                            const Color(0xffa3480d),
                          ),
                        ],
                      ),
                      const Divider(height: 28),
                      Text(
                        '累计借出 ${moneyLabel(balance.lent)}，已收回 ${moneyLabel(balance.collected)}',
                        style: small,
                      ),
                      Text(
                        '累计借入 ${moneyLabel(balance.borrowed)}，已归还 ${moneyLabel(balance.repaid)}',
                        style: small,
                      ),
                    ],
                  ),
                  padding: const EdgeInsets.all(18),
                );
              }
              if (i == 1) {
                return names.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.only(top: 36),
                        child: Column(
                          children: [
                            Icon(
                              Icons.account_balance_wallet_outlined,
                              size: 38,
                              color: teal,
                            ),
                            space,
                            Text('还没有借还记录', style: heavy),
                            space,
                            Text(
                              '试着对小忆说「小王欠我500元」\n或「我还给小李100元」',
                              style: small,
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      )
                    : Text('共 ${names.length} 人，点开查看明细', style: small);
              }
              final name = names[i - 2],
                  rows = groups[name]!,
                  account = people[name]!;
              return panel(
                ExpansionTile(
                  key: PageStorageKey(name),
                  shape: const Border(),
                  collapsedShape: const Border(),
                  title: Text(name, style: heavy),
                  subtitle: Text(
                    [
                      if (account.receivable > 0)
                        '欠我 ${moneyLabel(account.receivable)}',
                      if (account.payable > 0)
                        '我欠 ${moneyLabel(account.payable)}',
                      if (account.receivable == 0 && account.payable == 0)
                        '已结清',
                    ].join('  ·  '),
                    style: small,
                  ),
                  children: [
                    for (final m in rows)
                      ListTile(
                        onTap: () => home.details(m),
                        title: Text('${m.loan!.label}  ${m.amount}'),
                        subtitle: Text(
                          [
                            stamp(m.occurred, time: false),
                            if (m.private) '仅本机',
                            if (m.notes.isNotEmpty) m.notes,
                          ].join(' · '),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                      ),
                  ],
                ),
              );
            },
          );
        },
      ),
    ),
  );
}
