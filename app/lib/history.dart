part of 'main.dart';

typedef _SavedChat = ({List<ChatEntry> messages, String search});

String _chatQuestion(ChatEntry row) => row.question.isNotEmpty
    ? row.question
    : row.kind == ChatInput.photo
    ? '发了一张照片'
    : '分享了一条记忆';

extension _ArchivedTurns on HomeState {
  Widget _exchange(ChatEntry row, Set<String> stored) {
    final kind = switch (row.kind) {
      ChatInput.voice => '语音转写',
      ChatInput.photo => '照片',
      ChatInput.text => '文字',
    };
    final photos = [
      for (final file in row.photos)
        if (stored.contains(file)) db.file(file).path,
    ];
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 4),
          child: Text('${stamp(row.time)}  ·  $kind', style: small),
        ),
        _bubble(_chatQuestion(row), true),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(padding: const EdgeInsets.only(top: 13), child: sprout(26)),
            const SizedBox(width: 6),
            Flexible(child: _bubble(row.answer, false)),
          ],
        ),
        if (photos.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: panel(_strip(photos, contain: true)),
          ),
      ],
    );
  }
}

class _HistoryPage extends StatefulWidget {
  const _HistoryPage(this.home, this.search);
  final HomeState home;
  final String search;

  @override
  State<_HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<_HistoryPage>
    with WidgetsBindingObserver {
  ConversationStore get history => widget.home.db.conversations;
  final _search = TextEditingController();
  Timer? _expiry, _debounce;
  int _request = 0;
  List<ChatEntry>? _rows;
  bool _error = false, _deleting = false;

  @override
  void initState() {
    super.initState();
    _search.text = widget.search;
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _expiry?.cancel();
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    final id = ++_request;
    _expiry?.cancel();
    try {
      final rows = await history.sessions(search: _search.text);
      if (!mounted || id != _request) return;
      setState(() {
        _rows = rows;
        _error = false;
      });
      if (rows.isNotEmpty) {
        final next = rows
            .map((r) => r.expires)
            .reduce((a, b) => a.isBefore(b) ? a : b);
        final delay = next.difference(history.clock());
        _expiry = Timer(delay + const Duration(milliseconds: 10), () {
          unawaited(widget.home.db.pruneConversations());
          _load();
        });
      }
    } catch (_) {
      if (mounted && id == _request) setState(() => _error = true);
    }
  }

  Future<void> _remove() async {
    if (_deleting) return;
    final yes = await confirm(
      context,
      '清空所有对话记录？',
      '删除后无法恢复。已保存的记忆、照片和位置变化都会保留。',
      '全部清空',
    );
    if (!mounted || !yes) return;
    setState(() => _deleting = true);
    try {
      await history.clear();
      if (mounted) await _load();
    } catch (_) {
      if (mounted) message(context, '未能删除对话，请重试');
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  Future<void> _open(ChatEntry row) async {
    FocusScope.of(context).unfocus();
    if (_deleting) return;
    try {
      final messages = await history.messages(row.session);
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      if (messages.isEmpty) {
        message(context, '这段对话已过期');
        await _load();
        return;
      }
      Navigator.of(
        context,
      ).pop<_SavedChat>((messages: messages, search: _search.text));
    } catch (_) {
      if (mounted) message(context, '无法打开对话，请重试');
    }
  }

  void _filter(String text) {
    _debounce?.cancel();
    setState(() {});
    _debounce = Timer(const Duration(milliseconds: 180), _load);
  }

  String _day(DateTime time) {
    final today = DateUtils.dateOnly(history.clock());
    if (DateUtils.isSameDay(time, today)) return '今天';
    if (DateUtils.isSameDay(time, DateUtils.addDaysToDate(today, -1))) {
      return '昨天';
    }
    return stamp(time, time: false);
  }

  Widget _session(ChatEntry row) {
    final icon = switch (row.kind) {
      ChatInput.voice => Icons.mic_none_rounded,
      ChatInput.photo => Icons.photo_outlined,
      ChatInput.text => Icons.chat_bubble_outline_rounded,
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: panel(
        InkWell(
          onTap: () => _open(row),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 15),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 21,
                  backgroundColor: tint,
                  child: Icon(icon, color: teal, size: 22),
                ),
                gap,
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              _chatQuestion(row),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          gap,
                          Text(stamp(row.time).substring(12), style: small),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              row.answer,
                              style: small,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          gap,
                          Text('${row.count} 轮', style: small),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _content() {
    final rows = _rows;
    if (_error) {
      return Center(
        child: TextButton.icon(
          onPressed: _load,
          icon: const Icon(Icons.refresh),
          label: const Text('读取失败，点此重试'),
        ),
      );
    }
    if (rows == null) return const Center(child: CircularProgressIndicator());
    if (rows.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.history_rounded, color: muted, size: 42),
            space,
            Text(
              _search.text.trim().isEmpty ? '还没有对话记录' : '没有找到相关对话',
              style: heavy,
            ),
            if (_search.text.trim().isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(24, 9, 24, 0),
                child: Text(
                  '新对话会显示在这里。\n隐私模式和「仅本机」对话不留记录。',
                  textAlign: TextAlign.center,
                  style: small,
                ),
              ),
          ],
        ),
      );
    }
    return ListView.builder(
      key: ValueKey(_search.text.trim()),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.fromLTRB(18, 0, 18, 28),
      itemCount: rows.length,
      itemBuilder: (_, i) {
        final row = rows[i];
        final first =
            i == 0 || !DateUtils.isSameDay(row.time, rows[i - 1].time);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (first)
              Padding(
                padding: const EdgeInsets.fromLTRB(3, 13, 0, 8),
                child: Text(
                  _day(row.time),
                  style: const TextStyle(
                    color: muted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            _session(row),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final canDelete =
        !_error && (_rows?.isNotEmpty ?? false) && _search.text.trim().isEmpty;
    return Scaffold(
      appBar: AppBar(
        title: const Text('对话记录'),
        actions: [
          if (canDelete)
            TextButton(
              onPressed: _deleting ? null : _remove,
              child: const Text('清空'),
            ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 12),
              child: TextField(
                controller: _search,
                onChanged: _filter,
                decoration: InputDecoration(
                  hintText: '搜索提问或回答',
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清除搜索',
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () {
                            _search.clear();
                            _filter('');
                          },
                        ),
                ),
              ),
            ),
            Padding(
              padding: inset,
              child: Row(
                children: [
                  const Icon(Icons.schedule_rounded, size: 16, color: muted),
                  const SizedBox(width: 6),
                  Expanded(child: Text('点开可继续对话，每轮在本机保留 30 天', style: small)),
                ],
              ),
            ),
            Expanded(child: _content()),
          ],
        ),
      ),
    );
  }
}
