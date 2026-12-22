import 'dart:io';
import 'package:path/path.dart' as p;
import 'cloud.dart';
import 'conversations.dart';
import 'memory.dart';
import 'store.dart';

part 'draft.dart';
part 'item_edits.dart';
part 'relocate.dart';
part 'events.dart';
part 'photo_lookup.dart';

class Reply {
  final String text;
  final List<String> ids;

  /// Record id to its closest saved photo. Empty values indicate text-only hits.
  final Map<String, String>? photoMatches;
  final bool lookup;
  final bool renamed;
  final bool chat;
  final bool moving;
  final bool confirmAction;
  final bool sensitive;
  final String? proposedName;
  bool get itemResult => lookup || photoMatches != null;
  final bool changed, choose, failed, clarify;
  const Reply(
    this.text, {
    this.ids = const [],
    this.photoMatches,
    this.lookup = false,
    this.renamed = false,
    this.chat = false,
    this.moving = false,
    this.confirmAction = false,
    this.sensitive = false,
    this.proposedName,
    this.changed = false,
    this.choose = false,
    this.failed = false,
    this.clarify = false,
  });
}

typedef _Move = ({String name, String where, String holder});
final _question = RegExp(
  r'[？?]|什么|哪[个里儿天家]|在哪|放哪|多久|多少钱|多少|是谁|借给谁|找找|帮我找|找一下|有没有|几[个时次点]|[吗呢][。！ ]*$|是否|是不是|何时|谁拿|啥|怎么|有没|有无|还在|去哪|挪哪|到哪|收哪|谁借|查一下|记不记得',
);
final _money = RegExp(r'(\d{1,8}(?:\.\d{1,2})?)\s*(?:元|块)');
final _place = RegExp(
  r'^(.{1,30}?)(?:放在|放到了?|放进了?|放入|装进|装在|收进|收在|搬到|搬进|移到|移入|拿到了?|挪到|搁在|藏在|放回|放|在)(.+)$',
);
final _container = RegExp(
  r'^(.*?)(?:的)?((?:蓝色?|红色?|黑色?|白色?|灰色?|黄色?|绿色?|通勤|小|大|透明)?(?:收纳盒|收纳箱|盒子|背包|书包|工具箱|旅行箱|行李箱|箱子|手提包|柜子|袋子))$',
);
String _trim(String x) =>
    x.trim().replaceAll(RegExp(r'^[，。 、]+|[，。！!、 ]+$'), '');
String _subject(String x) => _trim(x).replaceFirst(
  RegExp(r'^(?:帮我|请|你|记住|记一下|记下|一下|我把|把|将|我的|我|今天|刚才|已经|刚刚|刚|，|：| )+'),
  '',
);
String _dest(String x) =>
    _trim(x).replaceFirst(RegExp(r'(?:里面|里边|里)?(?:去了|了|啦)?$'), '');
String brief(String s, [int max = 24]) =>
    s.runes.length <= max ? s : '${String.fromCharCodes(s.runes.take(max))}…';

String noteTitle(String raw) {
  final title = _subject(raw).split(RegExp(r'[，,。；;]|花了')).first.trim();
  return brief(title.isEmpty ? raw : title);
}

DateTime eventDay(String t, DateTime now) {
  if (t.contains('后天')) return now.add(const Duration(days: 2));
  if (t.contains('明天')) return now.add(const Duration(days: 1));
  if (t.contains('前天')) return now.subtract(const Duration(days: 2));
  if (t.contains('昨天')) return now.subtract(const Duration(days: 1));
  final week = RegExp(r'(上周|上星期|这周|本周)([一二三四五六日天])').firstMatch(t);
  if (week != null) {
    final target = '一二三四五六日'.indexOf(week[2]!.replaceAll('天', '日')) + 1;
    return now.add(
      Duration(days: target - now.weekday - (week[1]!.startsWith('上') ? 7 : 0)),
    );
  }
  final date = RegExp(r'(?:(\d{4})年)?(\d{1,2})月(\d{1,2})[日号]').firstMatch(t);
  if (date != null) {
    final y = int.tryParse(date[1] ?? '') ?? now.year;
    final m = int.parse(date[2]!), d = int.parse(date[3]!);
    final result = DateTime(y, m, d);
    if (result.month == m && result.day == d) return result;
  }
  return now;
}

int? amountIn(String s) {
  final v = _money.firstMatch(s)?[1];
  return v == null ? null : (double.parse(v) * 100).round();
}

class Assistant {
  Assistant(this.store, this.cloud, {this.comparePhotos, this.requestPreview});
  final MemoryStore store;
  final Cloud cloud;
  final ComparePhotos? comparePhotos;
  final RequestPreview? requestPreview;
  final _recentChat = <Json>[];
  ({String question, List<String> ids, int revision})? _selection;
  _RenameChoices? _renameChoices;
  _PendingMove? _pendingMove;
  _PendingLoan? _pendingLoan;
  ({String id, int revision, _ItemField field, bool canUndoName})? _lastEdit;
  String focus = '';
  ItemDraft? draft;
  bool _closed = false;
  bool _savingDraft = false;
  bool _awaitingPlace = false;

