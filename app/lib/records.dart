part of 'main.dart';

Future<DateTime?> _datePicker(BuildContext context, DateTime initial) =>
    showDatePicker(
      context: context,
      firstDate: DateTime(1900),
      lastDate: DateTime(2200),
      initialDate: initial.year < 1900 || initial.year >= 2200
          ? DateTime.now()
          : initial,
    );

Future<String?> _pick(ImageSource source) async {
  final image = await ImagePicker().pickImage(
    source: source,
    requestFullMetadata: false,
  );
  if (image == null) return null;
  return device.invokeMethod<String>('prepareImage', image.path);
}

Future<String> _identify(Cloud cloud, String path) async {
  final bytes = await device.invokeMethod<Uint8List>('previewImage', path);
  final label = await cloud.identify(bytes!, localOnly: false);
  if (label.isEmpty) throw MemoryError('没能辨认出物品，可以手动补充名称');
  return label;
}

Widget _photo(String path, {bool full = false, bool contain = false}) =>
    Image.file(
      File(path),
      fit: full || contain ? BoxFit.contain : BoxFit.cover,
      cacheWidth: full ? null : 380,
      errorBuilder: (_, error, stack) =>
          const Center(child: Icon(Icons.broken_image_outlined, color: muted)),
    );

Widget _strip(
  List<String> paths, {
  void Function(String)? remove,
  bool contain = false,
}) => SizedBox(
  height: 166,
  child: ListView.separated(
    scrollDirection: Axis.horizontal,
    separatorBuilder: (_, i) => gap,
    itemCount: paths.length,
    itemBuilder: (ctx, i) => ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: Stack(
        children: [
          SizedBox(
            width: paths.length == 1 ? MediaQuery.sizeOf(ctx).width - 40 : 164,
            height: 166,
            child: GestureDetector(
              onTap: () => showDialog<void>(
                context: ctx,
                builder: (c) => Dialog.fullscreen(
                  backgroundColor: Colors.black,
                  child: SafeArea(
                    child: Stack(
                      children: [
                        Center(
                          child: InteractiveViewer(
                            maxScale: 6,
                            child: _photo(paths[i], full: true),
                          ),
                        ),
                        const CloseButton(color: Colors.white),
                      ],
                    ),
                  ),
                ),
              ),
              child: _photo(paths[i], contain: contain),
            ),
          ),
          if (remove != null)
            Positioned(
              right: 4,
              top: 4,
              child: IconButton.filled(
                style: IconButton.styleFrom(backgroundColor: Colors.black54),
                onPressed: () => remove(paths[i]),
                tooltip: '移除照片',
                icon: const Icon(Icons.close),
              ),
            ),
        ],
      ),
    ),
  ),
);

class Editor extends StatefulWidget {
  final MemoryStore db;
  final Cloud cloud;
  final Memory? row;
  final bool local, move, loan;
  final String? raw;
  final List<String> images;
  final int errors;
  const Editor(
    this.db,
    this.cloud, {
    super.key,
    this.row,
    this.local = false,
    this.move = false,
    this.loan = false,
    this.raw,
    this.images = const [],
    this.errors = 0,
  });
  @override
  State<Editor> createState() => _EditorState();
}

class _EditorState extends State<Editor> {
  Memory? get old => widget.row;
  MemoryStore get db => widget.db;
  late final name = TextEditingController(text: old?.name),
      person = TextEditingController(text: old?.person),
      notes = TextEditingController(text: old?.notes ?? widget.raw),
      alias = TextEditingController(text: old?.aliases),
      location = TextEditingController(text: widget.move ? '' : old?.place),
      holder = TextEditingController(text: widget.move ? '' : old?.borrower),
      money = TextEditingController(
        text: old?.amount.split(' ').first ?? _sharedAmount(),
      );
  String? _sharedAmount() {
    final cents = amountIn(widget.raw ?? '');
    if (cents == null) return null;
    return (cents / 100).toStringAsFixed(cents % 100 == 0 ? 0 : 2);
  }

