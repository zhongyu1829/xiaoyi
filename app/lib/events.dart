part of 'assistant.dart';

typedef _PendingLoan = ({
  String person,
  LoanKind kind,
  int? cents,
  String raw,
  DateTime time,
  bool local,
  int revision,
});

const _numbers = '零〇一二两三四五六七八九十百千万亿0123456789';
final _amountPattern = RegExp(
  '([$_numbers]+(?:[.点][零〇一二两三四五六七八九0-9]+)?)(?:人民币)?(?:块钱?|元)?([一二两三四五六七八九0-9]角|[一二两三四五六七八九0-9]毛)?([一二两三四五六七八九0-9]分)?'
  r'$',
);
final _eventIntro = RegExp(
  r'^(?:小忆[，, ]*)?(?:请|帮我|给我|我要|我想|麻烦)*(?:记录(?:一下)?|记下|记一下|记住|记)(?:这件|一个新的|一个|一件|一条|一笔|个|件)?(?:事件|事情|事儿?|生活记忆|行程|日程|账)?[，,。:： ]*',
);
final _explicitEvent = RegExp(
  r'^(?:小忆[，, ]*)?(?:请|帮我|给我|我要|我想|麻烦)*(?:(?:记录|记下|记住|记)(?:一下)?(?:一件|一条|一个|个|件|这件)?(?:事件|事情|事儿?|生活记忆|行程|日程)|事件[：:])',
);
final _debtWord = RegExp(
  r'欠|差|借|还款|还钱|还清|还完|还给|还了|还我|收回|收款|归还|负债|借贷|账本|借还|外债|应收|应付|要还|该还|待还|待收|垫付',
);
final _noEntry = RegExp(
  r'不想|不欠|不借|没欠|没有借|没借|没有还|没还|不还|不差|不是|不要|先别|别记|假如|如果|可能|大概|差不多|打算|准备|想借|想还|计划|将要|明天|后天|下周|下月|下个月|应该|或者|是不是|是否|预计|好像|不确定|打个比方|比如',
);
const _clarifyLoan = Reply(
  '这笔钱还没记下。可以说「我借给小王500元」「我欠小王300元」「小王还我100元」或「我还给小王50元」。',
);

int _digit(String c) =>
    '零一二三四五六七八九'.indexOf(c.replaceAll('两', '二').replaceAll('〇', '零'));
String _digits(String s) =>
    s.split('').map((c) => _digit(c) >= 0 ? '${_digit(c)}' : c).join();

/// Integer yuan in common Mandarin speech. Reject unordered/repeated units.
/// 一百二 and 一百零二 represent 120 and 102 respectively.
int? _yuan(String raw) {
  final s = _digits(raw);
  if (s.isEmpty || s.length > 20 || s.contains('亿')) return null;
  if (!RegExp(r'[十百千万]').hasMatch(s)) return int.tryParse(s);
  const units = {'十': 10, '百': 100, '千': 1000, '万': 10000};
  int total = 0, section = 0, previous = 10000;
  var digits = '';
  for (final char in s.split('')) {
    final unit = units[char];
    if (unit == null) {
      digits += char;
      continue;
    }
    if (unit == 10000) {
      if (total > 0) return null;
      section += int.tryParse(digits) ?? 0;
      if (section < 1 || section >= 10000) return null;
      total = section * unit;
      section = 0;
    } else {
      if (unit >= previous || digits.isEmpty && (unit != 10 || section != 0)) {
        return null;
      }
      final n = int.tryParse(digits) ?? 1;
      if (n <= 0 || n > 9) return null;
      section += n * unit;
    }
    previous = unit;
    digits = '';
  }
  final tail = int.tryParse(digits) ?? 0;
  if (digits.length > 1 &&
      !digits.startsWith('0') &&
      previous != 10000 &&
      tail >= previous) {
    return null;
  }
  return total +
      section +
      (digits.length == 1 && previous >= 100 ? tail * (previous ~/ 10) : tail);
}