  ChatContext contextFor(Reply reply) {
    if (reply.moving) return const ChatContext();
    if (reply.chat) return const ChatContext(chat: true);
    if (reply.choose && reply.lookup && reply.proposedName == null) {
      return ChatContext(choices: reply.ids);
    }
    final pending = draft;
    if (pending != null &&
        pending.base == null &&
        !pending.local &&
        pending.search == null &&
        (pending.name.isNotEmpty ||
            pending.place.isNotEmpty ||
            pending.notes.isNotEmpty)) {
      return ChatContext(
        renamed: pending._lastField == _ItemField.name,
        draft: (
          name: pending.name,
          place: pending.place,
          notes: pending.notes,
          hadPhoto: pending.photos.isNotEmpty || pending.needsPhoto,
        ),
      );
    }
    if (reply.ids.length != 1 ||
        reply.proposedName != null ||
        pending != null && pending.search == null) {
      return const ChatContext();
    }
    final row = current;
    if (row == null || row.id != reply.ids.single || !_public(row)) {
      return const ChatContext();
    }
    return ChatContext(
      target: row.id,
      updated: row.updated.microsecondsSinceEpoch,
      renamed: reply.renamed,
      awaitingPlace: _awaitingPlace,
    );
  }

  bool _public(Memory m) =>
      !m.private && !lib.ancestors(m).any((p) => p.private);

  // Old versions didn't store an id. Require unambiguous evidence on both
  // sides of a turn or a saved photo. Never infer a pending edit.
  Memory? _legacyTarget(ChatEntry entry) {
    if (entry.answer.contains('第一个') || entry.answer.contains('第二个')) {
      return null;
    }
    final matches = lib.entries.values
        .where(
          (m) =>
              entry.photos.any(m.photos.contains) ||
              m.name.isNotEmpty &&
                  entry.answer.contains(m.name) &&
                  (entry.question.contains(m.name) ||
                      entry.question.isNotEmpty && entry.question == m.raw),
        )
        .toList();
    return matches.length == 1 ? matches.single : null;
  }

  // Some older camera drafts ended with a generated prompt and no saved id.
  // Only recover the fields visible in that exact prompt, never run old input.
  ItemDraft? _legacyDraft(List<ChatEntry> entries) {
    final last = entries.last;
    if (last.photos.isNotEmpty || last.context != null) return null;
    final answer = last.answer.replaceFirst(
      RegExp(r'^(?:已撤销改名。|名称已改为「[^」]+」。)'),
      '',
    );
    final name = RegExp(r'^你准备把([^。？]{1,48})放在哪里？$').firstMatch(answer);
    final place = RegExp(r'^位置是([^。？]+)。这件东西叫什么？$').firstMatch(answer);
    final both = RegExp(
      r'^([^，。]{1,48})，放在([^。]+)。还要补充什么吗？说「保存」就能记下。$',
    ).firstMatch(answer);
    if (name == null && place == null && both == null) return null;
    final draft = ItemDraft()
      ..name = name?[1] ?? both?[1] ?? ''
      ..place = place?[1] ?? both?[2] ?? ''
      ..needsPhoto = entries.any((e) => e.kind == ChatInput.photo)
      ..local = store.flag('privacy');
    if (draft.name == '它') return null;
    if (last.answer.startsWith('名称已改为')) draft._lastField = _ItemField.name;
    draft.source.addAll([draft.name, draft.place].where((s) => s.isNotEmpty));
    return draft;
  }

  /// Called only on a fresh assistant after the user opens a saved session.
  /// No commands are replayed and no undo or microphone state is restored.
  void resumeHistory(List<ChatEntry> entries) {
    if (entries.isEmpty || _closed) return;
    final last = entries.last;
    final link = last.context;
    if (link == null) {
      draft = _legacyDraft(entries);
      if (draft != null) return;
    }
    if (link?.draft case final data?) {
      final restored = ItemDraft()
        ..name = data.name
        ..place = data.place
        ..notes = data.notes
        ..needsPhoto = data.hadPhoto
        ..local = store.flag('privacy');
      if (link!.renamed) restored._lastField = _ItemField.name;
      restored.source.addAll(
        entries.reversed
            .takeWhile((e) => e.context?.draft != null)
            .map((e) => e.question)
            .where((s) => s.isNotEmpty)
            .toList()
            .reversed,
      );
      draft = restored;
      return;
    }
    if (link != null && link.choices.isNotEmpty) {
      if (link.choices.every((id) {
        final m = lib.get(id);
        return m != null && m.item && _public(m);
      })) {
        _selection = (
          question: last.question,
          ids: link.choices,
          revision: store.revision,
        );
      }
      return;
    }
    if (link?.chat == true && cloud.canAnswer) {
      for (final e
          in entries.reversed
              .takeWhile((e) => e.context?.chat == true)
              .take(2)
              .toList()
              .reversed) {
        _recentChat.add({
          'user': brief(e.question, 160),
          'assistant': brief(e.answer, 200),
        });
      }
    }
    final anchor = entries.reversed
        .where((e) => e.context?.chat != true)
        .firstOrNull;
    if (anchor == null) return;
    final saved = anchor.context;
    final row = saved == null
        ? _legacyTarget(anchor)
        : lib.get(saved.target ?? '');
    if (row == null || !_public(row)) return;
    focus = row.id;
    if (anchor != last ||
        saved?.updated != row.updated.microsecondsSinceEpoch) {
      return;
    }
    _awaitingPlace =
        saved!.awaitingPlace && row.item && lib.location(row) == '待补位置';
    if (saved.renamed && row.item) _markChange(_ItemField.name);
  }

  /// Scope temporary photos, follow-up answers and pronouns to one visit.
  Future<void> close() {
    _closed = true;
    _pendingMove = null;
    _pendingLoan = null;
    _recentChat.clear();
    _selection = null;
    _renameChoices = null;
    _lastEdit = null;
    focus = '';
    return _discard();
  }