  late final paths = [
    for (final f in old?.photos ?? <String>[]) db.file(f).path,
    ...widget.images,
  ];
  late final temporary = {...widget.images};
  late bool local = db.flag('privacy') || (old?.private ?? widget.local),
      item =
          old?.item ??
          (!widget.loan && (widget.images.isNotEmpty || widget.raw == null));
  late LoanKind? loan = old?.loan ?? (widget.loan ? LoanKind.lend : null);
  late String parent = widget.move ? '' : old?.parent ?? '';
  late DateTime when =
      old?.occurred ?? eventDay(widget.raw ?? '', DateTime.now());
  bool busy = false;

  @override
  void dispose() {
    for (final c in [name, person, notes, alias, location, holder, money]) {
      c.dispose();
    }
    for (final file in temporary) {
      if (p.basename(file).startsWith('xy-photo-')) {
        unawaited(_discard(File(file)));
      }
    }
    super.dispose();
  }

  Future<void> _discard(File tmp) async {
    try {
      await tmp.delete();
    } on FileSystemException {
      /* Cleared with app cache. */
    }
  }

  Future<void> _work(Future<void> Function() task) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await task();
    } catch (e) {
      if (mounted) message(context, failure(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> add(ImageSource source) => _work(() async {
    final path = await _pick(source);
    if (path == null) return;
    if (!mounted) {
      await _discard(File(path));
      return;
    }
    temporary.add(path);
    paths.add(path);
  });
  void identify() => _work(() async {
    if (local || paths.isEmpty) return;
    if (!widget.cloud.enabled) throw MemoryError('请先在设置中配置联网 AI');
    final agree = await confirm(
      context,
      '识别第一张照片？',
      '将缩小后的照片发给通义千问，可能产生费用。结果可在保存前修改。',
      '识别',
    );
    if (!agree || !mounted || local) return;
    final result = await _identify(widget.cloud, paths.first);
    if (!mounted) return;
    final use = await confirm(context, '识别结果', '看起来像$result', '填入记录');
    if (use && mounted) {
      if (name.text.trim().isEmpty || name.text == '照片记忆') {
        name.text = result.split('。').first;
      }
      notes.text = [
        if (notes.text.trim().isNotEmpty) notes.text,
        result,
      ].join('\n');
    }
  });
  void save() => _work(() async {
    final who = person.text.trim();
    final title = loan?.title(who) ?? name.text.trim(),
        body = notes.text.trim(),
        value = money.text.trim();
    if (loan != null && (who.isEmpty || who.length > 24 || value.isEmpty)) {
      throw MemoryError('请填写对方姓名（不超过24个字）和借还金额');
    }
    if (title.isEmpty && body.isEmpty && paths.isEmpty) {
      throw MemoryError('请先添加一张照片或一句描述');
    }
    if (!item &&
        value.isNotEmpty &&
        !RegExp(r'^\d{1,8}(\.\d{1,2})?$').hasMatch(value)) {
      throw MemoryError('金额请填数字，最多两位小数');
    }
    if (widget.move &&
        location.text.trim().isEmpty &&
        parent.isEmpty &&
        holder.text.trim().isEmpty) {
      throw MemoryError('请填入位置、选择容器或填入借用人');
    }
    if (old != null && old != db.library.get(old!.id)) {
      throw MemoryError('这条记录已有变化，请重新打开');
    }
    final row =
        old?.copy() ??
        Memory(
          name: '',
          raw: widget.raw ?? (body.isEmpty ? title : body),
          created: DateTime.now(),
        );
    row.name = title.isNotEmpty
        ? title
        : body.isEmpty
        ? '照片记忆'
        : noteTitle(body);
    row.notes = body;
    row.aliases = alias.text.trim();
    row.item = item;
    row.loan = loan;
    row.person = loan == null ? '' : who;
    row.private = local;
    row.occurred = when;
    row.pending = false;
    row.cents = item || value.isEmpty
        ? null
        : int.parse(value.split('.').first) * 100 +
              (value.contains('.')
                  ? int.parse(value.split('.').last.padRight(2, '0'))
                  : 0);
    if (loan == null &&
        !item &&
        old?.cents != null &&
        old?.cents != row.cents) {
      final original = RegExp(r'\d{1,8}(?:\.\d{1,2})?\s*(?:元|块)');
      if (old!.notes == body) {
        row.notes = body.replaceFirst(original, row.amount);
      }
      if (old!.name == row.name && row.amount.isNotEmpty) {
        row.name = row.name.replaceFirst(original, row.amount);
      }
    }
    row.place = item ? location.text.trim() : '';
    row.parent = item ? parent : '';
    row.borrower = item ? holder.text.trim() : '';
    row.photos = [];
    for (final src in paths) {
      if (temporary.contains(src)) {
        final name = '${newId()}.jpg';
        await File(src).copy(db.file(name).path);
        row.photos.add(name);
      } else {
        row.photos.add(p.basename(src));
      }
    }
    if (old != null && !widget.move && old!.encode() != row.encode()) {
      row.corrections.add(
        '${stamp(DateTime.now())}  手动更正 ${row.name} ${row.amount}',
      );
    }
    if (!mounted) return;
    await db.save([row], correction: old != null && !widget.move);
    if (mounted) Navigator.of(context).pop(row.id);
  });
  Widget field(
    TextEditingController controller,
    String title, {
    bool multi = false,
    bool decimal = false,
    bool focus = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: TextField(
      controller: controller,
      maxLines: multi ? 6 : 1,
      minLines: multi ? 2 : 1,
      autofocus: focus,
      keyboardType: decimal
          ? const TextInputType.numberWithOptions(decimal: true)
          : null,
      decoration: InputDecoration(labelText: title, alignLabelWithHint: multi),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final move = widget.move;
    final containers = db.library.ordered.where(
      (m) =>
          m.item &&
          m.id != old?.id &&
          !db.library.ancestors(m).any((a) => a.id == old?.id),
    );
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            move
                ? '移动${old!.name}'
                : old != null
                ? '补充或更正'
                : widget.raw != null
                ? '分享预览'
                : '记一件事',
          ),
        ),
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 5, 20, 12),
            child: FilledButton(
              onPressed: busy ? null : save,
              child: Text(
                busy
                    ? '正在处理…'
                    : move
                    ? '更新位置'
                    : old == null
                    ? '记下'
                    : '保存更改',
              ),
            ),
          ),
        ),
        body: AbsorbPointer(
          absorbing: busy,
          child: ListView(
            padding: inset,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            children: [
              space,
              if (!move) ...[
                if (widget.errors > 0)
                  Text('有 ${widget.errors} 张图片读取失败，请重新选择。'),
                if (paths.isNotEmpty)
                  _strip(paths, remove: (s) => setState(() => paths.remove(s))),
                Wrap(
                  spacing: 5,
                  children: [
                    TextButton.icon(
                      onPressed: () => add(ImageSource.camera),
                      icon: const Icon(Icons.photo_camera_outlined),
                      label: const Text('拍照'),
                    ),
                    TextButton.icon(
                      onPressed: () => add(ImageSource.gallery),
                      icon: const Icon(Icons.photo_library_outlined),
                      label: const Text('相册'),
                    ),
                    if (loan == null && !local && paths.isNotEmpty)
                      TextButton.icon(
                        onPressed: identify,
                        icon: const Icon(Icons.auto_awesome_outlined),
                        label: const Text('识图'),
                      ),
                  ],
                ),
                if (old == null)
                  SegmentedButton<int>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: 0, label: Text('物品')),
                      ButtonSegment(value: 1, label: Text('生活记忆')),
                      ButtonSegment(value: 2, label: Text('借还')),
                    ],
                    selected: {
                      item
                          ? 0
                          : loan == null
                          ? 1
                          : 2,
                    },
                    onSelectionChanged: (s) => setState(() {
                      item = s.first == 0;
                      loan = s.first == 2 ? loan ?? LoanKind.lend : null;
                    }),
                  ),
                space,
                if (loan == null)
                  field(name, item ? '物品名称（可选）' : '标题（可选）')
                else ...[
                  DropdownButtonFormField<LoanKind>(
                    value: loan,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: '借还类型'),
                    items: [
                      for (final kind in LoanKind.values)
                        DropdownMenuItem(
                          value: kind,
                          child: Text('${kind.label} · ${kind.title("对方")}'),
                        ),
                    ],
                    onChanged: (kind) {
                      if (kind != null) setState(() => loan = kind);
                    },
                  ),
                  space,
                  field(person, '对方姓名'),
                ],
              ] else ...[
                Text('上次记录在 ${db.library.location(old!)}', style: small),
                space,
              ],
              if (item) ...[
                field(location, move ? '新位置' : '位置（可选）', focus: move),
                if (containers.isNotEmpty) ...[
                  DropdownButtonFormField<String>(
                    value: parent,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: '放在哪个容器里'),
                    items: [
                      const DropdownMenuItem(value: '', child: Text('不关联容器')),
                      for (final row in containers)
                        DropdownMenuItem(
                          value: row.id,
                          child: Text(
                            '${row.name} · ${db.library.location(row)}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (value) => setState(() => parent = value ?? ''),
                  ),
                  space,
                ],
                field(holder, '借用人（可选）'),
              ] else ...[
                ListTile(
                  title: const Text('发生日期'),
                  trailing: Text(stamp(when, time: false)),
                  onTap: () async {
                    final d = await _datePicker(context, when);
                    if (mounted && d != null) setState(() => when = d);
                  },
                ),
                space,
                field(
                  money,
                  loan == null ? '金额（元，可选）' : '金额（元）',
                  decimal: true,
                ),
              ],
              if (!move) ...[
                field(
                  notes,
                  widget.raw != null ? '分享内容' : '补充描述（可选）',
                  multi: true,
                ),
                field(alias, '别名或关键词，用空格分开'),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: local,
                  onChanged: db.flag('privacy')
                      ? null
                      : (v) => setState(() => local = v),
                  title: const Text('仅本机'),
                  subtitle: const Text('这条记录和照片不发给联网 AI'),
                ),
                space,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class Details extends StatefulWidget {
  final HomeState home;
  final String id;
  const Details(this.home, this.id, {super.key});
  @override
  State<Details> createState() => _DetailsState();
}

class _DetailsState extends State<Details> {
  HomeState get home => widget.home;
  MemoryStore get db => home.db;
  bool loading = false;
  Future<void> retry(Memory m) async {
    if (m.private || !m.pending || loading) return;
    setState(() => loading = true);
    try {
      final data = await home.cloud.understand(m.raw, localOnly: m.private);
      if (!mounted || db.library.get(m.id) != m) return;
      if (data['notes'] is! String && data['title'] is! String) {
        throw MemoryError('本次未能整理，请手动补充');
      }
      final row = m.copy()..pending = false;
      home.assistant.enrich(row, data);
      await db.save([row]);
    } catch (e) {
      if (mounted) message(context, failure(e));
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> remove(Memory m) async {
    if (!await confirm(
      context,
      '删除「${brief(m.name, 16)}」？',
      '这条记忆和它的附件将从本机移除。',
      '删除',
    )) {
      return;
    }
    if (!mounted) return;
    try {
      await db.remove(m.id);
      if (mounted) {
        Navigator.pop(context);
        message(home.context, '已删除', undo: home.undoAction());
      }
    } catch (e) {
      if (mounted) message(context, failure(e));
    }
  }

  Widget section(String title, Widget child) => Padding(
    padding: const EdgeInsets.only(bottom: 17),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(3, 3, 0, 8),
          child: Text(title, style: small),
        ),
        child,
      ],
    ),
  );
  Widget note(String text) => panel(
    SelectableText(text, style: const TextStyle(height: 1.6, fontSize: 16)),
    padding: const EdgeInsets.all(16),
  );
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: db,
    builder: (context, _) {
      final lib = db.library, m = lib.get(widget.id);
      if (m == null) {
        return Scaffold(
          appBar: AppBar(),
          body: const Center(child: Text('记录已移除')),
        );
      }
      final children = lib.children(m.id);
      final grouped = lib.ordered
          .where(
            (other) =>
                other.id != m.id &&
                m.source == other.source &&
                !children.contains(other),
          )
          .toList();
      return Scaffold(
        appBar: AppBar(
          title: Text(
            m.item
                ? '物品详情'
                : m.loan == null
                ? '生活记忆'
                : '借还详情',
          ),
          actions: [
            IconButton(
              onPressed: loading ? null : () => remove(m),
              tooltip: '删除',
              icon: const Icon(Icons.delete_outline),
            ),
          ],
        ),
        body: ListView(
          padding: inset,
          children: [
            space,
            Text(
              m.name,
              style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 7),
            Text(
              '${m.private ? '仅本机  ·  ' : ''}${m.item ? '更新于 ${stamp(m.updated)}' : '发生于 ${stamp(m.occurred, time: false)}'}',
              style: small,
            ),
            space,
            if (m.item)
              panel(
                Row(
                  children: [
                    const Icon(Icons.location_on_outlined, color: teal),
                    gap,
                    Expanded(
                      child: Text(
                        lib.location(m),
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.w600,
                          color: teal,
                        ),
                      ),
                    ),
                  ],
                ),
                padding: const EdgeInsets.all(18),
              )
            else if (m.amount.isNotEmpty)
              Text(
                m.amount,
                style: const TextStyle(
                  fontSize: 22,
                  color: teal,
                  fontWeight: FontWeight.w700,
                ),
              ),
            space,
            Row(
              children: [
                if (m.item) ...[
                  Expanded(
                    child: FilledButton(
                      onPressed: () => home.edit(row: m, move: true),
                      child: const Text('移动位置'),
                    ),
                  ),
                  gap,
                ],
                Expanded(
                  child: FilledButton.tonal(
                    onPressed: () => home.edit(row: m),
                    child: const Text('补充或更正'),
                  ),
                ),
              ],
            ),
            space,
            if (m.pending && !m.private)
              ListTile(
                title: const Text('已保存，尚未整理'),
                trailing: TextButton(
                  onPressed: loading ? null : () => retry(m),
                  child: Text(loading ? '整理中' : '重试整理'),
                ),
              ),
            if (m.photos.isNotEmpty)
              section(
                '记录时的照片，位置以最近更新为准',
                _strip(m.photos.map((name) => db.file(name).path).toList()),
              ),
            if (m.notes.isNotEmpty && m.notes != m.raw)
              section('补充信息', note(m.notes)),
            if (m.aliases.isNotEmpty) section('别名与关键词', note(m.aliases)),
            if (m.raw.isNotEmpty)
              section('原话  ·  ${stamp(m.created)}', note(m.raw)),
            if (children.isNotEmpty) section('收纳的物品', home._cards(children)),
            if (grouped.isNotEmpty) section('同一次记录', home._cards(grouped)),
            if (m.history.isNotEmpty)
              section(
                '位置变化',
                panel(
                  Column(
                    children: [
                      for (final event in m.history.reversed)
                        ListTile(
                          leading: const Icon(Icons.history),
                          title: Text(event.path),
                          subtitle: Text(
                            '${stamp(event.at)}  ·  ${event.reason}',
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            if (m.corrections.isNotEmpty)
              section('更正记录', note(m.corrections.reversed.join('\n'))),
            space,
          ],
        ),
      );
    },
  );
}
