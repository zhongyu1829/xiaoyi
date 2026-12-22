part of 'assistant.dart';

typedef _PendingMove = ({
  List<String> ids,
  String place,
  int revision,
  bool local,
  bool confirm,
});

final _relocation = RegExp(
  r'^(.*?)(?:(?:的?位置|的?存放地点)(?:修改为|更新为|更新到|改为|改成|换成|换到|改到|调整到)|(?:重新)?(?:移动|转移|挪动|搬移|搬运|移|换|挪|搬|拿|转放)(?:了?到|至|进|入|回)了?)(.*)$',
);
final _moveHint = RegExp(
  r'移动(?!电源|硬盘)|移到|移至|搬到|挪|转移|换位置|换个地方|换地方|更新.{0,20}位置|位置.{0,5}(更|换|改|调)|重新安置|换到|换至|改放|换个位置|位置变|另放|改存',
);
final _politeMove = RegExp(
  r'^(?:小忆[，, ]*)?(?:你)?(?:可以|能不能|可不可以|能否|能)(?:请|麻烦)?(?:帮我|给我)?(?=把|将|移动)',
);
final _unsafeMove = RegExp(
  r'先别|不要|不用|别把|别动|别移|不移|还没|没有|没把|不想|不确定|不是|可能|大概|忘了|好像|假如|如果|能否|打算|计划|以后|准备|明天|要不要|或者|还是|应该|取消|[？?]|哪儿|哪里|何处|搬哪|移哪|换哪|移去哪',
);
String _moveSubject(String text) => _subject(text)
    .replaceFirst(
      RegExp(
        r'^(?:小忆[，,]?|麻烦|请|帮我|把|将|我的|我|之前|原来|刚才|上次|已经|以前|保存过|记录过|保存|记录|记下|存的|的|那个|这个|这件|一下)+(?=.)',
      ),
      '',
    )
    .replaceFirst(RegExp(r'(?:现在|已经|刚刚|刚才|又|刚|已经被我|我把|给我|给|先)$'), '')
    .trim();

extension _Relocate on Assistant {
  Reply _askMove(
    List<String> ids,
    String place,
    bool local, {
    bool confirm = false,
  }) {
    _pendingMove = (
      ids: ids,
      place: place,
      revision: store.revision,
      local: local,
      confirm: confirm,
    );
    final many = ids.length > 1;
    final name = lib.get(ids.first)!.name;
    return Reply(
      many
          ? '要把哪一件${place.isEmpty ? '移动' : '移到$place'}？请点选或说「第二个」。'
          : place.isEmpty
          ? '你把「$name」移到哪里了？'
          : '确认把「$name」从${lib.location(lib.get(ids.first)!)}移到$place吗？请说「确认」或「取消」。',
      ids: ids,
      choose: many,
      lookup: many,
      moving: true,
      confirmAction: confirm,
    );
  }

  Future<Reply> _moveOne(
    String id,
    String place,
    bool local,
    String raw,
  ) async {
    final row = lib.get(id);
    if (row == null || !row.item) return const Reply('没有找到原物品，请重新查找。');
    if (place.isEmpty) return _askMove([id], place, local);
    if (_unsafeMove.hasMatch(place) ||
        place.length > 80 ||
        RegExp(r'[，,；;。]|^它$|^那里$|^这里$|^别处$|^新位置$').hasMatch(place)) {
      return const Reply('请说一个明确的新位置，例如「把耳机移到书房抽屉」。');
    }
    final before = lib.location(row);
    if (before == place || before.replaceAll(' › ', '') == place) {
      return _say('「${row.name}」已经在$before。', row);
    }
    if (row.name == place) return const Reply('物品不能移到自己里面。');
    try {
      final result = await _placeItems(
        raw,
        [(name: row.name, where: place, holder: '')],
        local,
        row.id,
        prepared: row,
      );
      if (!result.changed) return result;
      _awaitingPlace = false;
      if (draft?.search != null) await _discard();
      final saved = lib.get(id)!;
      final after = lib.location(saved);
      return Reply(
        before == '待补位置'
            ? '已记录「${row.name}」的位置，在$after。'
            : '已把「${row.name}」从$before移到$after。',
        ids: [id],
        changed: true,
      );
    } on MemoryError catch (e) {
      return Reply(e.message, failed: true);
    }
  }

