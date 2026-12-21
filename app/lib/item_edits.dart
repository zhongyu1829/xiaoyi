part of 'assistant.dart';

enum _ItemField { name, place, notes }

typedef _RenameChoices = ({
  List<String> ids,
  ItemDraft? draft,
  String name,
  int revision,
  bool local,
});

typedef _Edit = ({_ItemField field, String value});
typedef _NameCommand = ({String target, String name});

final _fixIntro = RegExp(
  r'^(?:我|刚才|上次|刚刚)*(?:说错了?|记错了?|弄错了?|不对|更正为?|改成|应该是)[，,。！!：: ]*(?:应该是|改成|是)?[，,：: ]*',
);
final _nameAction = RegExp(
  r'^(?:请|麻烦|帮我|我想|我要|给我|把|将|给|重新|先|就|再|让)*(.{0,32}?)(?:的)?(?:名字改成|名字改为|名字叫做|名字叫|名字是|名称改为|名称改成|名称叫|名称是|重命名为?|改名字叫|改名(?:为|成|叫)?|改叫|取名(?:为|叫)?|命名为|起名(?:为|叫)?|名字[：:]|名称[：:])[ ，,：:]*(.*)$',
);
final _directName = RegExp(
  r'^(?:它|他|她|这件|这个|这个东西|这件东西|它的名字|他的名字|名字|名称)?(?:叫做|叫|名叫)[ ，,：:]*(.*)$',
);
final _pronoun = RegExp(
  r'^(?:它|他|她|这|这个|那|那个|这件|这件东西|这个东西|这件物品|这张照片|照片里这个|这张照片里的东西|刚才那个|当前物品|这个物品|这东西|物品|这只)?$',
);
final _placeIntro = RegExp(
  r'^(?:它|他|这个|这件东西)?的?位置(?:改成|改为|换成|是|在|更正为|[：:])\s*',
);
final _placeHint = RegExp(
  r'^在|^放在|柜|架子|抽屉|玄关|书房|卧室|厨房|客厅|餐厅|办公室|床头|阳台|车里|车内|冰箱|卫生间|[桌柜床架盒箱包]([上下里内外]|旁边)|[里上下]面$|第.层',
);
final _uncertain = RegExp(
  r'先别|不要|不想|别改|不要改|不改|不是|不叫|如果|可能|好像|大概|要不要|或者|还是|能否|假如|不确定|不应该|暂时别',
);
final _nameHint = RegExp(r'名字|名称|改名|改叫|取名|重命名|叫做|^叫|^(?:它|他|她|这个)叫');
final _naturalName = RegExp(
  r'起个名|称呼[它他]|管[它他]叫|叫[它他]|标记为|唤作|称为|称作|给[它他]取|给[它他]换个名',
);
const _askField = Reply('你想更正名称还是位置？可以说「名字改成鼠标3」或「位置改成抽屉里」。');

_NameCommand? _nameCommand(String text) {
  final action = _nameAction.firstMatch(text);
  if (action != null) {
    final target = _subject(action[1]!).trim();
    return (
      target: _pronoun.hasMatch(target) ? '' : target,
      name: action[2]!.trim(),
    );
  }
  final direct = _directName.firstMatch(text);
  return direct == null ? null : (target: '', name: direct[1]!.trim());
}

String _cleanName(String input, bool speech) {
  final value = _trim(input);
  if (!speech) return value;
  // Only normalize a spoken model number after a common device name.
  return value.replaceFirst(RegExp(r'[吧啊呀]$'), '').trim().replaceFirstMapped(
    RegExp(r'(鼠标|键盘|耳机|手机|充电宝|硬盘|平板|转接头)\s*([零一二两三四五六七八九0-9])$'),
    (m) {
      const digits = '零一二三四五六七八九';
      final digit = m[2]!.replaceFirst('两', '二');
      return '${m[1]}${digits.contains(digit) ? digits.indexOf(digit) : digit}';
    },
  );
}

bool _validName(String name) =>
    name.isNotEmpty &&
    name.runes.length <= 48 &&
    !RegExp(
      r'[，,。；;？?!！\n]|^(它|他|她|这个|那个|一下|什么|怎么|名字|名称|保存|取消|改名|给它)$|放在|放到|借给|改名|名字叫|位置改',
    ).hasMatch(name);

// Only an operation with one literal, supported field may cross the model boundary.
_Edit? _checkedEdit(Json plan, String input) {
  final field = switch (plan['operation']) {
    'rename' => _ItemField.name,
    'set_location' => _ItemField.place,
    'append_note' => _ItemField.notes,
    _ => null,
  };
  final changes = plan['changes'];
  if (field == null ||
      plan.length != 2 ||
      changes is! Json ||
      changes.length != 1) {
    return null;
  }
  final value = changes[field.name];
  if (value is! String ||
      value.trim().isEmpty ||
      value.length > 160 ||
      !input.contains(value.trim()) ||
      _uncertain.hasMatch(input)) {
    return null;
  }
  return (field: field, value: value.trim());
}