int? _spokenMoney(String value) {
  var v = value.replaceAll('块钱', '块');
  v = v.replaceFirstMapped(
    RegExp(r'([块元])([零一二两三四五六七八九0-9]{1,2})$'),
    (m) => '点${m[2]}',
  );
  if (RegExp(r'^[一二两三四五六七八九0-9][角毛分]$').hasMatch(v)) v = '0元$v';
  final m = _amountPattern.firstMatch(v);
  if (m == null || m.start != 0) return null;
  final parts = m[1]!.split(RegExp('[.点]'));
  final yuan = _yuan(parts.first);
  if (yuan == null || yuan > 99999999) return null;
  int cents = yuan * 100;
  if (parts.length == 2) {
    if (parts.last.length > 2 || m[2] != null || m[3] != null) return null;
    cents += int.parse(_digits(parts.last).padRight(2, '0'));
  } else {
    if (m[2] != null) cents += int.parse(_digits(m[2]![0])) * 10;
    if (m[3] != null) cents += int.parse(_digits(m[3]![0]));
  }
  return cents > 0 ? cents : null;
}

String _person(String text) => text
    .replaceFirst(
      RegExp(
        r'^(?:了|给了?|向|跟|找|从|和|我向|我跟|我找|我从|我和|我的朋友|朋友|同事|同学|我朋友|我同事|我同学|那位|那个)+',
      ),
      '',
    )
    .replaceFirst(
      RegExp(r'(?:的?钱|那儿|那里|手里|那边|已经|刚才|刚刚|刚|一共|总共|又|再|还|了|的)$'),
      '',
    )
    .trim();
bool _validPerson(String s) =>
    s.isNotEmpty &&
    s.length <= 24 &&
    !RegExp(
      r'^(?:我|自己|钱|元|块|他|她|对方|别人|人家|有人|给|出|出去|入|今天|昨天|多少|欠款|款|谁|这个|那个|还|清|完)$|[，。：？！,.;?！!、+\-0-9]|借|欠|差|还清|还了|花了|打算|没有|这么|余额|转账|付款|元钱|块钱|一起|和|以及|各自|分别|总共|一共',
    ).hasMatch(s);

String _withoutTime(String s) => s
    .replaceFirst(
      RegExp(
        r'^(?:(?:今天|昨天|前天|刚才|刚刚|刚|之前|上次|上周[一二三四五六日天]|(?:\d{4}年)?\d{1,2}月\d{1,2}[日号])(?:上午|下午|晚上|中午)?[，, ]*)+',
      ),
      '',
    )
    .replaceFirst(RegExp(r'^我(?:今天|昨天|前天|刚才|刚刚|刚|之前|上次)(?:上午|下午|晚上|中午)?'), '我');

typedef _LoanAction = ({LoanKind kind, String who, bool confirm});
_LoanAction? _direction(String v) {
  final text = v.replaceAll(RegExp('已经|又|刚刚|一共|总共|合计|人民币'), '');
  final returned = RegExp(
    r'^我(?:给|向)(.+?)(?:还了?|还清了?|还完了?|还款了?|归还了?)$',
  ).firstMatch(text);
  if (returned != null) {
    return (kind: LoanKind.repay, who: _person(returned[1]!), confirm: false);
  }
  if (RegExp(r'^我(?:还清了?|还完了?|还了|还款了?|归还了?)$').hasMatch(text)) {
    return (kind: LoanKind.repay, who: '', confirm: false);
  }
  final patterns = <LoanKind, List<String>>{
    LoanKind.collect: [
      r'^(.+?)(?:归还|还清|还完|还款|还)(?:给了?|了给|了)?我(?:的?钱|了|的借款|的欠款)?$',
      r'^(?:我)?(?:从|向)(.+?)收回了?$',
      r'^(.+?)(?:还了|还清了?|还完了?|还款了?|归还了?)$',
    ],
    LoanKind.repay: [
      r'^(?:我)?(?:还清|还完|归还|还款|还)(?:给了?|了给|了)?(.+?)(?:的?钱|的借款|的欠款)?$',
    ],
    LoanKind.lend: [
      r'^(.+?)(?:还)?(?:欠|差|欠着|欠了|差了)我(?:了|的?钱|的)?$',
      r'^(.+?)(?:向|跟|找|从|问|管)我(?:这里|这儿|这|那里|手上)?借(?:走了?|了|的)?$',
      r'^(.+?)借了我(?:的?钱)?$',
      r'^(?:我)?借(?:出去了?给|出给|给了?|了给|了出去给|出去了?|出了?)(.*?)$',
      r'^(?:我)?(?:帮|给|替)(.+?)垫付了?$',
    ],
    LoanKind.borrow: [
      r'^(?:我)?(?:还)?(?:欠|差)(?:了|着)?(.*?)$',
      r'^(?:我)?(?:向|跟|找|从|问|管)(.+?)借(?:入了?|了|的)?$',
      r'^(.+?)借给(?:了)?我(?:了|的?钱)?$',
      r'^我借(?:了|入了?)(.*?)$',
    ],
  };
  for (final kind in LoanKind.values) {
    // 还欠/还差 refers to a balance, never a repayment.
    if (kind == LoanKind.repay && (text.contains('欠') || text.contains('差'))) {
      continue;
    }
    for (final regex in patterns[kind]!) {
      final match = RegExp(regex).firstMatch(text);
      if (match != null) {
        return (
          kind: kind,
          who: _person(match[1]!),
          confirm: RegExp(r'^我借了.+').hasMatch(text),
        );
      }
    }
  }
  final short = RegExp(r'^(.+?)(?:差|欠)了?$').firstMatch(text);
  if (short != null) {
    return (kind: LoanKind.lend, who: _person(short[1]!), confirm: true);
  }
  return null;
}

