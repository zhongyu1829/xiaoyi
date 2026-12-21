import 'dart:convert';

import 'package:sqflite/sqflite.dart';

enum ChatInput { text, voice, photo }

typedef ChatDraft = ({String name, String place, String notes, bool hadPhoto});

/// A link to a current record or read-only search. Never a pending write.
class ChatContext {
  final String? target;
  final int? updated;
  final bool renamed, awaitingPlace, chat;
  final List<String> choices;
  final ChatDraft? draft;
  const ChatContext({
    this.target,
    this.updated,
    this.renamed = false,
    this.awaitingPlace = false,
    this.chat = false,
    this.choices = const [],
    this.draft,
  });

  String encode() => jsonEncode({
    if (target != null) 'target': target,
    if (updated != null) 'updated': updated,
    if (renamed) 'renamed': true,
    if (awaitingPlace) 'awaitingPlace': true,
    if (chat) 'chat': true,
    if (choices.isNotEmpty) 'choices': choices,
    if (draft case final d?)
      'draft': {
        'name': d.name,
        'place': d.place,
        'notes': d.notes,
        'hadPhoto': d.hadPhoto,
      },
  });

  static ChatContext? read(Object? raw) {
    if (raw == null) return null; // Before 0.1.7, only the transcript existed.
    try {
      final data = jsonDecode(raw as String) as Map;
      final draft = data['draft'] as Map?;
      return ChatContext(
        draft: draft == null
            ? null
            : (
                name: draft['name'] as String,
                place: draft['place'] as String,
                notes: draft['notes'] as String,
                hadPhoto: draft['hadPhoto'] == true,
              ),
        target: data['target'] as String?,
        updated: data['updated'] as int?,
        renamed: data['renamed'] == true,
        awaitingPlace: data['awaitingPlace'] == true,
        chat: data['chat'] == true,
        choices:
            (data['choices'] as List?)?.whereType<String>().toList() ??
            const [],
      );
    } catch (_) {
      return const ChatContext();
    }
  }
}

/// A completed exchange, or the first question and last answer of a session
/// when displayed in the history list.
class ChatEntry {
  final String session, question, answer;
  final ChatInput kind;
  final DateTime time, expires;
  final List<String> photos;
  final int count;
  final ChatContext? context;

  ChatEntry.fromRow(Map<String, Object?> row)
    : session = row['session'] as String,
      question = row['question'] as String,
      answer = row['answer'] as String,
      kind = ChatInput.values.byName(row['kind'] as String),
      context = ChatContext.read(row['context']),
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
          version: 2,
          onUpgrade: (db, before, after) async {
            if (before < 2) {
              await db.execute(
                'ALTER TABLE chat_turns ADD COLUMN context TEXT',
              );
            }
          },
          onCreate: (db, _) async {
            await db.execute('''
              CREATE TABLE chat_turns (
                id INTEGER PRIMARY KEY,
                session TEXT NOT NULL, at INTEGER NOT NULL, expires INTEGER NOT NULL,
                kind TEXT NOT NULL, question TEXT NOT NULL, answer TEXT NOT NULL,
                photos TEXT, context TEXT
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
    ChatContext? context,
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
      if (context != null) 'context': context.encode(),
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