extension _ItemEdits on Assistant {
  void _markChange(_ItemField field, {bool canUndoName = false}) {
    _lastEdit = (
      id: focus,
      revision: store.revision,
      field: field,
      canUndoName: canUndoName,
    );
  }

  Future<Reply> _rename(Memory row, String value, bool local) async {
    if (row.name == value) return _say('名称已经是「$value」。', row);
    await store.renameItem(row, value, local: local);
    focus = row.id;
    _markChange(_ItemField.name, canUndoName: true);
    _awaitingPlace = lib.location(current!) == '待补位置';
    return Reply(
      '已把「${row.name}」改名为「$value」。${_awaitingPlace ? '你准备把它放在哪里？' : ''}',
      ids: [row.id],
      changed: true,
      renamed: true,
    );
  }

  Reply _askWhich(_RenameChoices options) {
    _renameChoices = options;
    if (options.ids.length <= 1) {
      if (options.ids.isNotEmpty) focus = options.ids.single;
      final old = options.draft?.name ?? current?.name ?? '';
      final label = old.isEmpty ? '这件物品' : '「$old」';
      return Reply(
        '要把$label的名称改成「${options.name}」吗？请说「确认」或直接说正确的名字。',
        ids: options.ids,
        proposedName: options.name,
      );
    }
    focus = '';
    _lastEdit = null;
    _awaitingPlace = false;
    return Reply(
      '要把哪一件改名为「${options.name}」？请点选或说「第二个」。',
      ids: options.ids,
      proposedName: options.name,
      choose: true,
      lookup: true,
    );
  }

  Future<Reply>? _resolveRename(
    _RenameChoices options,
    String input,
    String? chosen,
    bool local,
    bool speech,
  ) {
    final text = _trim(input).replaceAll(RegExp(r'\s'), '');
    if (RegExp(r'^(取消|算了|不改了|放弃)$').hasMatch(text)) {
      return Future.value(const Reply('已取消改名。'));
    }
    final single = options.ids.length <= 1;
    final confirm = RegExp(r'^(确认|确定|没错|对的?|好的?|是的?|就这个|确认改名)$').hasMatch(text);
    final number = _choice(text);
    if (!single && confirm) return Future.value(_askWhich(options));
    final correction = text.replaceFirst(_fixIntro, '');
    final replacesName =
        single &&
        (text != correction || ItemDraft._thing.hasMatch(correction)) &&
        _nameCommand(correction) == null &&
        _placeIntro.firstMatch(correction) == null;
    if (!confirm && number == null && chosen == null && !replacesName) {
      return null;
    }
    if (options.revision != store.revision) {
      return Future.value(const Reply('物品已有变化，请重新选择。'));
    }
    if (single) {
      final name = replacesName ? _cleanName(correction, speech) : options.name;
      if (!confirm &&
          (!replacesName ||
              !_validName(name) ||
              _placeHint.hasMatch(name) ||
              _uncertain.hasMatch(name))) {
        return Future.value(_askWhich(options));
      }
      final pending = options.draft;
      if (pending != null) {
        pending.local = pending.local || local || options.local;
        return Future.value(pending.rename(name, '确认改名为$name'));
      }
      if (current == null || focus != options.ids.single) {
        return Future.value(const Reply('当前物品已改变，请重新选择。'));
      }
      return _rename(current!, name, local || options.local);
    }
    if (number != null && number > options.ids.length) {
      return Future.value(_askWhich(options));
    }
    final id = number == null ? chosen! : options.ids[number - 1];
    final row = lib.get(id);
    if (row == null ||
        !row.item ||
        !options.ids.contains(id) ||
        chosen != null && chosen != id) {
      return Future.value(const Reply('请重新确认要改名的物品。'));
    }
    return _rename(row, options.name, local || options.local);
  }

  Future<Reply> _correctPlace(Memory current, String value, bool local) async {
    final row = current.copy()
      ..place = value
      ..parent = ''
      ..borrower = ''
      ..private = local || current.private;
    await store.save([row], correction: true);
    _awaitingPlace = false;
    _markChange(_ItemField.place);
    return _say('已把「${row.name}」的位置更正为$value。', row, change: true);
  }