final _when = RegExp(
  r'今天|昨天|前天|明天|后天|上周[一二三四五六日天]|(?:\d{4}年)?\d{1,2}月\d{1,2}[日号]',
);
final _settled = RegExp('还清|还完');
final _cash = RegExp(r'钱|元|块|[0-9]|[十百千万]|[一二两三四五六七八九][角毛分]');
final _debtHint = RegExp(
  r'欠|差(?:了|我|他|她|多少|谁)|负债|外债|账本|借还|应收|应付|待收|待还|还款|借贷|还钱|借钱|借出|借入|垫付|收回|还清|还完',
);
final _genericName = RegExp(
  r'^(?:别人|人家|其他人|大家|人|谁|有人|哪些人|多少人|多少钱|对方|别人家|钱|款|款项|出去|出去的|出|借款|负债|外债|总计|借贷|借还|账本)?$',
);
bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

({String head, int? cents, bool invalid}) _splitAmount(String input) {
  final lent = RegExp(
    r'^(?:我)?借(?:出去了?|出了?|了)?(.+?)给了?(.+)$',
  ).firstMatch(input);
  if (lent != null && _spokenMoney(lent[1]!) != null) {
    return (
      head: '借给${lent[2]}',
      cents: _spokenMoney(lent[1]!),
      invalid: false,
    );
  }
  var v = input.replaceFirst(RegExp(r'(?:人民币|整|啦|了|钱了|块钱整)$'), '');
  v = v.replaceFirstMapped(
    RegExp(r'([块元])([零一二两三四五六七八九0-9]{1,2})$'),
    (m) => '点${m[2]}',
  );
  v = v.replaceFirstMapped(
    RegExp(r'([^0-9零一二两三四五六七八九十百千万亿元块毛角])([一二两三四五六七八九0-9][角毛分])$'),
    (m) => '${m[1]}0元${m[2]}',
  );
  final m = _amountPattern.firstMatch(v);
  if (m == null) return (head: v, cents: null, invalid: false);
  var start = m.start;
  // The numeral in 张三 or 李四 belongs to the name, not to the sum.
  if (start > 0 &&
      !RegExp(r'[小老大]$').hasMatch(v.substring(0, start - 1)) &&
      !RegExp(r'^[十百千万亿元块角毛分]').hasMatch(v.substring(start + 1)) &&
      RegExp(
        r'张三|李四|王五|赵六|老[一二三四五六七八九]|小[一二三四五六七八九]',
      ).hasMatch(v.substring(start - 1, start + 1))) {
    start++;
    if (start == v.length) return (head: v, cents: null, invalid: false);
  }
  final cents = _spokenMoney(v.substring(start));
  return (
    head: v.substring(0, start).replaceFirst(RegExp(r'[,，:：¥￥]$'), ''),
    cents: cents,
    invalid: cents == null,
  );
}

