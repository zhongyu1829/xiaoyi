import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'conversations.dart';
import 'memory.dart';

enum AssistantMode {
  economy('经济', '明确指令在本机处理，复杂问题按已配置的模型处理。'),
  smart('智能', '用千问理解当前物品和更正意图，默认 Flash，可选 Plus。启用联网 AI 后可能产生费用。'),
  offline('离线', '只用内置听写、本机规则和本机图片比对。暂停讯飞、系统听写和联网 AI，保留本机对话记录。');

  const AssistantMode(this.label, this.description);
  final String label, description;
}

/// One writer per library. Changes are staged on copies, checked, then committed
/// together with the position snapshots of all affected descendants.
class MemoryStore extends ChangeNotifier {
  MemoryStore._(
    this._db,
    this.media,
    this.library,
    this._prefs,
    this.conversations,
  );
  final Database _db;
  final ConversationStore conversations;
  final Directory media;
  Library library;
  final Map<String, String> _prefs;
  Map<String, Memory?>? _undo;
  int revision = 0;
  bool _writing = false;
  bool get canUndo => _undo != null;
  String option(String name, [String fallback = '']) =>
      _prefs[name] ?? fallback;
  bool flag(String name, [bool fallback = false]) =>
      option(name, fallback ? '1' : '0') == '1';
  AssistantMode get mode =>
      AssistantMode.values.where((m) => m.name == option('mode')).firstOrNull ??
      AssistantMode.economy;
  bool get forceOffline => flag('privacy') || mode == AssistantMode.offline;
  File file(String name) => File(p.join(media.path, name));