  Future<Reply?> _relocate(
    String raw,
    bool local,
    bool speech,
    bool Function() valid,
    String? chosen,
    _PendingMove? pending,
    List<String>? selection,
  ) async {
    final polite = _politeMove.hasMatch(raw);
    final compact = _trim(raw).replaceAll(RegExp(r'\s+'), '');
    final input = polite
        ? compact
              .replaceFirst(_politeMove, '')
              .replaceFirst(RegExp(r'吗?[？?]?$'), '')
        : compact;
    if (pending != null) {
      if (RegExp(r'^(取消|算了|放弃|不移了|不用了|先不改)$').hasMatch(input)) {
        return const Reply('已取消移动。');
      }
      if (pending.revision != store.revision) {
        return const Reply('记录已更新，请重新确认要移动的物品。');
      }
      if (pending.ids.length > 1) {
        final n = _choice(input);
        if (n != null || chosen != null) {
          if (n == null ||
              n > pending.ids.length ||
              chosen != null && chosen != pending.ids[n - 1]) {
            return _askMove(pending.ids, pending.place, pending.local);
          }
          return _moveOne(
            pending.ids[n - 1],
            pending.place,
            pending.local || local,
            raw,
          );
        }
      } else if (pending.confirm &&
          RegExp(r'^(确认|确定|是的?|好的?|对|确认移动)$').hasMatch(input)) {
        return _moveOne(
          pending.ids.single,
          pending.place,
          pending.local || local,
          raw,
        );
      } else if (pending.place.isEmpty &&
          !_unsafeMove.hasMatch(input) &&
          !_moveHint.hasMatch(input) &&
          (_placeHint.hasMatch(input) || ItemDraft._where.hasMatch(input)) &&
          !RegExp(r'记住|改名|借给').hasMatch(input)) {
        return _moveOne(
          pending.ids.single,
          ItemDraft.stripLocation(input),
          pending.local || local,
          raw,
        );
      }
    }
    if (_fixIntro.hasMatch(input) || _nameHint.hasMatch(input)) return null;
    final search = draft?.search;
    final text = input.replaceFirst(
      RegExp(r'^(?:小忆|麻烦|请|帮我|我想|把|将|我把|我已经把|我刚把|我刚刚把|我刚才把|我现在把|我将|[，,])+'),
      '',
    );
    final match = _relocation.firstMatch(text);
    final first = RegExp(
      r'^(?:移动一下|移动(?!电源|硬盘)|转移|挪动|搬动|更新)(.+?)(?:的?位置)?(?:移动到|到|至|为)(.+)$',
    ).firstMatch(text);
    final oldStyle = RegExp(
      r'^(.*?)(?:改放到|改放在|改放|重新放到|重新放在|放回|放到了?|放在|放进了?|收进|搁在)(.+)$',
    ).firstMatch(text);
    final incomplete = RegExp(
      r'^(?:(?:移动(?!电源|硬盘)|挪动|更新)(.+?)(?:的?位置)?|(.+?)(?:换个位置|换个地方|移一下|移动一下|挪一下|换位置))$',
    ).firstMatch(text);
    final explicit = match != null || first != null || _moveHint.hasMatch(text);
    if (!explicit && oldStyle == null) return null;
    if (_unsafeMove.hasMatch(input)) {
      return explicit || search != null
          ? const Reply('位置没有改动。需要移动时请说清物品和新位置。')
          : null;
    }
    if (RegExp(r'[，,。；;]').hasMatch(text) && !explicit) return null;
    if (search != null && search.revision != store.revision) {
      return const Reply('物品已变化，请重新拍照查找。');
    }
    final direct = first ?? match ?? oldStyle;
    var object = '', dest = '';
    bool proposed = false;
    if (direct != null) {
      object = _moveSubject(direct[1]!);
      dest = direct[2]!;
    } else if (incomplete != null) {
      object = _moveSubject(incomplete[1] ?? incomplete[2]!);
    } else {
      if (!cloud.canPlan ||
          local ||
          current?.private == true ||
          text.length > 220 ||
          lib.entries.values.any((m) => !_public(m) && text.contains(m.name))) {
        return const Reply('请说清物品和新位置，例如「把耳机移到书房」。');
      }
      final owner = focus;
      try {
        final plan = await cloud.planMove(raw, localOnly: local);
        if (!valid() || owner != focus || !cloud.canPlan) {
          return const Reply('已取消');
        }
        final fields = plan['changes'], item = plan['item'];
        if (plan.length != 3 ||
            plan['operation'] != 'move' ||
            item is! String ||
            item.trim().isEmpty ||
            fields is! Json ||
            fields.length != 1 ||
            fields['place'] is! String ||
            !raw.contains(item) ||
            !raw.contains(fields['place'] as String) ||
            (fields['place'] as String).trim().isEmpty) {
          return const Reply('位置没变。请明确说出物品和新位置。');
        }
        object = item.trim();
        dest = fields['place'] as String;
        proposed = true;
      } on MemoryError {
        return const Reply('位置没有改动。可以直接说「把耳机移到书房」。');
      }
    }
    if (_pronoun.hasMatch(text.split(RegExp(r'移动到|移到|挪到|搬到|放到|放在|拿到')).first)) {
      object = '';
    }
    final source = RegExp(r'^(.*?)从(.+)$').firstMatch(object);
    if (source != null) object = source[1]!;
    final normalized = _cleanName(object, speech);
    dest = _trim(
      dest.replaceFirst(RegExp(r'^(?:了|到|至|在|了到|了的|新的位置是)+'), ''),
    ).replaceFirst(RegExp(r'(?:去了|了|啦)$'), '');
    if (!RegExp(r'^.里$').hasMatch(dest)) dest = _dest(dest);
    final pronoun = _pronoun.hasMatch(object);
    final candidates = search?.reply.choose == true
        ? search!.reply.ids
        : selection;
    final rows = pronoun
        ? candidates != null
              ? candidates
                    .map(lib.get)
                    .whereType<Memory>()
                    .where((m) => m.item)
                    .toList()
              : current?.item == true
              ? [current!]
              : <Memory>[]
        : lib.ordered
              .where(
                (m) =>
                    m.item &&
                    [m.name, ...m.aliases.split(RegExp(r'[,，;；、\s]+'))].any(
                      (s) =>
                          s.isNotEmpty &&
                          (s == object ||
                              s == normalized ||
                              _key(normalized).isNotEmpty &&
                                  _key(s).contains(_key(normalized))),
                    ),
              )
              .toList();
    if (source != null) {
      final from = _dest(source[2]!);
      rows.removeWhere(
        (m) => !lib.location(m).replaceAll(' › ', '').contains(from),
      );
      if (rows.isEmpty) return const Reply('原位置与记录不一致，请核对后再移动。');
    }
    if (rows.isEmpty) {
      if (!explicit && search == null) return null;
      return Reply(
        pronoun ? '请先告诉我需要移动哪件物品。' : '没有找到「$object」，位置没有改动。请先查一下物品名称。',
      );
    }
    if (!explicit &&
        search == null &&
        !pronoun &&
        !RegExp(r'^(?:小忆|帮我|请|把|我把|将)').hasMatch(input)) {
      return null;
    }
    if (rows.length > 1) {
      return _askMove(rows.map((m) => m.id).toList(), dest, local);
    }
    if (proposed || polite || (pronoun && search?.reply.choose == true)) {
      return _askMove([rows.single.id], dest, local, confirm: true);
    }
    if (chosen != null && rows.single.id != chosen) {
      return const Reply('请重新选择要移动的物品。');
    }
    return _moveOne(rows.single.id, dest, local, raw);
  }
}