extension _Events on Assistant {
  Future<Reply>? _eventTurn(
    String raw,
    bool local,
    bool query,
    DateTime time,
    _PendingLoan? pending,
  ) {
    final text = _trim(raw).replaceAll(RegExp(r'\s+|[？?]'), '');
    final body = text
        .replaceFirst(_eventIntro, '')
        .replaceFirst(RegExp(r'^事件[:：]'), '');
    final v = _withoutTime(body).replaceAllMapped(
      RegExp(r'\d{1,3}(?:,\d{3})+(?!\d)'),
      (m) => m[0]!.replaceAll(',', ''),
    );
    final last = current;
    final previous = last?.loan == null ? '' : last!.person;
    if (pending != null && !query) {
      if (RegExp(r'^(取消|算了|不记了|不用了|不对|不是)$').hasMatch(text)) {
        return Future.value(const Reply('已取消，这笔钱没有记入账本。'));
      }
      final confirm = RegExp(r'^(确认|确定|是的?|好的?|对|没错|记下吧)$').hasMatch(text);
      final amount = _spokenMoney(v);
      if (confirm ||
          pending.cents == null && amount != null ||
          pending.person.isEmpty &&
              _validPerson(v) &&
              !RegExp('放|移动|记住|你好|改成|算了|取消|撤销|结束|查找|借|还|欠|差').hasMatch(text) &&
              v.length <= 8) {
        if (pending.revision != store.revision) {
          return Future.value(const Reply('账本已变化，请重新说一遍。'));
        }
        return _saveLoan((
          person: pending.person.isEmpty && !confirm
              ? _person(v)
              : pending.person,
          kind: pending.kind,
          cents: pending.cents ?? amount,
          raw: confirm ? pending.raw : '${pending.raw}，$raw',
          time: pending.time,
          local: pending.local || local,
          revision: pending.revision,
        ));
      }
    }
    if (!query && previous.isNotEmpty && _fixIntro.hasMatch(text)) {
      final value = text
          .replaceFirst(_fixIntro, '')
          .replaceFirst(RegExp('^金额(?:为|是|改成)?'), '');
      final n = _spokenMoney(value);
      if (n != null) return _correctLoan(last!, n, time, local);
      return Future.value(Reply('请说「改成300元」，或在详情里编辑这笔借还。', ids: [last!.id]));
    }
    final ask =
        query ||
        RegExp('谁|哪些|几块|几元|几笔|查查|看看|查账|账本|明细|欠款情况|统计一下').hasMatch(text);
    final debt =
        _debtWord.hasMatch(v) &&
        (_debtHint.hasMatch(v) ||
            RegExp('多少|几块|几元|几笔').hasMatch(v) ||
            _cash.hasMatch(v) ||
            previous.isNotEmpty && RegExp(r'还了|还给|还我|借给我|我借给').hasMatch(v) ||
            RegExp(r'^我差[^点异不旅]|^我借给.{1,8}$|^.{1,8}借给我$').hasMatch(v));
    if (debt &&
        !RegExp('出差|差点|差不多|差异|差评|差旅').hasMatch(v) &&
        !(RegExp(r'借给|归还|还给|借出').hasMatch(v) &&
            lib.entries.values.any((m) => m.item && v.contains(m.name)) &&
            !RegExp('元|钱|块|多少').hasMatch(v))) {
      if (ask) return Future.value(_loanQuery(v, previous));
      if (_noEntry.hasMatch(body)) {
        if (!_explicitEvent.hasMatch(text)) {
          return Future.value(const Reply('没有记入账本。实际借还后再告诉我，计划可以用「记个事」保存。'));
        }
      } else {
        if (draft != null) {
          return Future.value(const Reply('请先完成或取消当前物品，再记录借还。'));
        }
        final parts = v
            .split(RegExp(r'[，,；;。]'))
            .where((s) => s.isNotEmpty)
            .toList();
        if (parts.length > 1 &&
            parts
                .skip(1)
                .any(
                  (s) =>
                      _debtWord.hasMatch(s) ||
                      _cash.hasMatch(s) && _spokenMoney(s) == null,
                )) {
          return Future.value(const Reply('请一次说一笔借还，刚才的内容还没有入账。'));
        }
        final first = _splitAmount(parts.first);
        final suffix = parts.length == 2 ? _spokenMoney(parts.last) : null;
        if (suffix != null && first.cents != null) {
          return Future.value(_clarifyLoan);
        }
        final value = suffix != null ? _splitAmount(parts.join()) : first;
        final action = _direction(value.head);
        if (action == null ||
            value.invalid ||
            RegExp(
              r'[.点+\-]|[0-9]|还欠|还差|还剩|剩下|总计|总共|一共|没|不想|准备|想要|需要|要借|要还|得还|要给|会还|之前欠|累计|可能',
            ).hasMatch(value.head)) {
          return Future.value(_clarifyLoan);
        }
        var person = action.who;
        if (RegExp(r'^(他|她|对方|刚才那个人)$').hasMatch(person) ||
            person.isEmpty && action.kind.payment) {
          person = previous;
        }
        if (person.isNotEmpty && !_validPerson(person)) {
          return Future.value(_clarifyLoan);
        }
        final full = _settled.hasMatch(value.head);
        if (full && (person.isEmpty || value.cents != null)) {
          return Future.value(_clarifyLoan);
        }
        final amount = full
            ? (lib.balances[person]?.remaining(action.kind.outgoing) ?? 0)
            : value.cents;
        return _saveLoan((
          person: person,
          kind: action.kind,
          cents: amount,
          raw: raw,
          time: time,
          local: local,
          revision: store.revision,
        ), confirm: action.confirm || full);
      }
    }
    final explicit = _explicitEvent.hasMatch(text);
    if (ask && RegExp('事件|事情|什么事|啥事|哪些事|安排|日程|行程').hasMatch(text)) {
      final dated = _when.hasMatch(text);
      final day = eventDay(raw, time);
      final rows = lib.ordered
          .where(
            (m) =>
                !m.item &&
                m.loan == null &&
                (!dated || _sameDay(m.occurred, day)),
          )
          .toList();
      final label = dated ? stamp(day, time: false) : '最近';
      return Future.value(
        _summary(
          '$label${rows.isEmpty ? '没有记录事件。' : '有${rows.length}条记录，${rows.take(5).map((m) => brief(m.notes.isEmpty ? m.name : m.notes, 42)).join('。')}。'}',
          rows,
        ),
      );
    }
    if (!query &&
        (explicit ||
            _when.hasMatch(body) &&
                RegExp(
                  '开会|会议|聚餐|聚会|面试|看电影|约了|去医院|复诊|参加婚礼|交房租',
                ).hasMatch(body))) {
      if (body.isEmpty) {
        return Future.value(const Reply('想记录什么事？可以说「记个事，明天下午三点开会」。'));
      }
      return _saveEvent(body, raw, time, local);
    }
    return null;
  }