  Future<void> _discard() {
    final previous = draft;
    draft = null;
    _awaitingPlace = false;
    return previous?.discard() ?? Future<void>.value();
  }

  Reply attach(String photo, {bool localOnly = false, bool append = false}) {
    _pendingMove = null;
    _pendingLoan = null;
    _selection = null;
    _renameChoices = null;
    _lastEdit = null;
    if (draft?.search != null) _discard();
    final existing = append ? current : null;
    final pending = draft ??= ItemDraft(
      base: existing?.item == true ? existing : null,
    );
    pending.local = pending.local || localOnly;
    pending.photos.add(photo);
    pending.needsPhoto = false;
    return Reply(pending.prompt(photo: true));
  }

  Reply afterEditor(Memory row) {
    _pendingMove = null;
    _pendingLoan = null;
    focus = row.id;
    _lastEdit = null;
    _awaitingPlace = row.item && lib.location(row) == '待补位置';
    return Reply(
      _awaitingPlace ? '已保存。你准备把它放在哪里？' : '记下了，可以接着补充或提问。',
      ids: [row.id],
      changed: true,
    );
  }

  Future<Reply> _saveDraft(ItemDraft pending, bool Function() valid) async {
    if (_savingDraft) return const Reply('正在保存。');
    if (pending.name.isEmpty &&
        pending.photos.isEmpty &&
        pending.base == null) {
      return const Reply('请先告诉我物品的名字，或补一张照片。');
    }
    _savingDraft = true;
    final copies = <File>[];
    var committed = false;
    try {
      final base = pending.base;
      if (base != null && lib.get(base.id) != base) {
        throw MemoryError('原记录已改变，请重新打开。');
      }
      final m =
          base?.copy() ??
          Memory(
            name: '',
            item: true,
            created: DateTime.now(),
            raw: pending.source.join('\n'),
          );
      m.name = pending.name.isEmpty ? '照片记忆' : pending.name;
      m.private = pending.local;
      m.notes = pending.notes;
      for (final path in pending.photos) {
        final name = '${newId()}.jpg';
        final file = store.file(name);
        copies.add(file);
        await File(path).copy(file.path);
        m.photos.add(name);
      }
      if (!valid() || pending != draft) return const Reply('已取消');
      final reply = await _placeItems(
        m.raw,
        [(name: m.name, where: pending.place, holder: '')],
        m.private,
        null,
        prepared: m,
      );
      committed = reply.changed;
      if (committed) {
        final field = pending._lastField;
        await _discard();
        _awaitingPlace = lib.location(current!) == '待补位置';
        if (field != null) _markChange(field);
      }
      return reply;
    } finally {
      _savingDraft = false;
      if (!committed) {
        for (final f in copies) {
          try {
            await f.delete();
          } on FileSystemException {
            /* next startup also removes unused photos */
          }
        }
      }
    }
  }

  Library get lib => store.library;
  Memory? get current => lib.get(focus);
  Reply _choices(List<Memory> rows) => Reply(
    '有几条记录都符合，你指的是哪一个？',
    ids: rows.map((e) => e.id).toList(),
    choose: true,
  );
  Reply _say(String s, Memory m, {bool change = false}) {
    focus = m.id;
    return Reply(s, ids: [m.id], changed: change);
  }

  List<Memory> _named(String word) {
    if (word.isEmpty || RegExp(r'^(它|这个|那个|这件|刚才那个|它们)$').hasMatch(word)) {
      return current?.item != true ? [] : [current!];
    }
    final exact = lib.named(word);
    if (exact.isNotEmpty) return exact;
    return lib.ordered.where((m) => m.item && m.name.contains(word)).toList();
  }

  List<_Move> _parseMoves(String text) {
    // A statement immediately after an unnamed photo may name the item and
    // specify its location in the same breath.
    if (current?.item == true && current?.name == '照片记忆') {
      final spoken = RegExp(
        r'^(?:这是|这个是|这叫|名字叫)([^，,。]{1,20}?)(?:[，,。 ]*(?:放在|放进|放到|在)(.+))?$',
      ).firstMatch(_trim(text));
      if (spoken != null) {
        return [(name: spoken[1]!, where: _dest(spoken[2] ?? ''), holder: '')];
      }
    }
    final result = <_Move>[];
    for (final part
        in text
            .split(RegExp(r'[，,。；;]'))
            .map(_subject)
            .where((s) => s.isNotEmpty)) {
      if (RegExp(
        r'可能|大概|好像|忘了|不在|没放|没有|别放|不要|想把|准备|打算|计划|明天|假如|如果|应该|我要|不确定|别动',
      ).hasMatch(text)) {
        return [];
      }
      final loan = RegExp(r'^(.{1,25}?)借给了?(.{1,15}?)(?:了)?$').firstMatch(part);
      final put = _place.firstMatch(part);
      if (loan == null && put == null) continue;
      final name = (loan ?? put)![1]!.replaceFirst(
        RegExp(r'(?:已经|刚刚|刚才|现在|又|刚)$'),
        '',
      );
      if (name.isEmpty ||
          name.contains(RegExp(r'吃饭|我们|花了|去过|上次|发现|昨天|今天')) ||
          name.endsWith('不')) {
        continue;
      }
      final where = put == null ? '' : _dest(put[2]!);
      if (loan == null &&
          (where.isEmpty ||
              where.contains(RegExp(r'吃|花了|遇到|买|去过|上班|工作|散步|不喜欢')))) {
        continue;
      }
      for (final obj in name.split(RegExp('、|和|以及'))) {
        if (obj.trim().isNotEmpty) {
          result.add((name: obj.trim(), where: where, holder: loan?[2] ?? ''));
        }
      }
    }
    final more = RegExp(
      r'^(?:放进了?|放到了?|放在|收进|移到|拿到|搬到)(.+)$',
    ).firstMatch(_subject(text));
    if (more != null) {
      return [(name: '它', where: _dest(more[1]!), holder: '')];
    }
    return result;
  }

