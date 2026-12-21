import 'dart:convert';
import 'dart:math';

typedef Json = Map<String, dynamic>;
String newId() {
  final rng = Random.secure();
  return List.generate(
    16,
    (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

String stamp(DateTime d, {bool time = true}) {
  String two(int i) => i.toString().padLeft(2, '0');
  return '${d.year}-${two(d.month)}-${two(d.day)}${time ? '  ${two(d.hour)}:${two(d.minute)}' : ''}';
}

class LocationChange {
  final String path;
  final DateTime at;
  final String reason;
  const LocationChange(this.path, this.at, this.reason);
  Json toJson() => {'path': path, 'at': at.toIso8601String(), 'reason': reason};
  factory LocationChange.from(Json j) =>
      LocationChange(j['path'], DateTime.parse(j['at']), j['reason']);
}

/// A source can describe multiple objects. Its original text is never overwritten
/// by a move, a correction or by optional model enrichment.
class Memory {
  final String id, source, raw;
  final DateTime created;
  DateTime updated, occurred;
  String name, notes, place, parent, borrower, aliases;
  bool item, private, pending;
  List<String> photos;
  List<LocationChange> history;
  List<String> corrections;
  int? cents;

  Memory({
    String? id,
    String? source,
    required this.name,
    required this.raw,
    required this.created,
    DateTime? updated,
    DateTime? occurred,
    this.item = false,
    this.private = false,
    this.pending = false,
    this.notes = '',
    this.aliases = '',
    this.place = '',
    this.parent = '',
    this.borrower = '',
    this.cents,
    List<String>? photos,
    List<LocationChange>? history,
    List<String>? corrections,
  }) : id = id ?? newId(),
       source = source ?? newId(),
       updated = updated ?? created,
       occurred = occurred ?? created,
       photos = photos ?? [],
       history = history ?? [],
       corrections = corrections ?? [];

  String get amount => cents == null
      ? ''
      : '${(cents! / 100).toStringAsFixed(cents! % 100 == 0 ? 0 : 2)} 元';
  String get shortText =>
      [if (notes.isNotEmpty) notes, if (amount.isNotEmpty) amount].join(' · ');
  Json toJson() => {
    'id': id,
    'source': source,
    'name': name,
    'raw': raw,
    'created': created.toIso8601String(),
    'updated': updated.toIso8601String(),
    'occurred': occurred.toIso8601String(),
    'item': item,
    'private': private,
    'pending': pending,
    'notes': notes,
    'aliases': aliases,
    'place': place,
    'parent': parent,
    'borrower': borrower,
    'cents': cents,
    'photos': photos,
    'history': history.map((e) => e.toJson()).toList(),
    'corrections': corrections,
  };
  factory Memory.from(Json j) => Memory(
    id: j['id'] as String,
    source: j['source'] as String,
    name: j['name'],
    raw: j['raw'],
    created: DateTime.parse(j['created']),
    updated: DateTime.parse(j['updated']),
    occurred: DateTime.parse(j['occurred']),
    item: j['item'],
    private: j['private'],
    pending: j['pending'],
    notes: j['notes'],
    aliases: j['aliases'],
    place: j['place'],
    parent: j['parent'],
    borrower: j['borrower'],
    cents: j['cents'],
    photos: List<String>.from(j['photos']),
    history: (j['history'] as List)
        .map((e) => LocationChange.from(e as Json))
        .toList(),
    corrections: List<String>.from(j['corrections']),
  );
  Memory copy() => Memory.from(toJson());
  String encode() => jsonEncode(toJson());
}

class MemoryError implements Exception {
  final String message;
  MemoryError(this.message);
  @override
  String toString() => message;
}

class Library {
  final Map<String, Memory> entries;
  Library([Iterable<Memory> rows = const []])
    : entries = {for (final row in rows) row.id: row};
  List<Memory> get ordered =>
      entries.values.toList()..sort((a, b) => b.updated.compareTo(a.updated));
  Memory? get(String id) => entries[id];
  List<Memory> children(String id) =>
      entries.values.where((e) => e.parent == id).toList();
  List<Memory> ancestors(Memory start) {
    final seen = {start.id};
    final chain = <Memory>[];
    var m = start;
    while (m.parent.isNotEmpty) {
      if (!seen.add(m.parent)) throw MemoryError('容器不能放进自己或下级容器');
      final p = entries[m.parent];
      if (p == null || !p.item) throw MemoryError('所选容器不存在');
      chain.add(p);
      m = p;
    }
    return chain;
  }

  // Older location fields may contain a whole phrase, e.g. “在抽屉里”.
  // Preserve user data and remove the redundant preposition for display only.
  static String placeLabel(String text) =>
      text.trim().replaceFirst(RegExp(r'^(?:放在|在)\s*(?=.+)'), '');

  String location(Memory m) {
    if (m.borrower.isNotEmpty) return '${m.borrower} 借用中';
    final path = <String>[if (m.place.isNotEmpty) placeLabel(m.place)];
    for (final p in ancestors(m)) {
      path.add(p.name);
      if (p.borrower.isNotEmpty) {
        path.add('${p.borrower} 借用中');
        break;
      }
      if (p.place.isNotEmpty) path.add(placeLabel(p.place));
    }
    return path.isEmpty ? '待补位置' : path.reversed.join(' › ');
  }

  String summary(Memory m) => m.item
      ? location(m)
      : m.shortText.isNotEmpty
      ? m.shortText
      : m.raw;
  void validate() {
    final safe = RegExp(r'^[0-9a-f]{32}$');
    final image = RegExp(r'^[0-9a-f]{32}\.jpg$');
    for (final m in entries.values) {
      if (!safe.hasMatch(m.id) ||
          !safe.hasMatch(m.source) ||
          m.name.trim().isEmpty ||
          m.photos.any((x) => !image.hasMatch(x)) ||
          (!m.item && m.parent.isNotEmpty)) {
        throw MemoryError('记录无效，未保存');
      }
      ancestors(m);
    }
  }

  List<Memory> named(String s) {
    final q = s.trim();
    return ordered
        .where(
          (e) =>
              e.item &&
              (e.name == q ||
                  (q.isNotEmpty &&
                      e.aliases.split(RegExp('[、,， ]+')).contains(q))),
        )
        .toList();
  }

  List<Memory> search(String query, {DateTime? date}) {
    final q = query.trim().toLowerCase();
    int score(Memory e) {
      if (e.name.toLowerCase() == q) return 4;
      if (e.name.toLowerCase().contains(q)) return 3;
      if ([
        e.aliases,
        summary(e),
        e.notes,
        e.borrower,
        e.amount,
        stamp(e.occurred),
      ].join(' ').toLowerCase().contains(q)) {
        return 2;
      }
      return e.raw.toLowerCase().contains(q) ? 1 : 0;
    }

    final result = ordered
        .where(
          (e) =>
              (date == null ||
                  stamp(e.occurred, time: false) == stamp(date, time: false)) &&
              (q.isEmpty || score(e) > 0),
        )
        .toList();
    if (q.isNotEmpty) {
      result.sort(
        (a, b) => score(b).compareTo(score(a)) != 0
            ? score(b).compareTo(score(a))
            : b.updated.compareTo(a.updated),
      );
    }
    return result;
  }
}