  static Future<MemoryStore> open(
    DatabaseFactory factory,
    String dbPath,
    Directory media,
  ) async {
    final db = await factory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, v) async {
          await db.execute(
            'CREATE TABLE memories (id TEXT PRIMARY KEY, body TEXT NOT NULL)',
          );
          await db.execute(
            'CREATE TABLE prefs (name TEXT PRIMARY KEY, value TEXT NOT NULL)',
          );
        },
      ),
    );
    // Existing installations keep their database and today's count. No audio,
    // transcript, model output, credentials or memory ids enter this local log.
    await db.execute(
      'CREATE TABLE IF NOT EXISTS iat_attempts ('
      'id INTEGER PRIMARY KEY AUTOINCREMENT, at INTEGER NOT NULL, '
      'source TEXT NOT NULL, outcome TEXT, audioMs INTEGER)',
    );
    await db.delete(
      'iat_attempts',
      where: 'at < ?',
      whereArgs: [
        DateTime.now().subtract(const Duration(days: 7)).millisecondsSinceEpoch,
      ],
    );
    final all = await db.query('memories');
    final lib = Library(
      all.map((row) => Memory.from(jsonDecode(row['body'] as String))),
    );
    lib.validate();
    await media.create(recursive: true);
    final prefs = await db.query('prefs');
    final history = ConversationStore(
      factory,
      p.join(p.dirname(dbPath), 'conversations.db'),
    );
    final result = MemoryStore._(db, media, lib, {
      for (final r in prefs) r['name'] as String: r['value'] as String,
    }, history);
    await result.pruneConversations();
    await result._cleanPhotos();
    return result;
  }

  Future<void> pruneConversations() async {
    try {
      await conversations.prune();
    } catch (_) {
      // A history failure must never block opening the memory library.
    }
  }

  Future<void> close() async {
    await conversations.close();
    await _db.close();
  }

  Future<int?> beginIatAttempt(
    DateTime at,
    String day,
    String source,
    int limit,
    bool Function() active,
  ) async {
    final key = 'iatCalls-$day';
    final attempt = await _db.transaction((tx) async {
      final counts = await tx.query(
        'prefs',
        columns: ['value'],
        where: 'name = ?',
        whereArgs: [key],
      );
      final count =
          int.tryParse(counts.firstOrNull?['value'] as String? ?? '') ?? 0;
      if (!active() || count >= limit) return null;
      final id = await tx.insert('iat_attempts', {
        'at': at.millisecondsSinceEpoch,
        'source': source,
      });
      await tx.insert('prefs', {
        'name': key,
        'value': '${count + 1}',
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await tx.delete(
        'iat_attempts',
        where: 'at < ?',
        whereArgs: [
          at.subtract(const Duration(days: 7)).millisecondsSinceEpoch,
        ],
      );
      return (id: id, count: count + 1);
    });
    if (attempt == null) return null;
    _prefs[key] = '${attempt.count}';
    notifyListeners();
    return attempt.id;
  }

  Future<void> endIatAttempt(int id, String outcome, int audioMs) async {
    await _db.update(
      'iat_attempts',
      {'outcome': outcome, 'audioMs': audioMs},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<List<Map<String, Object?>>> iatAttempts({DateTime? asOf}) => _db.query(
    'iat_attempts',
    where: 'at >= ?',
    whereArgs: [
      (asOf ?? DateTime.now())
          .subtract(const Duration(days: 7))
          .millisecondsSinceEpoch,
    ],
    orderBy: 'id DESC',
  );

  Future<void> setOption(String name, String value) async {
    await _db.insert('prefs', {
      'name': name,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    _prefs[name] = value;
    notifyListeners();
  }

  /// Stage all ordinary settings together. Failure to save the credentials
  /// must not enable a service or update just one of its switches.
  Future<void> importSettings(
    Map<String, String> options,
    Future<void> Function() saveKeys,
  ) async {
    await _db.transaction((txn) async {
      for (final setting in options.entries) {
        await txn.insert('prefs', {
          'name': setting.key,
          'value': setting.value,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await saveKeys();
    });
    _prefs.addAll(options);
    notifyListeners();
  }

  Future<void> _cleanPhotos() async {
    final keep = {
      for (final m in library.entries.values) ...m.photos,
      for (final m in _undo?.values ?? <Memory?>[])
        if (m != null) ...m.photos,
    };
    await for (final entity in media.list(followLinks: false)) {
      final name = p.basename(entity.path);
      if (entity is File &&
          RegExp(r'^[a-f0-9]{32}\.jpg$').hasMatch(name) &&
          !keep.contains(name)) {
        try {
          await entity.delete();
        } on FileSystemException {
          /* Retry on next open. */
        }
      }
    }
  }

  Future<void> _transaction(
    Library next,
    Set<String> changed, {
    bool keepUndo = true,
  }) async {
    if (_writing) throw MemoryError('正在保存，请稍后再试');
    _writing = true;
    try {
      next.validate();
      await _db.transaction((tx) async {
        final batch = tx.batch();
        for (final id in changed) {
          final row = next.get(id);
          if (row == null) {
            batch.delete('memories', where: 'id=?', whereArgs: [id]);
          } else {
            batch.insert('memories', {
              'id': id,
              'body': row.encode(),
            }, conflictAlgorithm: ConflictAlgorithm.replace);
          }
        }
        await batch.commit(noResult: true);
      });
      _undo = keepUndo ? {for (final id in changed) id: library.get(id)} : null;
      library = next;
      revision++;
      notifyListeners();
      try {
        await _cleanPhotos();
      } on FileSystemException {
        /* Already committed. */
      }
    } finally {
      _writing = false;
    }
  }

  Future<void> save(
    List<Memory> rows, {
    bool correction = false,
    DateTime? at,
  }) async {
    if (rows.isEmpty || rows.map((m) => m.id).toSet().length != rows.length) {
      throw MemoryError('请分别确认每件物品');
    }
    final now = at ?? DateTime.now();
    final next = Library(library.entries.values);
    final changed = <String>{};
    for (final m in rows) {
      final copy = m.copy()..updated = now;
      next.entries[m.id] = copy;
      changed.add(m.id);
    }
    next.validate();
    for (final row in next.entries.values.toList()) {
      if (!row.item) continue;
      final old = library.get(row.id);
      final path = next.location(row);
      if (old != null && old.item && library.location(old) == path) continue;
      final copy = row.copy()..updated = now;
      final hist = copy.history;
      if (correction && hist.isNotEmpty) {
        final previous = hist.removeLast();
        hist.add(LocationChange(path, previous.at, '已更正'));
        copy.corrections.add('${stamp(now)}  位置更正为 $path');
      } else {
        hist.add(
          LocationChange(
            path,
            now,
            old == null
                ? '首次记录'
                : changed.contains(row.id)
                ? '更新位置'
                : '容器移动',
          ),
        );
      }
      next.entries[row.id] = copy;
      changed.add(row.id);
    }
    await _transaction(next, changed);
  }

  /// A new container label changes the displayed path of its contents,
  /// but none of those objects have moved.
  Future<void> renameItem(
    Memory original,
    String name, {
    required bool local,
  }) async {
    if (!original.item ||
        !identical(library.get(original.id), original) ||
        name.trim().isEmpty ||
        name.runes.length > 48) {
      throw MemoryError('请重新确认物品和名称');
    }
    final renamed = original.copy()
      ..name = name.trim()
      ..updated = DateTime.now()
      ..private = original.private || local;
    final next = Library(library.entries.values);
    next.entries[original.id] = renamed;
    await _transaction(next, {original.id});
  }

  Future<void> remove(String id) async {
    if (library.children(id).isNotEmpty) throw MemoryError('请先把容器里的物品移出');
    final next = Library(library.entries.values)..entries.remove(id);
    await _transaction(next, {id});
  }

  Future<void> undo() async {
    final before = _undo;
    if (before == null) return;
    final next = Library(library.entries.values);
    before.forEach((id, row) {
      if (row == null) {
        next.entries.remove(id);
      } else {
        next.entries[id] = row;
      }
    });
    await _transaction(next, before.keys.toSet(), keepUndo: false);
  }

  String backupData() => jsonEncode({
    'version': 1,
    'entries': library.entries.values.map((m) => m.toJson()).toList(),
  });

  /// Only replace the database once all photos have been verified and copied to
  /// fresh names. The old database and photos survive interrupted imports.
  Future<void> restore(String payload, Directory staged) async {
    final version = revision;
    final root = jsonDecode(payload);
    if (root is! Json || root['version'] != 1 || root['entries'] is! List) {
      throw MemoryError('不支持这个备份版本');
    }
    final all = (root['entries'] as List)
        .map((j) => Memory.from(j as Json))
        .toList();
    final next = Library(all);
    if (next.entries.length != all.length) throw MemoryError('备份中存在重复记录');
    next.validate();
    final remap = <String, String>{};
    for (final m in all) {
      for (final name in m.photos) {
        if (remap.containsKey(name)) continue;
        final src = File(p.join(staged.path, name));
        if (!await src.exists() || await src.length() == 0) {
          throw MemoryError('备份中的照片不完整');
        }
        final dest = '${newId()}.jpg';
        await src.copy(file(dest).path);
        remap[name] = dest;
      }
      m.photos = m.photos.map((id) => remap[id]!).toList();
    }
    if (revision != version) throw MemoryError('本机记录有变动，请重新导入');
    await _transaction(next, {
      ...library.entries.keys,
      ...next.entries.keys,
    }, keepUndo: false);
  }
}