  Future<Reply> _placeItems(
    String raw,
    List<_Move> moves,
    bool local,
    String? chosen, {
    Memory? prepared,
  }) async {
    final now = DateTime.now(), source = newId();
    final rows = <Memory>[], containers = <Memory>[];
    for (final action in moves) {
      final namingPhoto =
          current?.item == true &&
          current?.name == '照片记忆' &&
          RegExp(r'^(?:这是|这个是|这叫|名字叫)').hasMatch(raw) &&
          moves.length == 1;
      final targets = prepared != null
          ? [prepared]
          : namingPhoto
          ? [current!]
          : _named(action.name);
      final selected = targets.where((m) => m.id == chosen).firstOrNull;
      if (selected == null && targets.length > 1) return _choices(targets);
      final old = selected ?? targets.firstOrNull;
      if (old == null &&
          ['它', '这个', '那个', '这件', '刚才那个', '它们'].contains(action.name)) {
        return const Reply('请说一下物品名称。');
      }
      final m =
          old?.copy() ??
          Memory(
            name: action.name,
            item: true,
            raw: raw,
            source: source,
            created: now,
          );
      m.private = local || m.private;
      if (namingPhoto && prepared == null) m.name = action.name;
      if (action.holder.isNotEmpty) {
        m.borrower = action.holder;
      } else if (action.where.isNotEmpty) {
        m.borrower = '';
        m.place = action.where;
        m.parent = '';
        final container = _container.firstMatch(action.where);
        final targetName = container?[2] ?? action.where;
        final matches = [
          ...lib.named(targetName),
          ...containers.where((c) => c.name == targetName),
        ];
        if (matches.length > 1) throw MemoryError('有多个同名容器，请在物品详情中手动选择');
        Memory? parent = matches.firstOrNull;
        final prefix = (container?[1] ?? '').replaceFirst(RegExp('的\$'), '');
        if (parent != null &&
            prefix.isNotEmpty &&
            lib.get(parent.id) != null &&
            lib.location(parent) != prefix) {
          throw MemoryError('容器位置和记录不符，请先确认「$targetName」的位置');
        }
        if (parent == null && container != null) {
          parent = Memory(
            name: targetName,
            raw: raw,
            created: now,
            source: source,
            private: local,
            item: true,
            place: prefix,
          );
          containers.add(parent);
        }
        if (parent != null) {
          m.parent = parent.id;
          m.place = '';
        }
      }
      rows.add(m);
    }
    await store.save([...containers, ...rows]);
    focus = rows.last.id;
    _lastEdit = null;
    if (moves.length == 1 && moves.single.where.isNotEmpty) {
      _markChange(_ItemField.place);
    }
    final messages = rows.map(
      (m) => m.borrower.isNotEmpty
          ? '${m.name}已借给${m.borrower}'
          : lib.location(m) == '待补位置'
          ? m.name
          : '${m.name}在${lib.location(m)}',
    );
    return Reply(
      '记下了，${messages.join('，')}。',
      ids: rows.map((e) => e.id).toList(),
      changed: true,
    );
  }

  List<Memory> _lookup(String text, List<String> keywords) {
    final subject = _subject(text).replaceAll(RegExp('[？?。 ]'), '');
    // A broad query such as “耳机在哪” should also surface “蓝牙耳机” even
    // when a record named exactly “耳机” exists. Writes use _named separately.
    final itemTerm = _key(
      subject.replaceAll(
        RegExp(
          r'帮我找找?|找一下|放在?哪[里儿]?|在哪[里儿]?|哪里|哪儿|上次|以前|之前|原来|现在|到底|找找|找一找|位置|[啊呢吗呀了]',
        ),
        '',
      ),
    );
    if (_specific(itemTerm)) {
      final exact = <Memory>[], related = <Memory>[];
      for (final m in lib.ordered.where((m) => m.item)) {
        final names = [
          m.name,
          ...m.aliases.split(RegExp(r'[、，,;/；\s]+')),
        ].map(_key);
        if (names.contains(itemTerm)) {
          exact.add(m);
        } else if (names.any((n) => n.contains(itemTerm))) {
          related.add(m);
        }
      }
      if (exact.isNotEmpty || related.isNotEmpty) return [...exact, ...related];
    }
    final items = lib.ordered
        .where(
          (m) =>
              m.item &&
              (subject.contains(m.name) ||
                  m.aliases
                      .split(RegExp('[、,， ]+'))
                      .any((a) => a.isNotEmpty && subject.contains(a))),
        )
        .toList();
    if (items.isNotEmpty) {
      final longest = items
          .map((m) => m.name.length)
          .reduce((a, b) => a > b ? a : b);
      return items.where((m) => m.name.length == longest).toList();
    }
    if (current != null &&
        current!.parent.isNotEmpty &&
        RegExp('盒子|箱子|容器').hasMatch(subject) &&
        RegExp('里面|还有|有什么|有啥').hasMatch(subject)) {
      return [lib.get(current!.parent)!];
    }
    if (current != null &&
        RegExp('它|那顿|那个|之前|以前|他有|她有|这件|原来|刚才').hasMatch(subject)) {
      return [current!];
    }
    final term = subject.replaceAll(
      RegExp(
        r'帮我找找?|找一下|请|最近|现在|有没有|到底|放[在到]?|在哪[里儿]?|哪里|哪儿|什么时候|是什么|在哪里|有什么|什么|怎么|花了|多少钱|上次|是不是|吗|了|呢|的|在哪个|有什么|要注意|里面|还有|之前|原来|里面有|有啥|有谁|忌口|哪家|叫什么|借给谁|吃饭|想找|那顿|记得|喜[欢爱]|多少',
      ),
      '',
    );
    if (term.length >= 2) {
      final specific = _named(term);
      if (specific.isNotEmpty) return specific;
    }
    final words = <String>{
      if (term.length >= 2) term,
      ...keywords.where((w) => w.trim().isNotEmpty),
    };
    final synonym = {
      '保养': '机油',
      '机油': '保养',
      '显示器': '转接头',
      '移动电源': '充电宝',
      '火锅店': '火锅',
    };
    for (final e in synonym.entries) {
      if (text.contains(e.key)) words.add(e.value);
    }
    // Chinese search without an external index. Prefer complete phrases to shared bigrams.
    final scores = <String, int>{};
    for (final m in lib.entries.values) {
      if (m.loan != null) continue;
      final doc = '${m.name} ${m.aliases} ${lib.summary(m)} ${m.raw}'
          .toLowerCase();
      int score = 0;
      for (final w in words) {
        if (doc.contains(w.toLowerCase())) score += 10;
      }
      for (var i = 0; i + 1 < term.length; i++) {
        if (doc.contains(term.substring(i, i + 2).toLowerCase())) score++;
      }
      if (score > 0) scores[m.id] = score;
    }
    final found = lib.ordered.where((m) => scores.containsKey(m.id)).toList()
      ..sort((a, b) {
        final diff = scores[b.id]! - scores[a.id]!;
        return diff == 0 ? b.occurred.compareTo(a.occurred) : diff;
      });
    return found;
  }

