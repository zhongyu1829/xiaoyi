part of 'assistant.dart';

typedef ComparePhotos =
    Future<Map<String, double>> Function(String path, List<String> names);
typedef RequestPreview = Future<List<int>?> Function(String path, bool finding);

enum PhotoIntent { locate, identify, other }

// Cosine similarity cutoffs are heuristics, not probabilities. A medium score
// alone always needs confirmation, as do several plausible hits.
const _candidate = 0.68;
const _strong = 0.92;
const _possible = 0.55;

PhotoIntent photoIntent(String input) {
  final text = input.replaceAll(RegExp(r'\s+'), '');
  if (RegExp(
    r'在哪|放哪|搁哪|藏哪|收哪|存哪|到哪|去哪|挪哪|移哪|哪里|哪儿|放在?那[里儿]了?[吗呢？?]|什么地方|什么位置|哪个位置|哪个抽屉|哪个盒|找位置|查位置|找找|找一下|帮我找|拍照找物|借给谁|谁借|(?:查|找|上次|原来|之前|记录).{0,12}位置|位置[呢吗？?]',
  ).hasMatch(text)) {
    return PhotoIntent.locate;
  }
  if (RegExp(
    r'是什么|是啥|什么东西|什么物品|识别.*照片|识图|有啥用|有什么用|怎么用|干什么用|叫什么',
  ).hasMatch(text)) {
    return PhotoIntent.identify;
  }
  return PhotoIntent.other;
}

/// The query photo stays in the temporary draft. Only its saved counterparts
/// can be opened or selected, and switching back to recording is explicit.
class PhotoSearch {
  PhotoSearch(this.revision, this.reply);
  final int revision;
  final Reply reply;
}

String _key(String s) => s
    .toLowerCase()
    .replaceAll(RegExp(r'[\s\-‐‑–—_，。！？、,?!.]'), '')
    .replaceAll('typec', 'usbc')
    .replaceAll('移动电源', '充电宝')
    .replaceAll('充电器头', '充电头');

bool _specific(String s) =>
    s.length >= 2 &&
    !RegExp(
      r'^(这个|那个|东西|物品|物件|这件|这个东西|照片|照片记忆|未知|配件|电子产品|设备|工具|用品|产品|位置)$',
    ).hasMatch(s);

/// Look only at item names and aliases, never at notes, locations or chat history.
Map<String, int> _nameHits(
  List<Memory> items,
  Iterable<String> terms, {
  String question = '',
}) {
  final keys = terms.map(_key).where(_specific).toSet();
  final sentence = _key(question);
  final hits = <String, int>{};
  for (final m in items) {
    final names = [
      m.name,
      ...m.aliases.split(RegExp(r'[、，,;/；\s]+')),
    ].map(_key).where(_specific);
    for (final name in names) {
      if (keys.contains(name) || sentence.contains(name)) {
        hits[m.id] = 2;
        break;
      }
      if (keys.any((term) => term.endsWith(name) || name.endsWith(term))) {
        hits[m.id] = 1;
      }
    }
  }
  return hits;
}

int? _choice(String input) {
  final match = RegExp(
    r'^(?:我要|就是|是|选|选择)?第?([1-9]\d{0,3}|[一二三四五六七八九十])(?:个|件|张|条|号)?(?:那个|的|吧)?$',
  ).firstMatch(input);
  if (match == null) return null;
  return int.tryParse(match[1]!) ?? '一二三四五六七八九十'.indexOf(match[1]!) + 1;
}

extension _PhotoLookup on Assistant {
  Future<PhotoDescription?> _describe(
    ItemDraft photo,
    bool finding,
    bool Function() valid,
  ) async {
    if (photo.description != null) return photo.description;
    if (!valid() ||
        photo.local ||
        !cloud.enabled ||
        cloud.paused ||
        requestPreview == null) {
      return null;
    }
    final bytes = await requestPreview!(photo.photos.first, finding);
    if (bytes == null || !valid() || photo.local) return null;
    final description = await cloud.describe(bytes, localOnly: photo.local);
    if (!valid()) return null;
    return photo.description = description;
  }

