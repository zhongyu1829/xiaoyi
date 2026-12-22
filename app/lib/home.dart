part of 'main.dart';

typedef _Turn = ({
  String input,
  ChatInput kind,
  String? photo,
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
  late var assistant = _newAssistant();
  Assistant _newAssistant() => Assistant(
    db,
    cloud,
    comparePhotos: (path, names) async =>
        await device.invokeMapMethod<String, double>('matchPhotos', {
          'path': path,
          'photos': names,
        }) ??
        const {},
    requestPreview: _requestPreview,
  );
  Future<List<int>?> _requestPreview(String path, bool finding) async {
    if (!mounted || !foreground || local) return null;
    final owner = assistant;
    final ok = await confirm(
      context,
      finding ? '用联网 AI 识别物品名？' : '识别这张照片？',
      finding
          ? '只发送本次第一张照片的缩略图给通义千问，可能产生费用。历史照片和位置留在手机里。'
          : '只发送第一张照片的缩略图给通义千问，可能产生费用。',
      '发送识别',
      cancel: finding ? '只查本机' : '取消',
    );
    if (!ok || !mounted || !foreground || owner != assistant || local) {
      return null;
    }
    return device.invokeMethod<Uint8List>('previewImage', path);
  }

  bool _inCamera = false;
  late final voice = VoiceSession(
    db,
    (s, valid) => submit(s, valid: valid, kind: ChatInput.voice),
    notice,
  );
  final input = TextEditingController(), search = TextEditingController();
  final keyboard = FocusNode(), searchBox = FocusNode();
  final turns = <_Turn>[];
  String _session = newId();
  final _past = <ChatEntry>[];
  String? _historySearch;
  int _historySource = 0;
  Timer? _historyExpiry;

  Future<void> openHistory({String search = ''}) async {
    voice.end();
    FocusScope.of(context).unfocus();
    final saved = await Navigator.of(context).push<_SavedChat>(
      MaterialPageRoute(builder: (_) => _HistoryPage(this, search)),
    );
    if (!mounted) return;
    if (saved != null) {
      setState(() {
        _resetChat();
        _historySource = page;
        _historySearch = saved.search;
        page = 0;
        chat = true;
        _session = saved.messages.last.session;
        _past.addAll(saved.messages);
        _expireHistory();
        assistant.resumeHistory(_past);
      });
    }
    _handleEntries();
  }

  void _expireHistory() {
    _historyExpiry?.cancel();
    final now = db.conversations.clock();
    _past.removeWhere((e) => !e.expires.isAfter(now));
    if (_past.isEmpty) return;
    final next = _past
        .map((e) => e.expires)
        .reduce((a, b) => a.isBefore(b) ? a : b);
    _historyExpiry = Timer(
      next.difference(now) + const Duration(milliseconds: 10),
      () {
        if (!mounted) return;
        setState(() {
          _expireHistory();
          if (turns.isEmpty &&
              !busy &&
              (assistant.draft == null || _past.isEmpty)) {
            assistant.close();
            assistant = _newAssistant()..resumeHistory(_past);
          }
        });
        unawaited(db.pruneConversations());
      },
    );
  }

  void _leaveChat() {
    final search = _historySearch;
    go(search == null ? 0 : _historySource);
    if (search != null) openHistory(search: search);
  }

  Future<void> _deleteChat() async {
    if (busy || _historySearch == null) return;
    final id = _session;
    final yes = await confirm(
      context,
      '删除这段对话？',
      '删除后无法恢复。已保存的记忆、照片和位置变化都会保留。',
      '删除',
    );
    if (!yes || !mounted || id != _session) return;
    setState(() => busy = true);
    try {
      await db.conversations.deleteSession(id);
      if (mounted && id == _session) _leaveChat();
    } catch (_) {
      if (!mounted || id != _session) return;
      setState(() => busy = false);
      notice('未能删除对话，请重试');
    }
  }

  void _append(_Turn turn) {
    turns.add(turn);
    if (turn.local || db.flag('privacy') || assistant.draft?.local == true) {
      return;
    }
    final reply = turn.reply;
    if (reply.sensitive) return;
    final rows = reply.ids.map(db.library.get).whereType<Memory>().toList();
    if (rows.any(
      (m) =>
          m.private || db.library.ancestors(m).any((parent) => parent.private),
    )) {
      return;
    }
    // Result cards are live. Preserve what was shown, not future item moves.
    final lines = [
      reply.text,
      if (reply.choose)
        for (int i = 0; i < rows.length; i++)
          '${i + 1}. ${rows[i].name} · ${db.library.summary(rows[i])}',
    ];
    final files = <String>[];
    if (rows.length == 1) {
      final row = rows.single;
      files.addAll(row.photos);
      final best = reply.photoMatches?[row.id];
      if (best != null && files.remove(best)) files.insert(0, best);
    }
    // Do not hold up microphone handoff or undo a completed memory if saving
    // the optional transcript fails. No raw audio or temporary path is stored.
    unawaited(
      db.conversations
          .add(
            session: _session,
            kind: turn.kind,
            question: turn.input,
            answer: lines.join('\n'),
            photos: files,
            context: assistant.contextFor(reply),
          )
          .catchError((Object _) {
            if (mounted) notice('这轮对话未能存入历史，请检查手机存储空间');
          }),
    );
  }

  _Turn? _shown;
  bool get showingResults =>
      _shown != null &&
      turns.isNotEmpty &&
      _shown == turns.last &&
      _shown!.revision == db.revision &&
      !busy;
  void collapseResults() => setState(() => _shown = null);

  void _chooseResult(_Turn turn, Memory row) {
    if (busy ||
        turns.isEmpty ||
        turn != turns.last ||
        turn.revision != db.revision) {
      return;
    }
    final pause = voice.active && voice.continuous;
    if (pause && !voice.paused) voice.end(pause: true);
    submit(
      '第${turn.reply.ids.indexOf(row.id) + 1}个',
      chosen: row.id,
      private: turn.local,
      query: turn.query,
      valid: pause ? () => voice.paused : null,
    );
  }

  int page = 0;
  DateTime? date;
  bool chat = false, busy = false;
  late bool local = db.flag('privacy');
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
        case 'pcm':
          final data = call.arguments as Map;
          voice.audio(
            data['stream'] as int,
            data['bytes'] as Uint8List,
            speech: data['speech'] == true,
          );
        case 'vadOffline':
          voice.detectorUnavailable(call.arguments as int);
        case 'level':
          voice.updateLevel((call.arguments as num).toDouble());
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
    _historyExpiry?.cancel();
    voice.removeListener(redraw);
    voice.dispose();
    assistant.close();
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
      if (!_inCamera && chat && ModalRoute.of(context)?.isCurrent == true) {
        setState(_resetChat);
      }
    }
    if (foreground) {
      unawaited(db.pruneConversations());
      _handleEntries();
    }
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
      go(0);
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
          voice.localOnly = local;
          voice.single();
      }
      _handleEntries();
    });
    redraw();
  }

  void _resetChat() {
    assistant.close();
    assistant = _newAssistant();
    turns.clear();
    _historySearch = null;
    _historyExpiry?.cancel();
    _past.clear();
    _session = newId();
    _shown = null;
    input.clear();
    busy = false;
    chat = false;
    local = db.flag('privacy');
    voice.localOnly = local;
  }

  void go(int index, {bool focus = false}) {
    voice.end();
    FocusScope.of(context).unfocus();
    setState(() {
      page = index;
      _resetChat();
      if (focus) {
        search.clear();
        date = null;
      }
    });
    if (focus) searchBox.requestFocus();
  }

  void type() {
    voice.end();
    setState(() {
      page = 0;
      chat = true;
    });
    keyboard.requestFocus();
  }

  Future<void> capture({ImageSource source = ImageSource.camera}) async {
    if (busy || _inCamera) return;
    voice.end();
    keyboard.unfocus();
    _inCamera = true;
    final owner = assistant;
    String? file;
    try {
      file = await _pick(source);
    } catch (_) {
      if (!mounted) return;
      if (source == ImageSource.camera) {
        _inCamera = false;
        if (await confirm(context, '无法打开相机', '可以从手机相册选择一张照片。', '选择照片') &&
            mounted) {
          await capture(source: ImageSource.gallery);
        }
      } else {
        notice('未能读取图片，请重新选择');
      }
      return;
    } finally {
      _inCamera = false;
    }
    if (file == null) return;
    if (!mounted || owner != assistant) {
      (ItemDraft()..photos.add(file)).discard();
      return;
    }
    addPhoto(file);
  }

  void addPhoto(String file) {
    final reply = assistant.attach(
      file,
      localOnly: local,
      append: chat && turns.isNotEmpty && turns.last.reply.changed,
    );
    setState(() {
      page = 0;
      chat = true;
      _append((
        input: '',
        kind: ChatInput.photo,
        photo: file,
        reply: reply,
        revision: db.revision,
        local: local,
        query: false,
      ));
    });
    unawaited(voice.prompt(reply.text));
  }

  Future<void> edit({
    Memory? row,
    String? raw,
    List<String> incoming = const [],
    int errors = 0,
    bool move = false,
    bool loan = false,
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
          loan: loan,
        ),
      ),
    );
    if (!mounted) return;
    if (id != null) {
      if (row == null) {
        _resetChat();
        final saved = db.library.get(id)!;
        local = saved.private;
        final reply = assistant.afterEditor(saved);
        setState(() {
          page = 0;
          chat = true;
          _append((
            input: raw ?? '',
            kind: incoming.isNotEmpty ? ChatInput.photo : ChatInput.text,
            photo: null,
            reply: reply,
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
    if (chat && assistant.draft == null) assistant.focus = m.id;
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
    ChatInput kind = ChatInput.text,
    String? correctedName,
    bool? private,
    bool query = false,
    bool saveNote = false,
    bool Function()? valid,
  }) async {
    final content = text.trim();
    if (content.isEmpty || busy) return const Reply('请稍候');
    final owner = assistant;
    bool current() => mounted && owner == assistant && (valid?.call() ?? true);
    final pending = owner.draft;
    final only =
        db.flag('privacy') ||
        local ||
        private == true ||
        pending?.local == true;
    if (valid == null) {
      voice.end();
      keyboard.unfocus();
      input.clear();
    }
    setState(() {
      page = 0;
      chat = true;
      busy = true;
      _shown = null;
    });
    final record = assistant.current;
    Reply reply;
    try {
      if (correctedName != null) {
        reply = await owner.correctName(correctedName, localOnly: only);
      } else if (pending == null &&
          record != null &&
          record.photos.isNotEmpty &&
          photoIntent(content) == PhotoIntent.identify) {
        final ids = [record.id];
        if (record.private || only) {
          reply = Reply('这张照片仅在本机保存，未发送识别。', ids: ids);
        } else if (!cloud.enabled) {
          reply = Reply('识图需先配置联网 AI。也可以告诉我物品叫什么。', ids: ids);
        } else {
          final preview = await _requestPreview(
            db.file(record.photos.first).path,
            false,
          );
          if (preview == null || !current()) {
            reply = const Reply('已取消识别');
          } else {
            final label = await cloud.identify(preview, localOnly: only);
            reply = Reply('看起来像$label', ids: ids);
          }
        }
      } else {
        reply = await owner.turn(
          content,
          spokenInput: kind == ChatInput.voice,
          localOnly: only,
          queryOnly: query,
          saveNote: saveNote,
          chosen: chosen,
          stillValid: current,
        );
      }
    } catch (e) {
      reply = Reply(failure(e), failed: true);
    }
    if (mounted && owner == assistant) {
      setState(() {
        busy = false;
        if (current()) {
          voice.localOnly =
              local ||
              assistant.current?.private == true ||
              assistant.draft?.local == true;
          _append((
            input: content,
            kind: kind,
            photo: null,
            reply: reply,
            revision: db.revision,
            local: only,
            query: query,
          ));
          if (reply.itemResult &&
              reply.ids.isNotEmpty &&
              (valid != null ||
                  reply.choose ||
                  reply.photoMatches != null ||
                  reply.ids.any(
                    (id) => db.library.get(id)?.photos.isNotEmpty == true,
                  ))) {
            _shown = turns.last;
          }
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
          if (showingResults) {
            collapseResults();
          } else {
            _leaveChat();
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
      voice.localOnly =
          local ||
          assistant.current?.private == true ||
          assistant.draft?.local == true;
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
              TextButton.icon(
                onPressed: openHistory,
                icon: const Icon(Icons.history_rounded, size: 22),
                label: const Text('对话记录'),
              ),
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
            '${local ? '仅本机' : '${db.mode.label}模式'}  ·  ${voice.xunfei.enabled
                ? voice.xunfei.status
                : db.forceOffline
                ? '内置听写'
                : db.flag('system')
                ? '系统听写'
                : '本机听写'}  ·  播报已${voice.audible ? '开启' : '关闭'}',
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

  Widget _cards(
    List<Memory> rows, {
    void Function(Memory)? onSelect,
    Map<String, String>? photoMatches,
  }) => panel(
    Column(
      children: [
        for (final m in rows) ...[
          if (m != rows.first) const Divider(height: 1, indent: 74),
          _row(
            m,
            onSelect ?? details,
            matchedPhoto: photoMatches?[m.id],
            number: photoMatches != null && onSelect != null
                ? rows.indexOf(m) + 1
                : null,
          ),
        ],
      ],
    ),
  );
  Widget _row(
    Memory m,
    void Function(Memory) tap, {
    String? matchedPhoto,
    int? number,
  }) {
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
          dimension: matchedPhoto == null ? 49 : 56,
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
              : _photo(
                  db
                      .file(
                        m.photos.contains(matchedPhoto)
                            ? matchedPhoto!
                            : m.photos.first,
                      )
                      .path,
                ),
        ),
      ),
      title: Text(
        number == null ? m.name : '$number. ${m.name}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
      ),
      subtitle: matchedPhoto != null
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(desc, maxLines: 3, overflow: TextOverflow.ellipsis),
                Text(
                  '记录于 ${stamp(m.history.lastOrNull?.at ?? m.updated)}',
                  style: small,
                ),
              ],
            )
          : Text(
              '${m.pending ? '尚未整理 · ' : ''}${desc.isEmpty ? '查看详情' : desc}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
      trailing: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (matchedPhoto == null)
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
              TextButton.icon(
                onPressed: () => _openLedger(this),
                icon: const Icon(
                  Icons.account_balance_wallet_outlined,
                  size: 20,
                ),
                label: const Text('借还账本'),
              ),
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
    if (showingResults && compact == voice.active) {
      return _ResultSheet(
        key: ObjectKey(_shown!.reply),
        home: this,
        turn: _shown!,
      );
    }
    final stored = <String>{
      if (_past.isNotEmpty)
        for (final m in db.library.entries.values)
          if (m.photos.isNotEmpty &&
              !m.private &&
              !db.library.ancestors(m).any((p) => p.private))
            ...m.photos,
    };
    return ListView.builder(
      reverse: true,
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 12),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      itemCount: _past.length + turns.length + (busy ? 1 : 0),
      itemBuilder: (_, i) {
        if (busy && i == 0) return _bubble('正在整理…', false);
        final index = turns.length - 1 - i + (busy ? 1 : 0);
        if (index < 0) return _exchange(_past[_past.length + index], stored);
        final turn = turns[index];
        final r = turn.reply;
        final results = r.ids.map(db.library.get).whereType<Memory>().toList();
        final latest = turn == turns.last && turn.revision == db.revision;
        final showPhoto =
            turn.photo != null &&
            assistant.draft?.photos.contains(turn.photo) == true;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (turn.kind == ChatInput.voice)
              const Align(
                alignment: Alignment.centerRight,
                child: Text('语音转写', style: small),
              ),
            if (turn.input.isNotEmpty) _bubble(turn.input, true),
            if (showPhoto && !compact)
              Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(18),
                    child: SizedBox(
                      width: MediaQuery.sizeOf(context).width * .58,
                      height: MediaQuery.sizeOf(context).height * .25,
                      child: _photo(turn.photo!),
                    ),
                  ),
                ),
              ),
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
            if ((!compact || latest && r.itemResult) && results.isNotEmpty) ...[
              const SizedBox(height: 5),
              _cards(
                results,
                photoMatches: r.photoMatches,
                onSelect: r.choose && latest
                    ? (m) => r.itemResult
                          ? _chooseResult(turn, m)
                          : submit(
                              turn.input,
                              chosen: m.id,
                              private: turn.local,
                              query: turn.query,
                            )
                    : null,
              ),
              if (latest && r.itemResult)
                TextButton.icon(
                  onPressed: busy ? null : () => setState(() => _shown = turn),
                  icon: const Icon(Icons.open_in_full_rounded, size: 16),
                  label: const Text('展开结果'),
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
            if (latest && r.confirmAction)
              Wrap(
                spacing: 10,
                children: [
                  FilledButton.tonal(
                    onPressed: busy ? null : () => _applyAction('确认', turn),
                    child: const Text('确认'),
                  ),
                  TextButton(
                    onPressed: busy ? null : () => _applyAction('取消', turn),
                    child: const Text('取消'),
                  ),
                ],
              ),
            if (latest && !r.choose && (r.proposedName != null || r.renamed))
              Wrap(
                children: [
                  if (r.proposedName != null)
                    TextButton.icon(
                      onPressed: busy ? null : () => _applyAction('确认改名', turn),
                      icon: const Icon(Icons.check_rounded, size: 17),
                      label: const Text('确认改名'),
                    ),
                  TextButton.icon(
                    onPressed: busy ? null : () => _fixName(turn),
                    icon: const Icon(Icons.edit_outlined, size: 17),
                    label: const Text('纠正名称'),
                  ),
                  if (r.proposedName != null)
                    TextButton(
                      onPressed: busy ? null : () => _applyAction('取消', turn),
                      child: const Text('取消'),
                    )
                  else
                    TextButton.icon(
                      onPressed: busy ? null : () => _applyAction('撤销改名', turn),
                      icon: const Icon(Icons.undo, size: 17),
                      label: const Text('撤销改名'),
                    ),
                ],
              )
            else if (!compact && latest && r.changed && db.canUndo)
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

  Widget _draftCard(ItemDraft draft, {bool compact = false}) {
    final photo = draft.photos.firstOrNull;
    if (draft.search != null && photo != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
        child: panel(
          Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox.square(dimension: 40, child: _photo(photo)),
              ),
              const SizedBox(width: 9),
              const Expanded(child: Text('拍照找物\n照片未保存', style: small)),
              if (!compact)
                TextButton(
                  onPressed: busy ? null : () => submit('改为记录'),
                  child: const Text('改为记录'),
                ),
              TextButton(
                onPressed: busy ? null : () => submit('结束找物'),
                child: const Text('结束找物'),
              ),
            ],
          ),
          padding: const EdgeInsets.fromLTRB(12, 6, 3, 6),
        ),
      );
    }
    final place = draft.place.isNotEmpty
        ? draft.place
        : draft.base != null
        ? db.library.location(draft.base!)
        : '待补位置';
    final mini = compact || MediaQuery.viewInsetsOf(context).bottom > 0;
    final size = mini ? 48.0 : 83.0;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 6),
      child: panel(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: SizedBox.square(
                    dimension: size,
                    child: photo == null
                        ? const ColoredBox(
                            color: tint,
                            child: Icon(
                              Icons.inventory_2_outlined,
                              color: teal,
                            ),
                          )
                        : GestureDetector(
                            onTap: () {
                              voice.end();
                              showDialog<void>(
                                context: context,
                                builder: (_) => Dialog.fullscreen(
                                  backgroundColor: Colors.black,
                                  child: SafeArea(
                                    child: Stack(
                                      children: [
                                        Center(
                                          child: InteractiveViewer(
                                            maxScale: 5,
                                            child: _photo(photo, full: true),
                                          ),
                                        ),
                                        const CloseButton(color: Colors.white),
                                      ],
                                    ),
                                  ),
                                ),
                              );
                            },
                            child: _photo(photo),
                          ),
                  ),
                ),
                gap,
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '${draft.local ? '仅本机 · ' : ''}待保存${draft.needsPhoto
                            ? ' · 可补拍'
                            : draft.photos.length > 1
                            ? ' · ${draft.photos.length} 张照片'
                            : ''}',
                        style: const TextStyle(fontSize: 12, color: teal),
                      ),
                      Text(
                        draft.name.isEmpty ? '待补名称' : draft.name,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 16,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      Text(
                        place,
                        style: small,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                if (!compact)
                  FilledButton(
                    onPressed: busy ? null : () => submit('保存'),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      minimumSize: const Size(66, 42),
                    ),
                    child: const Text('记下'),
                  ),
              ],
            ),
            if (!mini && draft.notes.isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(top: 7),
                  child: Text(
                    draft.notes,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: small,
                  ),
                ),
              ),
            if (!mini)
              Row(
                children: [
                  if (photo == null)
                    Expanded(
                      child: Text(
                        draft.needsPhoto ? '临时照片已清理' : '尚未存入记忆',
                        style: small,
                      ),
                    )
                  else ...[
                    TextButton.icon(
                      onPressed: busy ? null : () => submit('这个东西上次放哪了？'),
                      icon: const Icon(Icons.image_search_rounded, size: 19),
                      label: Text(draft.photos.length > 1 ? '首图找物' : '找位置'),
                    ),
                    const Spacer(),
                  ],
                  TextButton(
                    onPressed: busy ? null : () => editDraft(draft),
                    child: const Text('修改'),
                  ),
                  if (photo != null &&
                      !draft.local &&
                      cloud.enabled &&
                      !cloud.paused)
                    TextButton(
                      onPressed: busy ? null : () => submit('这是什么？'),
                      child: const Text('识图'),
                    ),
                  TextButton(
                    onPressed: busy ? null : () => submit('放弃'),
                    child: const Text('放弃'),
                  ),
                ],
              ),
          ],
        ),
        padding: EdgeInsets.fromLTRB(12, 11, 12, mini ? 11 : 0),
      ),
    );
  }

  void _applyAction(String text, _Turn turn, {String? correctedName}) {
    if (turns.isEmpty ||
        turns.last != turn ||
        db.revision != turn.revision ||
        busy) {
      return;
    }
    if (!turn.reply.confirmAction &&
        turn.reply.ids.isNotEmpty &&
        assistant.focus != turn.reply.ids.first) {
      notice('当前物品已改变，请重新选择');
      return;
    }
    final pause = voice.active && voice.continuous;
    if (pause && !voice.paused) voice.end(pause: true);
    submit(
      text,
      correctedName: correctedName,
      private: turn.local,
      valid: pause ? () => voice.paused : null,
    );
  }

  Future<void> _fixName(_Turn turn) async {
    voice.end(pause: voice.continuous);
    var value =
        turn.reply.proposedName ??
        assistant.draft?.name ??
        assistant.current?.name ??
        '';
    final corrected = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('纠正名称'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${turn.kind == ChatInput.voice ? '语音转写' : '原话'} · ${turn.input}',
              style: small,
            ),
            space,
            TextFormField(
              initialValue: value,
              autofocus: true,
              maxLength: 48,
              decoration: const InputDecoration(labelText: '物品名称'),
              onChanged: (text) => value = text,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, value.trim()),
            child: const Text('只改名称'),
          ),
        ],
      ),
    );
    if (!mounted || corrected == null) return;
    if (corrected.isEmpty) {
      notice('请填写物品名称');
      return;
    }
    _applyAction('名字改成$corrected', turn, correctedName: corrected);
  }

  Future<void> editDraft(ItemDraft draft) async {
    voice.end();
    var name = draft.name, place = draft.place, notes = draft.notes;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('修改草稿'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              initialValue: name,
              onChanged: (v) => name = v.trim(),
              decoration: const InputDecoration(labelText: '名称'),
            ),
            space,
            TextFormField(
              initialValue: place,
              onChanged: (v) => place = v.trim(),
              decoration: const InputDecoration(labelText: '位置'),
            ),
            space,
            TextFormField(
              initialValue: notes,
              onChanged: (v) => notes = v.trim(),
              maxLines: 3,
              decoration: const InputDecoration(labelText: '备注'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('完成'),
          ),
        ],
      ),
    );
    if (!mounted || accepted != true || draft != assistant.draft) return;
    if (name.isEmpty && draft.photos.isEmpty) {
      notice('文字草稿需要一个物品名称');
      return;
    }
    setState(() {
      draft.resetEdit();
      draft.name = name;
      draft.place = place;
      draft.notes = notes;
    });
  }

  Widget _chat() => Column(
    children: [
      Row(
        children: [
          BackButton(onPressed: _leaveChat),
          sprout(27),
          gap,
          Expanded(
            child: Text(
              _historySearch == null ? '小忆' : '继续对话',
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
            ),
          ),
          if (_historySearch != null)
            IconButton(
              tooltip: '删除这段对话',
              onPressed: busy ? null : _deleteChat,
              icon: const Icon(Icons.delete_outline_rounded),
            ),
          TextButton.icon(
            onPressed: busy || db.flag('privacy')
                ? null
                : () => setState(() {
                    local = !local;
                    if (assistant.draft?.base?.private != true) {
                      assistant.draft?.local = local;
                    }
                  }),
            icon: Icon(
              local ? Icons.lock_outline : Icons.lock_open_outlined,
              size: 17,
            ),
            label: Text(
              local
                  ? '仅本机'
                  : db.forceOffline
                  ? '离线模式'
                  : cloud.enabled
                  ? '${db.mode.label}模式'
                  : voice.xunfei.enabled
                  ? '讯飞优先'
                  : '本机处理',
            ),
          ),
        ],
      ),
      Expanded(
        child: turns.isEmpty && _past.isEmpty && !busy
            ? const Center(child: Text('说说想记住的事，或问我放在哪儿了', style: small))
            : _messages(),
      ),
      if (assistant.draft case final draft?) _draftCard(draft),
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
                onTap: () {
                  if (showingResults) collapseResults();
                },
                onChanged: (_) => redraw(),
                minLines: 1,
                maxLines: 4,
                decoration: InputDecoration(
                  hintText: assistant.draft == null
                      ? '记一件事，或问小忆'
                      : assistant.draft?.search != null
                      ? '说出物品名或选择记录'
                      : '补充名称、位置或备注',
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
      Phase.idle => '',
      Phase.listening => '正在听',
      Phase.thinking => '正在整理',
      Phase.reading => '正在回答',
      Phase.paused => '已暂停',
      Phase.permission => '正在检查录音权限…',
      Phase.preparing => '正在打开麦克风…',
    };
    return SafeArea(
      top: false,
      child: Column(
        children: [
          Row(
            children: [
              BackButton(onPressed: _leaveChat),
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
          if (showingResults)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    voice.paused
                        ? Icons.pause_circle_outline
                        : Icons.graphic_eq_rounded,
                    color: teal,
                  ),
                  gap,
                  Flexible(
                    child: Text(
                      voice.paused ? '已暂停 · 点继续接着聊' : title,
                      style: const TextStyle(
                        fontSize: 17,
                        color: teal,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            )
          else
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * .30,
              ),
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    space,
                    SizedBox(
                      height: 56,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: List.generate(
                          25,
                          (i) => AnimatedContainer(
                            duration: const Duration(milliseconds: 108),
                            height:
                                5 +
                                math.sin(i * 1.2).abs() *
                                    (1 - (i - 12).abs() / 13) *
                                    (voice.phase == Phase.listening
                                        ? 9 + voice.level * 42
                                        : voice.phase == Phase.reading
                                        ? 23
                                        : 0),
                            width: 4,
                            margin: const EdgeInsets.symmetric(horizontal: 2),
                            decoration: BoxDecoration(
                              color: voice.dragCancel ? Colors.red : teal,
                              borderRadius: BorderRadius.circular(5),
                            ),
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
                    if (voice.phase == Phase.listening ||
                        voice.phase == Phase.thinking)
                      Text(voice.engine, style: small),
                    if (voice.paused) const Text('点继续接着聊，或改用打字', style: small),
                    if (voice.draft.isNotEmpty && voice.phase != Phase.reading)
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(voice.draft),
                      ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 12),
          Expanded(child: _messages(compact: true)),
          if (assistant.draft case final draft?)
            _draftCard(draft, compact: true),
          if (!voice.holding)
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                TextButton.icon(
                  onPressed: busy ? null : type,
                  icon: const Icon(Icons.keyboard_alt_outlined),
                  label: const Text('改用打字'),
                ),
                if (assistant.draft != null && assistant.draft?.search == null)
                  TextButton.icon(
                    onPressed: busy ? null : () => submit('保存'),
                    icon: const Icon(Icons.check_rounded),
                    label: const Text('记下'),
                  ),
              ],
            ),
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
                      onPressed: voice.continuous ? _leaveChat : voice.end,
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