  Future<Reply?> _editItem(
    String text,
    bool local,
    bool Function() valid,
    bool speech, {
    List<String>? candidates,
  }) async {
    final pending = draft;
    final target = current?.item == true ? current : null;
    final edit = _lastEdit;
    final last = pending != null
        ? pending._lastField
        : edit != null &&
              edit.id == target?.id &&
              edit.revision == store.revision
        ? edit.field
        : null;
    if (RegExp(
      r'^(?:帮我)?(?:(?:撤销|撤回)(?:上次|刚才的?|这次)?(?:改名|重命名|更名|修改)?|取消改名)$',
    ).hasMatch(text)) {
      if (pending != null) return pending.undoRename();
      if (last != _ItemField.name ||
          edit?.canUndoName != true ||
          !store.canUndo) {
        return const Reply('当前没有可以撤销的改名。');
      }
      await store.undo();
      _lastEdit = null;
      final restored = lib.get(edit!.id);
      if (_closed || restored == null || focus != restored.id) {
        return const Reply('已撤销改名。');
      }
      _awaitingPlace = lib.location(restored) == '待补位置';
      return Reply('已撤销改名，恢复为「${restored.name}」。', ids: [focus]);
    }
    final fix = _fixIntro.firstMatch(text);
    final value = (fix == null ? text : text.substring(fix.end)).trim();
    final command = _nameCommand(value);
    final place = _placeIntro.firstMatch(value);
    final naturalName = _naturalName.hasMatch(value);
    final naming = command != null || _nameHint.hasMatch(value) || naturalName;
    // A combined draft sentence is parsed as a unit by ItemDraft.answer.
    if (pending != null &&
        command != null &&
        (command.target.isEmpty || command.target == pending.name) &&
        RegExp(r'放在|放到|放进|搁在|收在').hasMatch(command.name) &&
        !_uncertain.hasMatch(text)) {
      return pending.answer('名字叫${command.name}');
    }
    if (fix != null && current?.item == false && pending == null && !naming) {
      return null;
    }
    if ((pending != null ||
            naming ||
            fix != null ||
            place != null ||
            _awaitingPlace) &&
        _uncertain.hasMatch(text)) {
      return const Reply('还没有修改。请确认要改的物品、字段和新内容。');
    }
    if (fix != null && value.isEmpty) {
      return last == _ItemField.name
          ? const Reply('要改成什么名字？可以说「名字改成鼠标3」。')
          : _askField;
    }
    if (command == null &&
        place == null &&
        RegExp(r'改成|改为|换成|改一下|纠正一下').hasMatch(value)) {
      return _askField;
    }
    final correctName = fix != null && last == _ItemField.name && place == null;
    final useName = command != null || correctName;
    final name = _cleanName(command?.name ?? value, speech);
    // A common Vosk homophone for 二 is 而. Never commit a guessed number.
    final uncertainNumber =
        speech && RegExp(r'(鼠标|耳机|手机|键盘|充电宝|硬盘|平板|转接头)[而儿尔]$').hasMatch(name);
    final proposedName = uncertainNumber
        ? '${name.substring(0, name.length - 1)}2'
        : name;
    if (useName &&
        (!_validName(name) ||
            correctName && command == null && _placeHint.hasMatch(name))) {
      return _askField;
    }
    final namedTarget = command?.target ?? '';
    Memory? row = target;
    if (useName &&
        pending != null &&
        namedTarget.isNotEmpty &&
        namedTarget != pending.name) {
      return const Reply('当前正在补充照片，请说「名字改成…」或先退出草稿。');
    }
    if (useName && pending == null) {
      if (namedTarget.isNotEmpty && _key(namedTarget).isEmpty) return _askField;
      final ids = namedTarget.isNotEmpty
          ? lib.ordered
                .where(
                  (m) =>
                      m.item &&
                      [
                        m.name,
                        ...m.aliases.split(RegExp(r'[，,、;/；\s]+')),
                      ].any((n) => _key(n).contains(_key(namedTarget))),
                )
                .map((m) => m.id)
                .toList()
          : candidates ?? (target == null ? <String>[] : [target.id]);
      if (ids.length > 1) {
        return _askWhich((
          ids: ids,
          name: proposedName,
          draft: null,
          revision: store.revision,
          local: local,
        ));
      }
      row = ids.isEmpty ? null : lib.get(ids.single);
      if (row == null || !row.item) {
        return const Reply('请先指明哪件物品要改名。可以先问我它在哪里。');
      }
    }
    if (pending == null && row == null) {
      if (naming || place != null || fix != null) {
        return const Reply('请先选中要修改的物品。');
      }
      return null;
    }
    Reply confirmName(String proposed) => _askWhich((
      ids: pending == null ? [row!.id] : <String>[],
      draft: pending,
      name: proposed,
      revision: store.revision,
      local: local,
    ));
    if (useName && uncertainNumber) return confirmName(proposedName);
    if (fix != null &&
        !useName &&
        place == null &&
        !_placeHint.hasMatch(value)) {
      return _askField;
    }
    final ref = pending == null ? row : pending.base;
    final privateContext =
        local ||
        ref?.private == true ||
        ref != null && lib.ancestors(ref).any((m) => m.private);
    final asksForNote = RegExp(r'备注|补充|特点|颜色是|型号是|记个说明').hasMatch(value);
    final asksForPlace =
        place != null ||
        _placeHint.hasMatch(value) ||
        RegExp(r'放在|搁在|收在|位置是|存放在').hasMatch(value);
    // A short new device name after a rename isn't an answer to "where?".
    if (!useName &&
        !asksForPlace &&
        !asksForNote &&
        !naming &&
        (pending != null || _awaitingPlace) &&
        last == _ItemField.name &&
        ItemDraft._thing.hasMatch(value) &&
        ItemDraft.possibleName(value) == value &&
        _validName(name)) {
      return confirmName(proposedName);
    }
    final usePlan =
        cloud.canPlan &&
        !privateContext &&
        !_uncertain.hasMatch(text) &&
        text.length <= 300 &&
        (pending != null || useName || naming);
    _Edit? plan;
    var needsClarification = false;
    if (usePlan) {
      final owner = focus;
      try {
        final result = await cloud.planEdit(
          text,
          localOnly: privateContext,
          draft: pending != null,
          name: pending?.name ?? row!.name,
          hasPlace: pending?.hasPlace ?? (lib.location(row!) != '待补位置'),
          lastField: last?.name,
        );
        needsClarification = result['operation'] == 'clarify';
        plan = _checkedEdit(result, text);
      } on MemoryError {
        // Use the same local interpretation without retrying this utterance.
      }
      if (!valid() ||
          owner != focus ||
          !identical(pending, draft) ||
          !cloud.enabled ||
          !cloud.smart) {
        return const Reply('已取消');
      }
    }
    if (useName) {
      // A model cannot switch an explicit rename to a location change or
      // substitute a different serial number.
      if (pending != null) return pending.rename(name, text);
      return _rename(row!, name, local);
    }
    if (naming) {
      if (plan?.field == _ItemField.name &&
          _validName(plan!.value) &&
          (naturalName || value.endsWith(plan.value)) &&
          !_placeHint.hasMatch(plan.value)) {
        final proposed = _cleanName(plan.value, speech);
        if (pending != null ||
            naturalName && RegExp(r'它|他|这个|这件').hasMatch(value)) {
          return confirmName(proposed);
        }
      }
      return const Reply('还没有修改名称。请说「名字改成…」。');
    }
    if (place != null || fix != null) {
      final location = ItemDraft.stripLocation(
        place == null ? value : value.substring(place.end),
      );
      if (location.isEmpty ||
          (place == null &&
              ItemDraft._thing.hasMatch(location) &&
              !_placeHint.hasMatch(location))) {
        return _askField;
      }
      if (pending != null) {
        pending.resetEdit();
        pending.place = location;
        pending._lastField = _ItemField.place;
        pending.source.add(text);
        return Reply(pending.prompt());
      }
      return _correctPlace(row!, location, local);
    }
    if (needsClarification) {
      return const Reply('这句话还没记下。要补充名称、位置还是备注？');
    }
    if (pending != null && plan != null && !(asksForNote && asksForPlace)) {
      if (plan.field == _ItemField.notes && asksForNote) {
        pending.resetEdit();
        pending.notes = [
          if (pending.notes.isNotEmpty) pending.notes,
          plan.value,
        ].join('\n');
        pending.source.add(text);
        pending._lastField = _ItemField.notes;
        return Reply(pending.prompt());
      }
      if (plan.field == _ItemField.place &&
          asksForPlace &&
          !RegExp(r'这是|名字|名称|叫|改名|[，,。]').hasMatch(value) &&
          !ItemDraft._thing.hasMatch(value.replaceFirst(plan.value, ''))) {
        final dest = ItemDraft.stripLocation(plan.value);
        if (dest.isNotEmpty) {
          pending.resetEdit();
          pending.place = dest;
          pending._lastField = _ItemField.place;
          pending.source.add(text);
          return Reply(pending.prompt());
        }
      }
      if (plan.field == _ItemField.name &&
          !asksForPlace &&
          !asksForNote &&
          _validName(plan.value) &&
          (value == plan.value ||
              value.endsWith(plan.value) && ItemDraft._intro.hasMatch(value))) {
        return pending.rename(_cleanName(plan.value, speech), text);
      }
    }
    return null;
  }
}