  Future<Reply> _photoTurn(
    ItemDraft photo,
    String raw,
    String? chosen,
    bool local,
    bool Function() valid,
  ) async {
    final intent = photoIntent(raw);
    final input = _trim(raw).replaceAll(RegExp(r'[\s?？]'), '');
    final search = photo.search;
    if (search != null) {
      if (RegExp(r'^(改为记录|我要记录|记下这个|重新记录|帮我记下|转为记录)$').hasMatch(input)) {
        photo.search = null;
        focus = '';
        if (photo.name.isEmpty) photo.name = photo.description?.name ?? '';
        return Reply(photo.prompt());
      }
      if (RegExp(r'^(取消|放弃|结束找物|退出找物|不用找了)$').hasMatch(input)) {
        await _discard();
        return const Reply('已结束找物，这次拍的照片没有保存。');
      }
      if (RegExp(r'^(保存|记下|确认保存|保存吧|存起来)$').hasMatch(input)) {
        return const Reply('正在找物，照片没有保存。想记下它，请先选「改为记录」。');
      }
      if (chosen != null || search.reply.choose) {
        final ids = search.reply.ids;
        final index = _choice(input);
        final id =
            chosen ??
            (index != null && index <= ids.length
                ? ids[index - 1]
                : ids.length == 1 &&
                      RegExp(r'^(是|对|是的|就是它|确认|对的)$').hasMatch(input)
                ? ids.single
                : null);
        if (id != null || index != null) {
          if (search.revision != store.revision ||
              !search.reply.choose ||
              !ids.contains(id) ||
              lib.get(id!) == null) {
            return const Reply('请重新查找并确认物品。');
          }
          return _found(photo, lib.get(id)!, search.reply.photoMatches![id]!);
        }
      }
      if (current != null &&
          search.reply.ids.contains(focus) &&
          RegExp(
            r'^(那|它|这个|这件|再|更|的)*(以前|之前|原来|上次移动前|历史)(呢|在哪|放哪|的位置|在什么地方|放在哪里|在哪里|了)*$',
          ).hasMatch(input)) {
        final previous = _answer('之前', [current!], focus);
        return Reply(
          previous.text,
          ids: previous.ids,
          photoMatches: search.reply.photoMatches,
        );
      }
    }
    if (intent == PhotoIntent.identify) {
      if (photo.description == null) {
        if (local) return const Reply('照片仅在本机处理。可以直接点「找位置」比对本机照片。');
        if (!cloud.enabled) return const Reply('识图需先配置联网 AI。可以告诉我物品名，或点「找位置」。');
        if (cloud.paused) return const Reply('本月联网预算已用完，仍可在本机找位置。');
      }
      try {
        final result = await _describe(photo, false, valid);
        if (result == null || !valid()) return const Reply('已取消识别');
        if (photo.name.isEmpty && search == null) photo.name = result.name;
        return Reply(
          '看起来像${result.label}${search == null ? '。${photo.prompt()}' : '。可以再问我它放在哪。'}',
        );
      } on MemoryError catch (e) {
        return Reply(e.message);
      }
    }
    return _findPhoto(photo, raw, local, valid);
  }

