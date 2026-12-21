part of 'assistant.dart';

/// The only owner of unsaved camera output. Only an explicit save copies
/// these files to permanent media and writes an item (and optional container).
class ItemDraft {
  ItemDraft({this.base}) {
    if (base != null) {
      name = base!.name == '照片记忆' ? '' : base!.name;
      local = base!.private;
      notes = base!.notes;
    }
  }
  final Memory? base;
  PhotoDescription? description;
  PhotoSearch? search;
  final photos = <String>[];
  final source = <String>[];
  String name = '', place = '', notes = '';
  bool local = false;
  bool needsPhoto = false;
  _ItemField? _lastField;
  String? _previousName;
  void resetEdit() {
    _lastField = null;
    _previousName = null;
  }

  Reply rename(String value, String raw) {
    if (name == value) return Reply('名称已经是「$name」。${prompt()}');
    _previousName = name;
    name = value;
    _lastField = _ItemField.name;
    source.add(raw);
    return Reply('名称已改为「$name」。${prompt()}', renamed: true);
  }

  Reply undoRename() {
    if (_previousName == null || _lastField != _ItemField.name) {
      return const Reply('当前草稿没有可撤销的改名。');
    }
    name = _previousName!;
    if (source.isNotEmpty) source.removeLast();
    resetEdit();
    return Reply('已撤销改名。${prompt()}');
  }

  bool get hasPlace =>
      place.isNotEmpty ||
      base != null &&
          (base!.parent.isNotEmpty ||
              base!.place.isNotEmpty ||
              base!.borrower.isNotEmpty);

  static final _thing = RegExp(
    r'鼠标|键盘|手机|充电器|充电宝|平板|耳机|衣服|外套|转接头|手表|相机|硬盘|钥匙|钱包|背包|水杯|眼镜|护照|票据|证件|电池|遥控器|数据线|螺丝刀|银行卡|身份证|玩具|水壶|笔记本|电脑|雨伞|卡片|盒子|配件|书包|合同|药品|收纳箱',
  );
  static final _intro = RegExp(
    r'^(?:(?:他|她|它|这个|这件东西)?的?(?:名字|名称)(?:叫做|叫|是|改成|改为)|这个是|这是|它是|它叫|他叫|这个叫|叫做|叫|是|我有|我要记一下|帮我记一下|记一下|记住|记下|物品是|名字改成|改名为|名称改成|名叫|我的|一个|一把|一台|一部|一张|一副|这是一件|一件|，| )+',
  );
  static final _where = RegExp(
    r'^(?:我|就|准备|打算|把它|它|这件|位置是|位置改成|位置在|改到|改成|放在|放到了?|放进了?|放入|放到|收在|放回|放|在|搁在|移到|搬到|挪到|了|，| )+',
  );
  static String stripLocation(String s) => _dest(s.replaceFirst(_where, ''));

  static String? possibleName(String input) {
    if (input.length > 32 ||
        RegExp(
          r'昨天|今天|上周|不吃|喜欢|准备|好像|明天|刚才|之前|说错|改成|取消|记错|不要|帮我找|可能|补充|备注|[，,。;；]|元|块钱|放在|借给',
        ).hasMatch(input)) {
      return null;
    }
    final name = input.replaceFirst(_intro, '').trim();
    if (name.isEmpty ||
        name.length > 18 ||
        RegExp(
          r'过|需要|坏了|见面|吃饭|去吃|去了|记录|笔记|丢了|买了|忘了|上班|还了|要去|看了|到了|找到|说过|吃了',
        ).hasMatch(name)) {
      return null;
    }
    if (_thing.hasMatch(name) ||
        _intro.hasMatch(input) &&
            !RegExp('内容|心情|日记|事情|一件事|一段话|消息').hasMatch(name) ||
        (name.length <= 3 &&
            !RegExp(
              r'记|好|了|谢谢|收到|不用|继续|确定|暂停|结束|没有|取消|嗯|你|我|他|她|它|^[0-9]+$',
            ).hasMatch(name))) {
      return name;
    }
    return null;
  }