  Reply _answer(String t, List<Memory> matches, String? chosen) {
    if (matches.isEmpty) return const Reply('还没找到相关记录。可以换个名字或地点试试。');
    final m = matches.where((m) => m.id == chosen).firstOrNull ?? matches.first;
    if (chosen == null && m.item && matches.where((e) => e.item).length > 1) {
      focus = '';
      _awaitingPlace = false;
      final items = matches.where((e) => e.item).toList();
      return Reply(
        '找到${items.length}件相关物品，点选或说「第一个」「第二个」。',
        ids: items.map((m) => m.id).toList(),
        choose: true,
        lookup: true,
      );
    }
    if (m.item) {
      if (RegExp('以前|之前|原来|原先|历史').hasMatch(t)) {
        final h = m.history;
        return _say(
          h.length > 1
              ? '之前在${Library.placeLabel(h[h.length - 2].path)}。'
              : '目前只记过一次位置。',
          m,
        );
      }
      if (RegExp(r'有什么|有啥|里面有|还有|装了|放了什么').hasMatch(t)) {
        final inside = lib
            .children(m.id)
            .where((x) => x.borrower.isEmpty)
            .toList();
        focus = m.id;
        return Reply(
          inside.isEmpty
              ? '没有记录里面还有什么。'
              : '${m.name}里有${inside.map((e) => e.name).join('、')}。',
          ids: [m.id, ...inside.map((e) => e.id)],
        );
      }
      final loc = lib.location(m);
      return _say(
        m.borrower.isNotEmpty
            ? '${m.name}上次借给了${m.borrower}，还没有归还记录。'
            : loc == '待补位置'
            ? '还没记录${m.name}的位置。'
            : '${m.name}上次记录在$loc。',
        m,
      );
    }
    if (RegExp('多少|费用|花了').hasMatch(t) && m.cents != null) {
      return _say('${stamp(m.occurred, time: false)} 记录的金额是 ${m.amount}。', m);
    }
    final label = m.notes.isEmpty ? m.raw : m.notes;
    final date = stamp(m.occurred, time: false);
    return _say('$date 的记录，${brief(label, 125)}', m);
  }

  Future<Reply> _lookupAnswer(
    String question,
    List<Memory> matches,
    String? chosen,
    bool Function() valid, {
    required bool local,
  }) async {
    final reply = await _answerWithModel(
      question,
      _answer(question, matches, chosen),
      valid,
      local: local,
    );
    if (!valid() ||
        reply.ids.isEmpty ||
        lib.get(reply.ids.first)?.item != true) {
      return reply;
    }
    if (reply.choose) {
      _selection = (
        question: question,
        ids: reply.ids,
        revision: store.revision,
      );
    }
    return Reply(
      reply.text,
      ids: reply.ids,
      choose: reply.choose,
      lookup: true,
    );
  }