  Future<Reply> _saveEvent(
    String text,
    String raw,
    DateTime time,
    bool local,
  ) async {
    final m = Memory(
      name: noteTitle(text),
      raw: raw,
      notes: text,
      created: time,
      occurred: eventDay(text, time),
      private: local,
      cents: amountIn(text),
    );
    await store.save([m], at: time);
    _lastEdit = null;
    _awaitingPlace = false;
    return _say('已记下事件，${brief(text, 65)}。', m, change: true);
  }

  Reply _summary(String text, List<Memory> rows) {
    _lastEdit = null;
    _awaitingPlace = false;
    focus = rows.length == 1 ? rows.single.id : '';
    return Reply(
      text,
      ids: rows.take(5).map((m) => m.id).toList(),
      sensitive: rows.any((m) => m.private),
    );
  }

  Future<Reply> _saveLoan(_PendingLoan entry, {bool confirm = false}) async {
    final (:person, :kind, :cents, :raw, :time, :local, :revision) = entry;
    if (revision != store.revision) return const Reply('账本已变化，请重新说一遍。');
    if (person.isNotEmpty && !_validPerson(person)) return _clarifyLoan;
    final outgoing = kind.outgoing;
    final accountRows = lib.entries.values.where(
      (m) => m.loan?.outgoing == outgoing && m.person == person,
    );
    final sensitive = local || accountRows.any((m) => m.private);
    final balance = lib.balances[person]?.remaining(outgoing) ?? 0;
    if (kind.payment &&
        person.isNotEmpty &&
        (balance == 0 || cents != null && cents > balance)) {
      return Reply(
        '${outgoing ? '$person还欠你' : '你还欠$person'} ${moneyLabel(balance)}，请核对还款金额，这笔没有入账。',
        sensitive: sensitive,
      );
    }
    if (cents == null || person.isEmpty || confirm) {
      _pendingLoan = entry;
      if (person.isEmpty) {
        return Reply(switch (kind) {
          LoanKind.lend => '你把钱借给了谁？',
          LoanKind.borrow => '你欠谁的钱？',
          LoanKind.collect => '谁还了你钱？',
          LoanKind.repay => '你把钱还给了谁？',
        }, sensitive: sensitive);
      }
      if (cents == null) {
        return Reply('「${kind.title(person)}」多少元？', sensitive: sensitive);
      }
      return Reply(
        '确认记下「${kind.title(person)} ${moneyLabel(cents)}」吗？请说「确认」或「取消」。',
        confirmAction: true,
        sensitive: sensitive,
      );
    }
    final row = Memory(
      name: kind.title(person),
      person: person,
      loan: kind,
      raw: raw,
      private: local || kind.payment && sensitive,
      cents: cents,
      created: time,
      occurred: eventDay(raw, time),
    );
    await store.save([row], at: time);
    return _loanReceipt(row, '已记下');
  }

