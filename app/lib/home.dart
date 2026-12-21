part of 'main.dart';

typedef _Turn = ({
  String input,
  Reply reply,
  int revision,
  bool local,
  bool query,
});

class Home extends StatefulWidget {
  final MemoryStore db;
  final Cloud cloud;
  const Home(this.db, this.cloud, {super.key});
  @override
  State<Home> createState() => HomeState();
}

class HomeState extends State<Home> with WidgetsBindingObserver {
  MemoryStore get db => widget.db;
  Cloud get cloud => widget.cloud;
  late final assistant = Assistant(db, cloud);
  late final voice = VoiceSession(
    db,
    (s, valid) => submit(s, valid: valid),
    notice,
  );
  final input = TextEditingController(), search = TextEditingController();
  final keyboard = FocusNode(), searchBox = FocusNode();
  final turns = <_Turn>[];
  int page = 0;
  DateTime? date;
  bool chat = false, busy = false, local = false;
  bool foreground = true;
  final entries = <Map>[];
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    db.addListener(redraw);
    voice.addListener(redraw);
    device.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'entry':
          entries.add(call.arguments as Map);
          _handleEntries();
        case 'ready':
        case 'partial':
          voice.event(call.method, call.arguments as String?);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final initial = await device.invokeListMethod<dynamic>('connect');
      if (!mounted) return;
      entries.addAll(initial?.whereType<Map>() ?? []);
      _handleEntries();
    });
  }

  void redraw() {
    if (mounted) setState(() {});
  }

  void notice(String s) {
    if (mounted) message(context, s);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    device.setMethodCallHandler(null);
    db.removeListener(redraw);
    voice.removeListener(redraw);
    voice.dispose();
    input.dispose();
    keyboard.dispose();
    search.dispose();
    searchBox.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      voice.end();
    }
    if (foreground) _handleEntries();
  }

  void _handleEntries() {
    if (!mounted ||
        !foreground ||
        _opening ||
        entries.isEmpty ||
        busy ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final e = entries.removeAt(0);
    _opening = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _opening = false;
      if (!mounted) return;
      if (!foreground) {
        entries.insert(0, e);
        return;
      }
      voice.end();
      switch (e['kind']) {
        case 'share':
          await edit(
            raw: e['text'] ?? '',
            incoming: List<String>.from(e['photos'] ?? []),
            errors: e['errors'] ?? 0,
          );
        case 'camera':
          await capture();
        case 'search':
          go(1, focus: true);
        case 'speak':
          go(0);
          voice.localOnly = local || assistant.current?.private == true;
          voice.single();
      }
      _handleEntries();
    });
    redraw();
  }

  void go(int index, {bool focus = false}) {
    voice.end();
    FocusScope.of(context).unfocus();
    setState(() {
      page = index;
      chat = false;
      if (focus) {
        search.clear();
        date = null;
      }
    });
    if (focus) searchBox.requestFocus();
  }

  void type() {
    setState(() {
      page = 0;
      chat = true;
    });
    keyboard.requestFocus();
  }

  Future<void> capture() async {
    if (busy) return;
    voice.end();
    try {
      final file = await _pick(ImageSource.camera);
      if (file != null && mounted) await edit(incoming: [file]);
    } catch (_) {
      if (!mounted) return;
      notice('暂时无法拍照，可以从相册选图');
      await edit();
    }
  }

  Future<void> edit({
    Memory? row,
    String? raw,
    List<String> incoming = const [],
    int errors = 0,
    bool move = false,
  }) async {
    voice.end();
    final id = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => Editor(
          db,
          cloud,
          row: row,
          raw: raw,
          images: incoming,
          errors: errors,
          local: local,
          move: move,
        ),
      ),
    );
    if (!mounted) return;
    if (id != null) {
      assistant.focus = id;
      if (row == null) {
        setState(() {
          page = 0;
          chat = true;
          turns.add((
            input: raw ?? '',
            reply: Reply(
              assistant.current?.name == '照片记忆'
                  ? '照片已保存。可以接着说「这是转接头，放在书房蓝盒子里」。'
                  : '记下了，可以接着补充或提问。',
              ids: [id],
              changed: true,
            ),
            revision: db.revision,
            local: local,
            query: false,
          ));
        });
      } else {
        message(context, '已保存更改', undo: undoAction());
      }
    }
    _handleEntries();
  }

  Future<void> details(Memory m) async {
    voice.end();
    assistant.focus = m.id;
    await Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => Details(this, m.id)));
    if (mounted) {
      redraw();
      _handleEntries();
    }
  }

  VoidCallback undoAction() {
    final version = db.revision;
    return () async {
      if (version != db.revision) {
        notice('记忆有新变化，本次未撤销');
        return;
      }
      try {
        await db.undo();
        if (mounted) {
          setState(() {
            turns.removeWhere((t) => t.revision == version && t.reply.changed);
            if (assistant.current == null) assistant.focus = '';
          });
        }
        notice('已撤销本次更改');
      } catch (e) {
        notice(failure(e));
      }
    };
  }

  Future<Reply> submit(
    String text, {
    String? chosen,
    bool? private,
    bool query = false,
    bool saveNote = false,
    bool Function()? valid,
  }) async {
    final content = text.trim();
    if (content.isEmpty || busy) return const Reply('请稍候');
    final only = private ?? local;
    if (valid == null) {
      voice.end();
      keyboard.unfocus();
      input.clear();
    }
    setState(() {
      page = 0;
      chat = true;
      busy = true;
    });
    final record = assistant.current;
    Reply reply;
    try {
      if (RegExp('这是什么|这是啥|识别.*照片|这有啥用|这个怎么用').hasMatch(content) &&
          record != null &&
          record.photos.isNotEmpty) {
        if (record.private || only) {
          reply = Reply('这张照片仅在本机保存，未发送识别。', ids: [record.id]);
        } else if (!cloud.enabled) {
          reply = Reply('识别照片需要先在设置里开启联网 AI。', ids: [record.id]);
        } else {
          final ok = await confirm(
            context,
            '识别这张照片？',
            '只发送「${record.name}」的第一张照片缩略图给通义千问，可能产生费用。',
            '发送识别',
          );
          if (!ok || !(valid?.call() ?? true)) {
            reply = const Reply('已取消识别');
          } else {
            final label = await _identify(
              cloud,
              db.file(record.photos.first).path,
            );
            reply = Reply('看起来像$label', ids: [record.id]);
          }
        }
      } else {
        reply = await assistant.turn(
          content,
          localOnly: only,
          queryOnly: query,
          saveNote: saveNote,
          chosen: chosen,
          stillValid: valid,
        );
      }
    } catch (e) {
      reply = Reply(failure(e), failed: true);
    }
    if (mounted) {
      setState(() {
        busy = false;
        if (valid?.call() ?? true) {
          voice.localOnly = local || assistant.current?.private == true;
          turns.add((
            input: content,
            reply: reply,
            revision: db.revision,
            local: only,
            query: query,
          ));
        }
      });
      _handleEntries();
    }
    return reply;
  }

  @override
  Widget build(BuildContext context) {
    final nested = page != 0 || chat || voice.active;
    return PopScope(
      canPop: !nested,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          if (voice.active) {
            voice.end();
          } else {
            go(0);
          }
        }
      },
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (page == 0)
                (chat ? _chat() : _start())
              else if (page == 1)
                _timeline()
              else
                Settings(this),
              if (voice.active) ColoredBox(color: paper, child: _speaker()),
            ],
          ),
        ),
        bottomNavigationBar:
            voice.active ||
                chat && page == 0 && MediaQuery.viewInsetsOf(context).bottom > 0
            ? null
            : DecoratedBox(
                decoration: const BoxDecoration(
                  border: Border(top: BorderSide(color: edge)),
                ),
                child: NavigationBar(
                  height: 69,
                  backgroundColor: Colors.transparent,
                  elevation: 0,
                  selectedIndex: page,
                  onDestinationSelected: (i) => go(i),
                  destinations: const [
                    NavigationDestination(
                      icon: Icon(Icons.chat_bubble_outline_rounded),
                      selectedIcon: Icon(Icons.chat_rounded, color: teal),
                      label: '对话',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.layers_outlined),
                      selectedIcon: Icon(Icons.layers_rounded, color: teal),
                      label: '记忆',
                    ),
                    NavigationDestination(
                      icon: Icon(Icons.settings_outlined),
                      selectedIcon: Icon(Icons.settings, color: teal),
                      label: '设置',
                    ),
                  ],
                ),
              ),
      ),
    );
  }

  Widget _mic({bool mini = false}) {
    final size = mini ? 49.0 : 114.0;
    void begin() {
      keyboard.unfocus();
      voice.localOnly = local || assistant.current?.private == true;
    }

    final button = Semantics(
      label: '按住说一句，轻点连续聊',
      button: true,
      onTap: busy
          ? null
          : () {
              begin();
              voice.down(1, Duration.zero, 0);
              voice.up(1, Duration.zero);
            },
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: busy
            ? null
            : (e) {
                begin();
                voice.down(e.pointer, e.timeStamp, e.position.dy);
              },
        onPointerMove: (e) => voice.move(e.pointer, e.position.dy),
        onPointerUp: (e) => voice.up(e.pointer, e.timeStamp),
        onPointerCancel: (e) => voice.cancelPointer(e.pointer),
        child: Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: busy ? muted : teal,
            boxShadow: mini
                ? null
                : const [
                    BoxShadow(
                      color: Color(0x27024038),
                      blurRadius: 22,
                      offset: Offset(0, 9),
                    ),
                  ],
          ),
          child: Icon(
            Icons.mic_none_rounded,
            color: Colors.white,
            size: mini ? 27 : 47,
          ),
        ),
      ),
    );
    if (mini) return button;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: const BoxDecoration(
        color: Color(0x0f076b58),
        shape: BoxShape.circle,
      ),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: const BoxDecoration(
          color: Color(0x18076b58),
          shape: BoxShape.circle,
        ),
        child: button,
      ),
    );
  }

  Widget _side(IconData icon, String label, VoidCallback tap) => Material(
    elevation: 2,
    shadowColor: const Color(0x55034335),
    color: Colors.white,
    shape: const CircleBorder(side: BorderSide(color: edge)),
    child: IconButton(
      onPressed: busy ? null : tap,
      tooltip: label,
      icon: Icon(icon, color: ink),
    ),
  );
  Widget _start() {
    final recent = db.library.ordered.take(4).toList();
    final h = MediaQuery.sizeOf(context).height;
    final pad = ((h - 600) * .08).clamp(10.0, 38.0);
    final backed = db.option('backup');
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(0, -.35),
          radius: .71,
          colors: [Color(0xffe3f3ec), paper],
        ),
      ),
      child: ListView(
        padding: inset,
        children: [
          const SizedBox(height: 10),
          Row(
            children: [
              sprout(),
              gap,
              const Text(
                '小忆',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 23),
              ),
              const Spacer(),
              IconButton(
                onPressed: () => go(1, focus: true),
                tooltip: '搜索',
                icon: const Icon(Icons.search_rounded, size: 27),
              ),
            ],
          ),
          SizedBox(height: pad),
          const Center(
            child: Text(
              '想记点什么？',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 26),
            ),
          ),
          SizedBox(height: pad + 5),
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  _side(Icons.photo_camera_outlined, '拍照', capture),
                  _mic(),
                  _side(Icons.keyboard_alt_outlined, '打字', type),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          const Text(
            '按住说一句    ·    轻点连续聊',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: teal,
              fontWeight: FontWeight.w600,
              fontSize: 15,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            '${cloud.enabled && !local ? '联网 AI' : '本机记忆'}  ·  语音播报已${voice.audible ? '开启' : '关闭'}',
            style: small,
            textAlign: TextAlign.center,
          ),
          SizedBox(height: pad + 5),
          Row(
            children: [
              const Text(
                '最近记忆',
                style: TextStyle(fontWeight: FontWeight.w700, fontSize: 20),
              ),
              const Spacer(),
              TextButton(onPressed: () => go(1), child: const Text('全部  〉')),
            ],
          ),
          if (recent.isNotEmpty)
            _cards(recent)
          else
            panel(
              InkWell(
                onTap: type,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 25,
                  ),
                  child: Row(
                    children: [
                      const CircleAvatar(
                        backgroundColor: tint,
                        child: Icon(Icons.add_rounded, color: teal),
                      ),
                      gap,
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '记下第一件事',
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            SizedBox(height: 5),
                            Text('试试说「钥匙放在玄关抽屉里」', style: small),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (recent.isNotEmpty)
            TextButton(
              onPressed: () => go(2),
              child: Text(
                backed.isEmpty ? '尚未备份  ·  去设置' : '上次备份  $backed',
                style: small,
              ),
            ),
          space,
        ],
      ),
    );
  }

  Widget _cards(List<Memory> rows, {void Function(Memory)? onSelect}) => panel(
    Column(
      children: [
        for (final m in rows) ...[
          if (m != rows.first) const Divider(height: 1, indent: 74),
          _row(m, onSelect ?? details),
        ],
      ],
    ),
  );
  Widget _row(Memory m, void Function(Memory) tap) {
    final location = db.library.summary(m);
    final desc = m.item
        ? location == '待补位置' || m.borrower.isNotEmpty
              ? location
              : '最新位置 · $location'
        : m.cents != null
        ? '${m.amount} · ${stamp(m.occurred, time: false)}'
        : m.name == location
        ? '${stamp(m.occurred, time: false)} · 生活记忆'
        : location;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 13, vertical: 5),
      leading: ClipRRect(
        borderRadius: BorderRadius.circular(13),
        child: SizedBox.square(
          dimension: 49,
          child: m.photos.isEmpty
              ? ColoredBox(
                  color: m.item ? tint : const Color(0xffffefdf),
                  child: Icon(
                    m.item
                        ? Icons.inventory_2_outlined
                        : Icons.auto_stories_outlined,
                    color: m.item ? teal : const Color(0xffab622a),
                  ),
                )
              : _photo(db.file(m.photos.first).path),
        ),
      ),
      title: Text(
        m.name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
      ),
      subtitle: Text(
        '${m.pending ? '尚未整理 · ' : ''}${desc.isEmpty ? '查看详情' : desc}',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            stamp(m.item ? m.updated : m.occurred, time: false).substring(5),
            style: small,
          ),
          Icon(
            m.private
                ? Icons.lock_outline_rounded
                : Icons.chevron_right_rounded,
            color: muted,
            size: 18,
          ),
        ],
      ),
      onTap: () => tap(m),
    );
  }

  Widget _timeline() {
    final rows = db.library.search(search.text, date: date);
    return Padding(
      padding: inset,
      child: Column(
        children: [
          const SizedBox(height: 10),
          Row(
            children: [
              const Text(
                '记忆',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
              ),
              const Spacer(),
              IconButton(
                onPressed: () => edit(),
                icon: const Icon(Icons.add_rounded),
                tooltip: '手动记录',
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            controller: search,
            focusNode: searchBox,
            onChanged: (_) => redraw(),
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              hintText: '搜物品、地点、人物或原话',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: search.text.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () {
                        search.clear();
                        redraw();
                      },
                    ),
            ),
          ),
          Row(
            children: [
              TextButton.icon(
                onPressed: () async {
                  final value = await _datePicker(
                    context,
                    date ?? DateTime.now(),
                  );
                  if (value != null && mounted) setState(() => date = value);
                },
                icon: const Icon(Icons.today_outlined),
                label: Text(date == null ? '按日期' : stamp(date!, time: false)),
              ),
              if (date != null)
                IconButton(
                  tooltip: '清除日期',
                  onPressed: () => setState(() => date = null),
                  icon: const Icon(Icons.close, size: 18),
                ),
              const Spacer(),
              if (search.text.trim().isNotEmpty)
                TextButton(
                  onPressed: busy
                      ? null
                      : () => submit(search.text, query: true),
                  child: const Text('问小忆'),
                ),
            ],
          ),
          Expanded(
            child: rows.isEmpty
                ? Center(
                    child: Text(
                      db.library.entries.isEmpty &&
                              search.text.isEmpty &&
                              date == null
                          ? '还没有记忆，点右上角添加'
                          : '没有找到，换个关键词试试',
                      style: small,
                    ),
                  )
                : ListView.builder(
                    key: ValueKey((search.text, date)),
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    itemCount: rows.length,
                    itemBuilder: (_, i) {
                      String day(Memory m) => stamp(m.updated, time: false);
                      final m = rows[i];
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (search.text.isEmpty &&
                              (i == 0 || day(rows[i - 1]) != day(m)))
                            Padding(
                              padding: const EdgeInsets.fromLTRB(4, 7, 0, 9),
                              child: Text(day(m), style: small),
                            ),
                          panel(_row(m, details)),
                          const SizedBox(height: 8),
                        ],
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _bubble(String text, bool user) => Align(
    alignment: user ? Alignment.centerRight : Alignment.centerLeft,
    child: Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width * .74,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
      decoration: BoxDecoration(
        color: user ? tint : Colors.white,
        border: user ? null : Border.all(color: edge),
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(user ? 20 : 5),
          topRight: const Radius.circular(20),
          bottomLeft: const Radius.circular(20),
          bottomRight: Radius.circular(user ? 5 : 20),
        ),
      ),
      child: SelectableText(
        text,
        style: const TextStyle(fontSize: 16, height: 1.55, color: ink),
      ),
    ),
  );
  Widget _messages({bool compact = false}) {
    return ListView.builder(
      reverse: true,
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 12),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: turns.length + (busy ? 1 : 0),
      itemBuilder: (_, i) {
        if (busy && i == 0) return _bubble('正在整理…', false);
        final turn = turns[turns.length - 1 - i + (busy ? 1 : 0)];
        final r = turn.reply;
        final results = r.ids.map(db.library.get).whereType<Memory>().toList();
        final latest = turn == turns.last && turn.revision == db.revision;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (turn.input.isNotEmpty) _bubble(turn.input, true),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 13),
                  child: sprout(26),
                ),
                const SizedBox(width: 6),
                Flexible(child: _bubble(r.text, false)),
              ],
            ),
            if (!compact && results.isNotEmpty) ...[
              const SizedBox(height: 5),
              _cards(
                results,
                onSelect: r.choose && latest
                    ? (m) => submit(
                        turn.input,
                        chosen: m.id,
                        private: turn.local,
                        query: turn.query,
                      )
                    : null,
              ),
            ],
            if (!compact && latest && r.clarify)
              Wrap(
                spacing: 10,
                children: [
                  FilledButton.tonal(
                    onPressed: busy
                        ? null
                        : () => submit(
                            turn.input,
                            private: turn.local,
                            saveNote: true,
                          ),
                    child: const Text('记下'),
                  ),
                  FilledButton(
                    onPressed: busy
                        ? null
                        : () => submit(
                            turn.input,
                            private: turn.local,
                            query: true,
                          ),
                    child: const Text('问一下'),
                  ),
                ],
              ),
            if (!compact && latest && r.changed && db.canUndo)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: busy ? null : undoAction(),
                  icon: const Icon(Icons.undo, size: 18),
                  label: const Text('撤销这次记录'),
                ),
              ),
            if (!compact && latest && r.failed && !r.changed)
              TextButton(
                onPressed: () {
                  input.text = turn.input;
                  type();
                },
                child: const Text('重新编辑'),
              ),
            const SizedBox(height: 10),
          ],
        );
      },
    );
  }

  Widget _chat() => Column(
    children: [
      Row(
        children: [
          BackButton(onPressed: () => go(0)),
          sprout(27),
          gap,
          const Text(
            '小忆',
            style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
          ),
          const Spacer(),
          TextButton.icon(
            onPressed: busy ? null : () => setState(() => local = !local),
            icon: Icon(
              local ? Icons.lock_outline : Icons.lock_open_outlined,
              size: 17,
            ),
            label: Text(
              local
                  ? '仅本机'
                  : cloud.enabled
                  ? '联网 AI'
                  : '本机处理',
            ),
          ),
        ],
      ),
      Expanded(
        child: turns.isEmpty && !busy
            ? const Center(child: Text('说说想记住的事，或问我放在哪儿了', style: small))
            : _messages(),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(8, 5, 13, 13),
        child: Row(
          children: [
            IconButton(
              tooltip: '拍照',
              onPressed: busy ? null : capture,
              icon: const Icon(Icons.photo_camera_outlined),
            ),
            Expanded(
              child: TextField(
                controller: input,
                focusNode: keyboard,
                onChanged: (_) => redraw(),
                minLines: 1,
                maxLines: 4,
                decoration: const InputDecoration(
                  hintText: '记一件事，或问小忆',
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 14,
                  ),
                ),
                textInputAction: TextInputAction.send,
                onSubmitted: (s) {
                  if (!busy) submit(s);
                },
              ),
            ),
            gap,
            if (input.text.trim().isEmpty)
              _mic(mini: true)
            else
              IconButton.filled(
                tooltip: '发送',
                onPressed: busy ? null : () => submit(input.text),
                icon: const Icon(Icons.arrow_upward),
              ),
          ],
        ),
      ),
    ],
  );
  Widget _speaker() {
    final title = switch (voice.phase) {
      Phase.listening => '正在听',
      Phase.thinking => '正在整理',
      Phase.reading => '正在回答',
      Phase.paused => '已暂停',
      _ => '准备麦克风…',
    };
    return SafeArea(
      top: false,
      child: Column(
        children: [
          Row(
            children: [
              BackButton(onPressed: voice.end),
              const Spacer(),
              Text(
                voice.continuous ? '连续对话' : '说一句',
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 19,
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: '切换语音播报',
                icon: Icon(
                  voice.audible
                      ? Icons.volume_up_outlined
                      : Icons.volume_off_outlined,
                  color: teal,
                ),
                onPressed: () async {
                  if (voice.phase == Phase.reading) {
                    await device.invokeMethod<void>('cancel');
                  }
                  await db.setOption('speak', voice.audible ? '0' : '1');
                },
              ),
            ],
          ),
          Flexible(
            flex: 3,
            child: SingleChildScrollView(
              child: Column(
                children: [
                  space,
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(
                      25,
                      (i) => Container(
                        height: voice.paused
                            ? 5
                            : 5 +
                                  (math.sin(i * 1.2).abs() *
                                      (1 - (i - 12).abs() / 13) *
                                      55),
                        width: 4,
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        decoration: BoxDecoration(
                          color: voice.dragCancel ? Colors.red : teal,
                          borderRadius: BorderRadius.circular(5),
                        ),
                      ),
                    ),
                  ),
                  space,
                  Text(
                    voice.dragCancel ? '松手取消' : title,
                    style: const TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.w700,
                      color: teal,
                    ),
                  ),
                  if (voice.holding) const Text('松开发送，向上滑动取消', style: small),
                  if (voice.draft.isNotEmpty && voice.phase != Phase.reading)
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(voice.draft),
                    ),
                ],
              ),
            ),
          ),
          Expanded(flex: 5, child: _messages(compact: true)),
          if (!voice.holding)
            Padding(
              padding: const EdgeInsets.all(15),
              child: Row(
                children: [
                  if (voice.continuous)
                    Expanded(
                      child: FilledButton.tonal(
                        onPressed: voice.paused
                            ? voice.resume
                            : () => voice.end(pause: true),
                        child: Text(voice.paused ? '继续' : '暂停'),
                      ),
                    )
                  else
                    Expanded(
                      child: FilledButton(
                        onPressed: voice.phase == Phase.listening
                            ? voice.finish
                            : null,
                        child: const Text('完成'),
                      ),
                    ),
                  gap,
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xffffeddd),
                        foregroundColor: const Color(0xffaa450c),
                      ),
                      onPressed: voice.end,
                      child: Text(voice.continuous ? '结束对话' : '取消'),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