  Future<Reply> _answerWithModel(
    String question,
    Reply fallback,
    bool Function() valid, {
    required bool local,
    bool chat = false,
  }) async {
    if (local ||
        !cloud.canAnswer ||
        fallback.choose ||
        draft != null ||
        fallback.ids.length > 1 ||
        !valid()) {
      return fallback;
    }
    final m = fallback.ids.isEmpty ? null : lib.get(fallback.ids.single);
    if (!chat && m == null) return fallback;
    if (m != null &&
        (m.loan != null ||
            m.private ||
            lib.ancestors(m).any((p) => p.private))) {
      return fallback;
    }
    final location = m?.item == true;
    if (location && !fallback.text.contains('上次记录在')) return fallback;
    try {
      final response = await cloud.answer(
        question,
        localOnly: local,
        location: location,
        evidence: chat || location ? null : fallback.text,
        recent: chat ? _recentChat : const [],
      );
      if (!valid()) return const Reply('已取消');
      if (response.isEmpty) return fallback;
      if (chat) {
        _recentChat.add({'user': brief(question, 160), 'assistant': response});
        if (_recentChat.length > 2) _recentChat.removeAt(0);
        return Reply(response, chat: true);
      }
      if (location) {
        // Only accept a location template. The database supplies both facts.
        if (!RegExp(
          r'^[我帮你上次最后一次这里查到的记得录显示根据看找到啦了好，,：: ]*\{物品\}[上次还放存记录是着位于就在，,：: ]*\{位置\}[里哦哟呢呀。！! ]*$',
        ).hasMatch(response)) {
          return fallback;
        }
        return Reply(
          response
              .replaceFirst('{位置}', lib.location(m!))
              .replaceFirst('{物品}', m.name),
          ids: fallback.ids,
        );
      }
      final numbers = RegExp(r'\d+(?:\.\d+)?').allMatches(response);
      if (numbers.any((n) => !fallback.text.contains(n[0]!))) return fallback;
      return Reply(response, ids: fallback.ids);
    } catch (_) {
      return valid() ? fallback : const Reply('已取消');
    }
  }

  /// A value from the name-only dialog is never interpreted as an utterance.
  Future<Reply> correctName(String value, {required bool localOnly}) async {
    final name = value.trim();
    final pending = draft;
    if (_closed ||
        pending?.search != null ||
        name.isEmpty ||
        name.runes.length > 48) {
      return const Reply('请重新确认物品和名称。');
    }
    final local = localOnly || store.flag('privacy');
    _renameChoices = null;
    if (pending != null) {
      pending.local = pending.local || local;
      return pending.rename(name, '名字改成$name');
    }
    final row = current;
    if (row == null || !row.item) return const Reply('请先选中要修改的物品。');
    return _rename(row, name, local);
  }