  Future<Reply> _correctLoan(
    Memory old,
    int cents,
    DateTime time,
    bool local,
  ) async {
    final m = old.copy()
      ..cents = cents
      ..private = old.private || local;
    m.corrections.add('${stamp(time)}  金额改为${m.amount}');
    try {
      await store.save([m], correction: true, at: time);
      return _loanReceipt(m, '已更正');
    } on MemoryError catch (e) {
      return Reply(e.message, sensitive: true);
    }
  }

  Reply _loanReceipt(Memory m, String action) {
    _lastEdit = null;
    _awaitingPlace = false;
    focus = m.id;
    final outgoing = m.loan!.outgoing;
    final remains = lib.balances[m.person]!.remaining(outgoing);
    final side = outgoing ? '${m.person}还欠你' : '你还欠${m.person}';
    final result = remains == 0 ? '这笔已还清。' : '$side ${moneyLabel(remains)}。';
    final sensitive = lib.entries.values.any(
      (e) => e.private && e.loan?.outgoing == outgoing && e.person == m.person,
    );
    return Reply(
      m.loan!.payment || action == '已更正'
          ? '$action，${m.name} ${m.amount}。$result'
          : '$action，${m.name} ${m.amount}。',
      ids: [m.id],
      changed: true,
      sensitive: sensitive,
    );
  }

  Reply _loanQuery(String input, String previous) {
    final clauses = input
        .split(RegExp(r'[，,；;。]|(?<=钱)和|(?<=钱)(?=我(?:差|欠|借))'))
        .where((part) => _debtWord.hasMatch(part))
        .toList();
    final filters = <String, bool?>{};
    for (final clause in clauses) {
      final filter = _loanFilter(clause, previous);
      if (filter == null) return const Reply('请说一下对方的名字。');
      filters.update(
        filter.person,
        (old) => old == filter.side ? old : null,
        ifAbsent: () => filter.side,
      );
    }
    final reports = <String>[];
    final matched = <Memory>{};
    final ledger = lib.ordered.where((m) => m.loan != null).toList();
    for (final e in filters.entries) {
      final rows = ledger
          .where(
            (m) =>
                (e.value == null || m.loan!.outgoing == e.value) &&
                (e.key.isEmpty || m.person == e.key),
          )
          .toList();
      reports.add(_loanReport(e.key, e.value, rows));
      matched.addAll(rows);
    }
    return _summary(reports.join('\n'), matched.toList());
  }