  String prompt({bool photo = false}) {
    if (!hasPlace) {
      if (name.isNotEmpty) return '你准备把$name放在哪里？';
      return photo ? '收到照片了。你准备把它放在哪里？想找它的话，可以问我「上次放哪了」。' : '你准备把它放在哪里？';
    }
    if (name.isEmpty) return '位置是$place。这件东西叫什么？';
    final summary = place.isEmpty ? '已补充$name的照片。' : '$name，放在$place。';
    return '$summary还要补充什么吗？说「保存」就能记下。';
  }

  Reply answer(String input) {
    if (input.isEmpty) return Reply(prompt());
    if (RegExp(r'^(暂时不知道|还没想好|不知道|跳过|先不说|先不填|没有了|不补充了|没了)$').hasMatch(input)) {
      return const Reply('可以留空。说「保存」或点下方的「记下」即可。');
    }
    final note = RegExp(
      r'^(?:补充一下|补充|备注一下|备注|它是|这件是|这个是|颜色是|型号是|品牌是|它的特点是)[，,：: ]*(.+)$',
    ).firstMatch(input);
    final parts = RegExp(
      r'^(.{0,30}?)[，, ]*(?:准备|打算|就)?(?:放在|放到了?|放进了?|放入|收在|移到|搁在|放回|放|在)(.+)$',
    ).firstMatch(input);
    final named = input.replaceFirst(_intro, '');
    final explicitPlace = _where.hasMatch(input) && !_intro.hasMatch(input);
    final locationWord = RegExp(
      r'上面?|下面?|里面?|旁边|附近|左侧|右侧|床头|抽屉|柜子?|冰箱|客厅|餐厅|卧室|书房|书桌|厨房|阳台|玄关|门口|仓库|车库|车内|卫生间|办公室|储物间|箱子|盒子|桌面|架子|第.层',
    ).hasMatch(input);
    if (RegExp('^(说错了|刚才说错了|不对|改一下|改个名字)').hasMatch(input)) {
      return const Reply('可以说「名字改成…」或「位置改成…」。');
    }
    final oldName = name, oldPlace = place, oldNotes = notes;
    resetEdit();
    if (note != null &&
        (name.isNotEmpty && parts == null ||
            input.startsWith('补充') ||
            input.startsWith('备注') ||
            input.startsWith('颜色') ||
            input.startsWith('型号'))) {
      notes = [if (notes.isNotEmpty) notes, note[1]!].join('\n');
    } else if (parts != null) {
      final object = parts[1]!
          .replaceFirst(RegExp(r'^(?:我想|我要|我准备|我打算|准备|打算|我把|把|先|要|就|将)+'), '')
          .replaceFirst(_intro, '')
          .trim();
      if (object.isNotEmpty &&
          !RegExp(
            r'^(我|我把它|它|把它|这个|这件东西|就|我准备|准备|我打算|它就|这东西|它给|这个东西|它的位置|位置|位置是)$',
          ).hasMatch(object)) {
        name = object.replaceFirst(RegExp('^我把|^把'), '');
      }
      place = _dest(parts[2]!);
    } else if (explicitPlace ||
        locationWord && name.isEmpty && !_intro.hasMatch(input)) {
      place = stripLocation(input);
    } else if (named != input && named.isNotEmpty ||
        name.isEmpty && _thing.hasMatch(input)) {
      name = named;
    } else if (!hasPlace) {
      place = stripLocation(input);
    } else if (name.isEmpty) {
      name = named;
    } else {
      notes = [if (notes.isNotEmpty) notes, input].join('\n');
    }
    if (oldName != name && place == oldPlace && notes == oldNotes) {
      _lastField = _ItemField.name;
      _previousName = oldName;
    } else if (oldName == name && place != oldPlace) {
      _lastField = _ItemField.place;
    } else if (oldNotes != notes) {
      _lastField = _ItemField.notes;
    }
    source.add(input);
    return Reply(prompt());
  }

  Future<void> discard() async {
    for (final path in photos) {
      if (p.basename(path).startsWith('xy-photo-')) await _clean(File(path));
    }
  }

  static Future<void> _clean(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      /* already released by Android */
    }
  }
}
