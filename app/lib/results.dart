part of 'main.dart';

/// A sheet inside the conversation so that listening, pause and follow-up
/// answers keep working while the user compares the saved photographs.
class _ResultSheet extends StatelessWidget {
  const _ResultSheet({super.key, required this.home, required this.turn});
  final HomeState home;
  final _Turn turn;

  List<String> _photos(Memory m) {
    final best = turn.reply.photoMatches?[m.id];
    final files = [...m.photos];
    if (best != null && files.remove(best)) files.insert(0, best);
    return files.map((file) => home.db.file(file).path).toList();
  }

  Future<void> _preview(BuildContext context, List<String> paths) async {
    final voice = home.voice;
    if (voice.active && !voice.paused) voice.end(pause: voice.continuous);
    var index = 0;
    await showDialog<void>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (_, set) => Dialog.fullscreen(
          backgroundColor: Colors.black,
          child: SafeArea(
            child: Stack(
              children: [
                PageView.builder(
                  itemCount: paths.length,
                  onPageChanged: (i) => set(() => index = i),
                  itemBuilder: (_, i) => InteractiveViewer(
                    maxScale: 6,
                    child: Center(child: _photo(paths[i], full: true)),
                  ),
                ),
                const CloseButton(color: Colors.white),
                if (paths.length > 1)
                  Positioned(
                    bottom: 16,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: Text(
                        '${index + 1} / ${paths.length}',
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _image(
    BuildContext context,
    List<String> photos, {
    required bool large,
  }) => Semantics(
    label: '查看存档照片',
    button: true,
    child: InkWell(
      onTap: () => _preview(context, photos),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(15),
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(
              color: paper,
              child: Image.file(
                File(photos.first),
                fit: large ? BoxFit.contain : BoxFit.cover,
                cacheWidth: large ? 960 : 340,
                errorBuilder: (_, __, ___) => const Center(
                  child: Icon(Icons.broken_image_outlined, color: muted),
                ),
              ),
            ),
            Positioned(
              bottom: 6,
              right: 6,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black54,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 4,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (photos.length > 1)
                        Text(
                          '${photos.length} 张 ',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                          ),
                        ),
                      const Icon(
                        Icons.zoom_in_rounded,
                        color: Colors.white,
                        size: 16,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _row(
    BuildContext context,
    Memory row,
    int index,
    bool single,
    double height,
  ) {
    final photos = _photos(row);
    final choose = turn.reply.choose;
    final location = home.db.library.location(row);
    final time = stamp(row.history.lastOrNull?.at ?? row.updated);
    void open() => choose ? home._chooseResult(turn, row) : home.details(row);
    final large = single && photos.isNotEmpty && height > 427;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (large)
            SizedBox(
              height: (height - 320).clamp(110.0, 260.0),
              child: _image(context, photos, large: true),
            ),
          if (large) const SizedBox(height: 10),
          Row(
            children: [
              if (!large && photos.isNotEmpty) ...[
                SizedBox.square(
                  dimension: 82,
                  child: _image(context, photos, large: false),
                ),
                gap,
              ],
              Expanded(
                child: InkWell(
                  onTap: open,
                  borderRadius: BorderRadius.circular(12),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          choose ? '${index + 1}. ${row.name}' : row.name,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 17,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Padding(
                              padding: EdgeInsets.only(top: 2),
                              child: Icon(
                                Icons.location_on_outlined,
                                color: teal,
                                size: 17,
                              ),
                            ),
                            const SizedBox(width: 3),
                            Expanded(
                              child: Text(
                                location,
                                style: const TextStyle(
                                  fontSize: 15,
                                  color: teal,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text('记录于 $time', style: small),
                        if (row.notes.isNotEmpty)
                          Text(
                            row.notes,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: small,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              if (!single)
                IconButton(
                  tooltip: choose ? '选第${index + 1}个' : '查看${row.name}详情',
                  onPressed: open,
                  icon: Icon(
                    choose
                        ? Icons.check_circle_outline_rounded
                        : Icons.chevron_right,
                    color: teal,
                  ),
                ),
            ],
          ),
          if (single)
            Padding(
              padding: const EdgeInsets.only(top: 5),
              child: FilledButton.tonalIcon(
                icon: Icon(
                  choose ? Icons.check_rounded : Icons.open_in_new_rounded,
                  size: 18,
                ),
                onPressed: open,
                label: Text(choose ? '就是这件' : '查看详情和位置变化'),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final reply = turn.reply;
    final rows = reply.ids
        .map(home.db.library.get)
        .whereType<Memory>()
        .toList();
    if (rows.isEmpty) return const SizedBox.shrink();
    final single = rows.length == 1;
    return LayoutBuilder(
      builder: (c, bounds) {
        final showQuestion = bounds.maxHeight > 390;
        return Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 14, 8),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (showQuestion)
                Align(
                  alignment: Alignment.centerRight,
                  child: home._bubble(brief(turn.input, 23), true),
                ),
              Flexible(
                child: TweenAnimationBuilder<double>(
                  tween: Tween(begin: 1.0, end: 0.0),
                  duration: const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  builder: (_, value, child) => Transform.translate(
                    offset: Offset(0, value * 30),
                    child: child,
                  ),
                  child: Material(
                    elevation: 7,
                    color: Colors.white,
                    shadowColor: teal.withValues(alpha: .26),
                    borderRadius: BorderRadius.circular(22),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (bounds.maxHeight > 105)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(15, 3, 4, 0),
                            child: Row(
                              children: [
                                Icon(
                                  reply.choose
                                      ? Icons.layers_outlined
                                      : Icons.manage_search_rounded,
                                  color: teal,
                                ),
                                gap,
                                Expanded(
                                  child: Text(
                                    reply.moving
                                        ? '请选择要移动的物品'
                                        : reply.proposedName != null
                                        ? '请选择要改名的物品'
                                        : reply.choose
                                        ? '请确认物品'
                                        : '查找结果',
                                    style: const TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: '收起结果',
                                  onPressed: home.collapseResults,
                                  icon: const Icon(
                                    Icons.close_rounded,
                                    color: muted,
                                    size: 21,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        Flexible(
                          child: ListView.builder(
                            shrinkWrap: true,
                            padding: const EdgeInsets.symmetric(horizontal: 15),
                            itemCount: rows.length + 1,
                            itemBuilder: (ctx, i) {
                              if (i == 0) {
                                return Padding(
                                  padding: const EdgeInsets.only(bottom: 12),
                                  child: Text(
                                    reply.text,
                                    style: const TextStyle(
                                      fontSize: 15,
                                      height: 1.5,
                                      color: muted,
                                    ),
                                  ),
                                );
                              }
                              return Column(
                                children: [
                                  if (i > 1)
                                    const Padding(
                                      padding: EdgeInsets.only(bottom: 10),
                                      child: Divider(height: 1),
                                    ),
                                  _row(
                                    ctx,
                                    rows[i - 1],
                                    i - 1,
                                    single,
                                    bounds.maxHeight,
                                  ),
                                ],
                              );
                            },
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