  ({String person, bool? side})? _loanFilter(String input, String previous) {
    final v = input
        .replaceFirst(
          RegExp(
            r'^(?:请问|请|小忆|麻烦|帮我|告诉我|查一?下|看看|统计一下|算一下|查查|能不能|你知道|你记得|我想知道|[，,])+',
          ),
          '',
        )
        .replaceAll(
          RegExp(r'一共|总共|合计|目前|现在|累计|总计|之前|到底|到现在|加起来|还有|总共|最近|上次|分别'),
          '',
        )
        .replaceFirst(
          RegExp(
            r'(?:有)?(?:多少钱?|几块钱?|几元|几笔钱?|哪些人|谁)(?:没还|没收回|未归还|没还清|没还完)?[了呢啊吗呀]*$',
          ),
          '',
        )
        .replaceFirst(RegExp(r'[呢啊吗呀]+$'), '');
    final outgoing = RegExp(
      r'欠了?我|差了?我|还(?:了|给了?)?我|借了我|[找向跟从管问]我借|借给(?!我)|借出|收回|待收|应收|垫付',
    ).hasMatch(v);
    final incoming = RegExp(
      r'(?:^我|^)(?:还)?(?:差|欠)(?!我)|我还给|我还了|我向|我跟|我找|我从|借给了?我|借入|借进|负债|外债|应付|待还|要还|该还',
    ).hasMatch(v);
    final action = _direction(v);
    bool? side = outgoing && !incoming
        ? true
        : incoming && !outgoing
        ? false
        : null;
    if (side == null && !RegExp(r'^我?借了?$|^欠款|^借还|账本').hasMatch(v)) {
      side = action?.kind.outgoing;
    }
    var person = action?.who ?? '';
    if (person != '对方' && _genericName.hasMatch(person)) person = '';
    if (person == '他' || person == '她' || person == '对方') {
      if (previous.isEmpty) return null;
      person = previous;
    }
    if (person.isEmpty || !_validPerson(person)) {
      final names = lib.balances.keys.where((name) => v.contains(name)).toList()
        ..sort((a, b) => b.length.compareTo(a.length));
      person = names.firstOrNull ?? '';
    }
    return (person: person, side: side);
  }

  String _loanReport(String person, bool? side, List<Memory> rows) {
    final total = LoanBalance();
    final byPerson = <String, LoanBalance>{};
    for (final m in rows) {
      total.add(m);
      (byPerson[m.person] ??= LoanBalance()).add(m);
    }
    final receivable = person.isEmpty
        ? '你还有 ${moneyLabel(total.receivable)} 没收回'
        : '$person还欠你 ${moneyLabel(total.receivable)}';
    final payable = '你还欠$person ${moneyLabel(total.payable)}';
    if (side == null) {
      final collected = total.collected == 0
          ? ''
          : '，已收回 ${moneyLabel(total.collected)}';
      final repaid = total.repaid == 0
          ? ''
          : '，已归还 ${moneyLabel(total.repaid)}';
      return '$receivable，$payable。\n累计借出 ${moneyLabel(total.lent)}$collected。累计借入 ${moneyLabel(total.borrowed)}$repaid。';
    }
    final result = side
        ? '你累计借${person.isEmpty ? '出' : '给$person'} ${moneyLabel(total.lent)}，已收回 ${moneyLabel(total.collected)}，${person.isEmpty ? '还没收回 ${moneyLabel(total.receivable)}' : receivable}。'
        : '$payable。累计${person.isEmpty ? '' : '向$person'}借入 ${moneyLabel(total.borrowed)}，已归还 ${moneyLabel(total.repaid)}。';
    if (person.isNotEmpty) return result;
    final details = byPerson.entries.where((e) => e.value.remaining(side) > 0);
    if (details.isEmpty) return result;
    final list = details
        .take(5)
        .map((e) => '${e.key} ${moneyLabel(e.value.remaining(side))}')
        .join('、');
    return '$result\n${side ? '待收回' : '待归还'}的有$list${details.length > 5 ? '等${details.length}人，详情见借还账本' : ''}。';
  }
}