  Future<Reply> _findPhoto(
    ItemDraft photo,
    String raw,
    bool local,
    bool Function() valid,
  ) async {
    final items = lib.ordered.where((m) => m.item).toList();
    final previous = photo.search;
    final hint = _trim(raw)
        .replaceAll(
          RegExp(
            r'我把|我的|这个东西|这件东西|这个|这件|它是|这是|它|以前|之前|上次|原来|哪里|哪儿|放在哪|在哪|放哪|放在|找位置|[？?。，,了呢吗]',
          ),
          '',
        )
        .trim();
    final explicit = _nameHits(items, [hint], question: raw);
    final refine = previous != null && photoIntent(raw) == PhotoIntent.other;
    if (previous != null &&
        !refine &&
        explicit.isEmpty &&
        previous.revision == store.revision &&
        previous.reply.ids.isNotEmpty &&
        (photo.description == null || previous.reply.ids.contains(focus))) {
      return previous.reply;
    }
    final labels = <String>[if (photo.base == null) photo.name];
    var names = explicit;
    final scores = <String, double>{};
    var imageFailed = false, onlineFailed = false;
    final files = items.expand((m) => m.photos).toSet().toList();
    // Yield between batches so leaving the conversation stops a long scan.
    if (!refine && explicit.isEmpty && comparePhotos != null) {
      try {
        for (var i = 0; i < files.length; i += 24) {
          final batch = files.skip(i).take(24).toList();
          scores.addAll(await comparePhotos!(photo.photos.first, batch));
          if (!valid()) return const Reply('已取消');
        }
      } catch (_) {
        imageFailed = true;
      }
    }
    if (!refine && names.isEmpty) {
      names = _nameHits(items, labels);
      var description = photo.description;
      if (description == null &&
          names.isEmpty &&
          items.isNotEmpty &&
          !local &&
          previous == null &&
          !scores.values.any((s) => s >= _candidate)) {
        try {
          description = await _describe(photo, true, valid);
        } catch (_) {
          onlineFailed = true;
        }
        if (!valid()) return const Reply('已取消');
      }
      if (description != null) {
        labels.addAll([description.name, ...description.aliases]);
        names = _nameHits(items, labels);
      }
    }
    // Collapse multiple photos of one item, retaining the best matching thumbnail.
    final hits = <({Memory row, double score, int label, String file})>[];
    for (final m in items) {
      var best = 0.0, file = '';
      for (final name in m.photos) {
        final s = scores[name] ?? 0;
        if (s > best) {
          best = s;
          file = name;
        }
      }
      final label = names[m.id] ?? 0;
      if (best >= _possible || label > 0) {
        hits.add((row: m, score: best, label: label, file: file));
      }
    }
    if (!valid()) return const Reply('已取消');
    _awaitingPlace = false;
    focus = '';
    hits.sort((a, b) {
      final byScore = (b.label + b.score).compareTo(a.label + a.score);
      return byScore != 0 ? byScore : b.row.updated.compareTo(a.row.updated);
    });
    // Offer weaker matches only when the ordinary search came up empty.
    // These scores never authorize an automatic answer.
    final weak =
        hits.isNotEmpty &&
        hits.every((h) => h.label == 0 && h.score < _candidate);
    if (weak) {
      if (hits.length > 3) hits.removeRange(3, hits.length);
    } else {
      hits.removeWhere((h) => h.label == 0 && h.score < _candidate);
    }
    if (hits.length == 1) {
      final hit = hits.single;
      if (hit.score >= _strong ||
          hit.label == 2 ||
          hit.label > 0 && hit.score >= _candidate) {
        return _found(photo, hit.row, hit.file);
      }
    }
    final lead = [
      if (weak) '外观有些像，请核对照片。',
      if (onlineFailed) '联网识别失败，已改用本机查找。',
      if (imageFailed) '本机图片比对未完成。',
      if (!refine && photo.description != null)
        '照片看起来像${photo.description!.name}。',
    ].join();
    final result = hits.isEmpty
        ? Reply(
            items.isEmpty
                ? '还没有物品记录。点「改为记录」就可以记下这张照片和位置。'
                : '$lead还没找到相关记录。可以告诉我物品名或别名再查。',
          )
        : Reply(
            hits.length == 1
                ? '$lead找到一条相似记录「${hits.single.row.name}」，是这件吗？'
                : '$lead找到${hits.length}条相似记录，点选一条，或说「第一个」「第二个」。',
            ids: hits.map((hit) => hit.row.id).toList(),
            photoMatches: {for (final hit in hits) hit.row.id: hit.file},
            choose: true,
          );
    photo.search = PhotoSearch(store.revision, result);
    return result;
  }

  Reply _found(ItemDraft photo, Memory row, String name) {
    // “之前放哪了” on the first question means the last recorded location.
    // Only a subsequent history question asks about the preceding move.
    final answer = _answer('', [row], row.id);
    final reply = Reply(
      answer.text,
      ids: [row.id],
      photoMatches: {row.id: name},
    );
    photo.search = PhotoSearch(store.revision, reply);
    return reply;
  }
}