  Future<Reply> turn(
    String input, {
    bool spokenInput = false,
    bool localOnly = false,
    bool queryOnly = false,
    bool saveNote = false,
    String? chosen,
    bool Function()? stillValid,
    DateTime? clock,
  }) async {
    final raw = input.trim();
    if (raw.isEmpty) return const Reply('没有听到内容，请再试一次。');
    final initialRevision = store.revision;
    final time = clock ?? DateTime.now();
    bool valid() =>
        !_closed &&
        (stillValid?.call() ?? true) &&
        initialRevision == store.revision;
    if (!valid()) return const Reply('已取消');
    final query =
        !saveNote &&
        (queryOnly ||
            _recentChat.isNotEmpty &&
                RegExp(
                  r'^(?:继续讲|接着说|再说说|再详细|详细点|说具体|展开说|再举个|换个例子)',
                ).hasMatch(raw) ||
            _question.hasMatch(raw) ||
            RegExp(
              r'^(?:请|麻烦|你能|能不能)?(?:帮我推荐|帮我想|给我讲|建议一下|告诉我|推荐几|推荐一|陪我聊|聊一聊|讲个故事)',
            ).hasMatch(raw));
    final local =
        localOnly ||
        store.flag('privacy') ||
        draft?.local == true ||
        current?.private == true &&
            RegExp('它|刚才|之前|那个|这件|那顿|上次|刚刚|这个|这张|他|她').hasMatch(raw) ||
        lib.entries.values.any(
          (m) =>
              m.private &&
              (raw.contains(m.name) ||
                  m.aliases
                      .split(RegExp('[、,， ]+'))
                      .any((word) => word.isNotEmpty && raw.contains(word))),
        );
    if (local) _recentChat.clear();
    final photo = draft;
    final selection = _selection;
    _selection = null;
    final picking = _renameChoices;
    _renameChoices = null;
    final moving = _pendingMove;
    final loan = _pendingLoan;
    _pendingMove = null;
    _pendingLoan = null;
    if (!saveNote) {
      final event = _eventTurn(raw, local, query, time, loan);
      if (event != null) return event;
      if ((!query || !queryOnly && _politeMove.hasMatch(raw)) &&
          (photo == null || photo.search != null) &&
          (moving != null ||
              _moveHint.hasMatch(raw) ||
              _relocation.hasMatch(raw) ||
              raw.contains(RegExp('放|收进|搁在')))) {
        final moved = await _relocate(
          raw,
          local,
          spokenInput,
          valid,
          chosen,
          moving,
          selection?.revision == store.revision ? selection?.ids : null,
        );
        if (moved != null) return moved;
        if (!valid()) return const Reply('已取消');
      }
    }
    if (picking != null &&
        !query &&
        !saveNote &&
        identical(picking.draft, photo)) {
      final selected = _resolveRename(picking, raw, chosen, local, spokenInput);
      if (selected != null) return selected;
    }
    if (query || saveNote) _lastEdit = null;
    if (selection != null && photo?.search == null && !saveNote) {
      final number = _choice(_trim(raw).replaceAll(RegExp(r'[\s?？]'), ''));
      if (number != null) {
        if (selection.revision != store.revision) {
          return const Reply('记录已更新，请重新查找。');
        }
        if (number > selection.ids.length) {
          _selection = selection;
          return Reply(
            '请从这${selection.ids.length}件物品中选一件。',
            ids: selection.ids,
            choose: true,
            lookup: true,
          );
        }
        final row = lib.get(selection.ids[number - 1]);
        if (row == null || chosen != null && chosen != row.id) {
          return const Reply('请重新查找。');
        }
        return _lookupAnswer(
          selection.question,
          [row],
          row.id,
          valid,
          local: true,
        );
      }
    }
    if (photo != null &&
        photo.photos.isNotEmpty &&
        (photo.search != null || photoIntent(raw) != PhotoIntent.other)) {
      if (photo.search != null && _nameCommand(_trim(raw)) != null) {
        return const Reply('当前正在找物。请打开确认过的物品详情修改名称。');
      }
      return _photoTurn(
        photo,
        raw,
        chosen,
        local || photo.local,
        () => valid() && identical(draft, photo),
      );
    }
    if (!saveNote &&
        photo == null &&
        !queryOnly &&
        chosen == null &&
        RegExp(
          r'^(?:你好|您好|在吗|在么|早上好|晚上好|嗨|哈喽|小忆|小易|小艺|你好小忆|小忆你好|你是谁|你能做什么|你会什么|陪我聊聊|谢谢你?|再见|hello|hi)[啊呀！!。？? ]*$',
          caseSensitive: false,
        ).hasMatch(raw)) {
      final fallback = RegExp('谢谢|再见').hasMatch(raw)
          ? '不客气。'
          : '我在。你想记点什么，还是找一件东西？';
      _lastEdit = null;
      return _answerWithModel(
        raw,
        Reply(fallback),
        valid,
        local: local,
        chat: true,
      );
    }
    if (!query && !saveNote) {
      final spoken = _trim(raw);
      if (RegExp(
        r'^(?:你好|您好|嗨|哈喽|小忆|小易|小艺|你好小忆|在吗|在么|hello|hi)[啊呀！!]*$',
        caseSensitive: false,
      ).hasMatch(spoken)) {
        return Reply(draft?.prompt() ?? '我在。你想记点什么，还是找一件东西？');
      }
      if (RegExp(r'^(谢谢你?|好的谢谢|辛苦了|再见)$').hasMatch(spoken)) {
        return const Reply('不客气。');
      }
      final pending = draft;
      if (pending != null) {
        pending.local = pending.local || local;
        if (RegExp(r'^(取消|取消记录|不要了|不记了|放弃|丢弃)$').hasMatch(spoken)) {
          await _discard();
          return const Reply('已放弃草稿。');
        }
        if (RegExp(
          r'^(?:请|帮我|直接|先|就这样|就这样吧|可以)?(?:记下|记住|保存|存下|存好|存起来|确认保存|只存照片|就这样|就这些)(?:来|了|吧|就行|就好|一下)?$',
        ).hasMatch(spoken)) {
          return _saveDraft(pending, valid);
        }
      }
      final edit = await _editItem(
        spoken,
        local,
        valid,
        spokenInput,
        candidates: selection?.revision == store.revision
            ? selection?.ids
            : null,
      );
      if (edit != null) return edit;
      if (!valid() || !identical(pending, draft)) return const Reply('已取消');
      if (pending != null) return pending.answer(spoken);
      _lastEdit = null;
      if (RegExp(r'^(保存|确认保存|保存吧|就这样|记下|记下吧)$').hasMatch(spoken)) {
        return Reply(current == null ? '还没有待保存的内容。' : '这条记录已经保存了。');
      }
      final focused = current;
      final extra = RegExp(
        r'^(?:备注(?:一下|为|是)?|补充(?:一下|说明)?|再加一句|它的颜色是|它是|颜色是|型号是|记个说明)[，,：: ]*(.+)$',
      ).firstMatch(spoken);
      if (focused != null && extra != null && !_place.hasMatch(spoken)) {
        final row = focused.copy()..private = focused.private || local;
        row.notes = [if (row.notes.isNotEmpty) row.notes, extra[1]!].join('\n');
        await store.save([row]);
        if (row.item) _markChange(_ItemField.notes);
        return _say('已经补充到「${brief(row.name, 16)}」。', row, change: true);
      }
      if (_awaitingPlace &&
          focused?.item == true &&
          !_place.hasMatch(spoken) &&
          !spoken.startsWith('这是')) {
        _awaitingPlace = false;
        final place = ItemDraft.stripLocation(spoken);
        if (place.isNotEmpty) {
          return _placeItems(
            raw,
            [(name: '它', where: place, holder: '')],
            local,
            focus,
          );
        }
      }
      if (RegExp(r'^(?:刚才|我|上次)?(?:说错了?|记错了?|不对|更正)[，,。！ ]*$').hasMatch(raw)) {
        final target = current;
        return target == null
            ? const Reply('请先选中要更正的记录。')
            : Reply(
                '要改成什么？可以说「改成${target.item ? '餐厅' : '286 元'}」，或点开记录更正。',
                ids: [target.id],
              );
      }
      final fix = RegExp(
        r'^(?:刚才|我|上次)?(?:说错了?|记错了?|改成|更正为|不对)[，,。 ]*(?:是|应该是|改成)?(.+)$',
      ).firstMatch(raw);
      if (fix != null) {
        final m = current?.copy();
        if (m == null) return const Reply('请先选中需要更正的记录。');
        final value = _trim(fix[1]!);
        if (value.isEmpty) return const Reply('请说一下要更正的内容。');
        if (m.item) return const Reply('想更正名称还是位置？请说「名字改成…」或「位置改成…」。');
        final v = amountIn(value);
        if (v != null) {
          m.cents = v;
          m.notes = m.notes.replaceFirst(_money, m.amount);
          m.name = m.name.replaceFirst(_money, m.amount);
        } else {
          m.notes = value;
        }
        m.corrections.add('${stamp(time)}  $value');
        m.private = m.private || local;
        await store.save([m], correction: true);
        return _say('已经更正。', m, change: true);
      }
      if (RegExp(r'还给我了|归还了|还回来了|还了$').hasMatch(raw)) {
        final options = lib.ordered
            .where(
              (m) =>
                  m.borrower.isNotEmpty &&
                  (raw.contains(m.name) || m.id == focus),
            )
            .toList();
        if (options.length > 1 && chosen == null) return _choices(options);
        if (options.isNotEmpty) {
          final m =
              (options.where((m) => m.id == chosen).firstOrNull ??
                      options.first)
                  .copy()
                ..borrower = ''
                ..place = ''
                ..parent = '';
          await store.save([m]);
          return _say('已归还，等你补充现在的位置。', m, change: true);
        }
      }
      final moves = _parseMoves(raw);
      if (moves.isNotEmpty) {
        _awaitingPlace = false;
        if (current?.item != true &&
            moves.length == 1 &&
            moves.first.name == '它' &&
            moves.first.where.isNotEmpty) {
          final start = ItemDraft()
            ..place = moves.first.where
            ..local = local;
          start.source.add(raw);
          draft = start;
          return Reply(start.prompt());
        }
        return _placeItems(raw, moves, local, chosen);
      }
      final itemName = ItemDraft.possibleName(spoken);
      if (itemName != null && lib.named(spoken).isEmpty) {
        final start = ItemDraft()
          ..name = itemName
          ..local = local;
        start.source.add(raw);
        draft = start;
        return Reply(start.prompt());
      }
      if ((_trim(raw).runes.length <= 3 ||
              lib.named(_trim(raw)).isNotEmpty ||
              RegExp('可能|大概|好像|忘了|不在|没放|假如|不确定').hasMatch(raw)) &&
          !RegExp(r'记一下|记住|记下').hasMatch(raw)) {
        return const Reply('想把这句话记下来，还是查找已有记忆？', clarify: true);
      }
    } else if (query) {
      final results = _lookup(raw, []);
      if (results.isNotEmpty) {
        return _lookupAnswer(
          raw,
          results,
          chosen,
          valid,
          local: local || queryOnly || chosen != null,
        );
      }
    }

    Json fields = {};
    bool failed = false;
    if (!saveNote && !local && cloud.enabled) {
      try {
        fields = await cloud.understand(
          raw,
          localOnly: local,
          combineAnswer: !queryOnly,
          preferAnswerModel: query,
          recent: query && !queryOnly ? _recentChat : const [],
        );
      } catch (_) {
        failed = true;
      }
      if (!valid()) return const Reply('内容已变更，已停止处理。');
    }
    if (fields['chat'] == true &&
        !queryOnly &&
        !RegExp('放哪|在哪|之前|上次|记得|我.{0,10}哪|借给谁|多少钱').hasMatch(raw)) {
      if (cloud.smart) {
        final text = fields['answer'];
        if (cloud.canAnswer &&
            text is String &&
            text.trim().isNotEmpty &&
            text.length <= 200) {
          _recentChat.add({'user': brief(raw, 160), 'assistant': text.trim()});
          if (_recentChat.length > 2) _recentChat.removeAt(0);
          return Reply(text.trim(), chat: true);
        }
        return const Reply('我可以帮你记录和找东西。');
      }
      return _answerWithModel(
        raw,
        const Reply('我可以帮你记录和找东西。想聊更多，可以在设置里选择回答模型。'),
        valid,
        local: local,
        chat: true,
      );
    }
    if (query || fields['query'] is List || fields['chat'] == true) {
      final words = fields['query'] is List
          ? (fields['query'] as List).whereType<String>().take(4).toList()
          : <String>[];
      if (failed) return const Reply('联网查询失败，本机没有找到对应记录。', failed: true);
      return _lookupAnswer(
        raw,
        _lookup(raw, words),
        chosen,
        valid,
        local: local || queryOnly || chosen != null || cloud.smart,
      );
    }
    if (fields['items'] is List) {
      final moves = <_Move>[];
      for (final action in (fields['items'] as List).whereType<Json>().take(
        8,
      )) {
        String text(String k) =>
            action[k] is String ? (action[k] as String).trim() : '';
        final n = text('name'), p = text('place'), h = text('borrower');
        if (n.isNotEmpty &&
            (p.isNotEmpty || h.isNotEmpty) &&
            [n, p, h].every(raw.contains)) {
          moves.add((name: n, where: p, holder: h));
        }
      }
      if (moves.isNotEmpty) return _placeItems(raw, moves, local, chosen);
    }
    final m = Memory(
      name: noteTitle(raw),
      raw: raw,
      created: time,
      occurred: eventDay(raw, time),
      cents: amountIn(raw),
      notes: _trim(raw),
      private: local,
      pending: failed,
    );
    enrich(m, fields);
    await store.save([m], at: time);
    focus = m.id;
    return Reply(
      failed ? '原话已保存，联网整理未完成。' : '已记下，${m.name}。',
      ids: [m.id],
      changed: true,
      failed: failed,
    );
  }

  void enrich(Memory m, Json data) {
    String? text(String key) =>
        data[key] is String && (data[key] as String).trim().isNotEmpty
        ? (data[key] as String).trim()
        : null;
    m.name = text('title') ?? m.name;
    m.notes = text('notes') ?? m.notes;
    m.aliases = text('tags') ?? m.aliases;
    final amount = data['amount'];
    if (m.cents == null &&
        amount is num &&
        amount.isFinite &&
        amount >= 0 &&
        m.raw.contains(amount.toString())) {
      m.cents = (amount * 100).round();
    }
  }
}
