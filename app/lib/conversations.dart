import 'dart:convert';

import 'package:sqflite/sqflite.dart';

enum ChatInput { text, voice, photo }

/// A completed exchange, or the first question and last answer of a session
/// when displayed in the history list.
class ChatEntry {
  final String session, question, answer;
  final ChatInput kind;
  final DateTime time, expires;
  final List<String> photos;
  final int count;

  ChatEntry.fromRow(Map<String, Object?> row)
    : session = row['session'] as String,
      question = row['question'] as String,
      answer = row['answer'] as String,
      kind = ChatInput.values.byName(row['kind'] as String),
      time = DateTime.fromMillisecondsSinceEpoch(row['at'] as int),
      expires = DateTime.fromMillisecondsSinceEpoch(row['expires'] as int),
      photos = row['photos'] == null
          ? const []
          : (jsonDecode(row['photos'] as String) as List).cast<String>(),
      count = row['turns'] as int? ?? 1;
}

/// Kept separate from long-term memories and their portable backups.
/// Each exchange expires independently, even in a long-running session.
class ConversationStore {
  ConversationStore(this._factory, this._path, {this.clock = DateTime.now});

  final DatabaseFactory _factory;
  final String _path;
  final DateTime Function() clock;
  static const retention = Duration(days: 30);
  Future<Database>? _opening;
  Future<Database> get _db => _opening ??= _open();

  Future<Database> _open() async {
    try {
      return await _factory.openDatabase(
        _path,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE chat_turns (
                id INTEGER PRIMARY KEY,
                session TEXT NOT NULL, at INTEGER NOT NULL, expires INTEGER NOT NULL,
                kind TEXT NOT NULL, question TEXT NOT NULL, answer TEXT NOT NULL,
                photos TEXT
              )
            ''');
            await db.execute('CREATE INDEX chat_expiry ON chat_turns(expires)');
            await db.execute(
              'CREATE INDEX chat_session ON chat_turns(session, id)',
            );
          },
          onOpen: (db) async {
            await db.execute('''
              CREATE TRIGGER IF NOT EXISTS prune_chat_on_insert AFTER INSERT ON chat_turns
              BEGIN
                DELETE FROM chat_turns WHERE expires <= NEW.at;
              END
            ''');
          },
        ),
      );
    } catch (_) {
      _opening = null;
      rethrow;
    }
  }

  Future<void> close() async {
    final db = await _opening;
    await db?.close();
  }

  Future<int> prune() async => (await _db).delete(
    'chat_turns',
    where: 'expires <= ?',
    whereArgs: [clock().millisecondsSinceEpoch],
  );

  Future<void> add({
    required String session,
    required ChatInput kind,
    required String question,
    required String answer,
    List<String> photos = const [],
  }) async {
    final now = clock();
    await (await _db).insert('chat_turns', {
      'session': session,
      'at': now.millisecondsSinceEpoch,
      'expires': now.add(retention).millisecondsSinceEpoch,
      'kind': kind.name,
      'question': question,
      'answer': answer,
      if (photos.isNotEmpty) 'photos': jsonEncode(photos),
    });
  }

  /// A search can match any exchange without splitting it out of its session.
  Future<List<ChatEntry>> sessions({String search = ''}) async {
    final term = search.trim();
    final rows = await (await _db).rawQuery(
      '''
      SELECT first.session, first.kind, first.question, last.answer,
             last.at, grouped.expires, grouped.turns
        FROM (
          SELECT session, MIN(id) AS start_id, MAX(id) AS end_id,
                 COUNT(*) AS turns, MIN(expires) AS expires
            FROM chat_turns
           WHERE expires > ?
           GROUP BY session
           ${term.isEmpty ? '' : 'HAVING MAX(instr(lower(question), lower(?)) OR instr(lower(answer), lower(?)))'}
        ) AS grouped
        JOIN chat_turns AS first ON first.id = grouped.start_id
        JOIN chat_turns AS last ON last.id = grouped.end_id
       ORDER BY last.at DESC, last.id DESC
    ''',
      [
        clock().millisecondsSinceEpoch,
        if (term.isNotEmpty) ...[term, term],
      ],
    );
    return rows.map(ChatEntry.fromRow).toList();
  }

  Future<List<ChatEntry>> messages(String session) async {
    final rows = await (await _db).query(
      'chat_turns',
      where: 'session = ? AND expires > ?',
      whereArgs: [session, clock().millisecondsSinceEpoch],
      orderBy: 'id',
    );
    return rows.map(ChatEntry.fromRow).toList();
  }

  Future<void> deleteSession(String session) async {
    await (await _db).delete(
      'chat_turns',
      where: 'session = ?',
      whereArgs: [session],
    );
  }

  Future<void> clear() async {
    await (await _db).delete('chat_turns');
  }
}
