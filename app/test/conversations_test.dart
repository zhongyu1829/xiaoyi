import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:xiaoyi/assistant.dart';
import 'package:xiaoyi/cloud.dart';
import 'package:xiaoyi/conversations.dart';
import 'package:xiaoyi/memory.dart';
import 'package:xiaoyi/store.dart';
import 'support.dart';

void main() {
  late Directory dir;
  late MemoryStore db;
  late ConversationStore history;
  late DateTime now;
  final start = DateTime.utc(2026, 11, 22, 9, 30);

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('xy-history-');
    db = await testStore(dir);
    now = start;
    history = ConversationStore(
      databaseFactoryFfiNoIsolate,
      '${dir.path}/test-history.db',
      clock: () => now,
    );
  });

  tearDown(() async {
    await history.close();
    await db.close();
    await dir.delete(recursive: true);
  });

  Future<void> add(String session, String text, {String answer = '好的'}) =>
      history.add(
        session: session,
        kind: ChatInput.text,
        question: text,
        answer: answer,
      );

  test(
    'sessions are newest first and search includes intermediate answers literally',
    () async {
      await add('one', '我的耳机在哪里？', answer: '抽屉里');
      await add('one', '上次呢？', answer: "B_100% 柜子");
      await add('one', '谢谢');
      await add('two', '你好');
      final rows = await history.sessions();
      expect(rows.map((r) => r.session), ['two', 'one']);
      expect(rows.last.count, 3);
      expect(rows.last.question, '我的耳机在哪里？');
      expect(rows.last.answer, '好的');
      expect((await history.sessions(search: ' b_100% ')).single.count, 3);
      expect((await history.sessions(search: '柜子')).single.session, 'one');
      expect(await history.sessions(search: '_no%'), isEmpty);
      expect(await history.sessions(search: "' OR 1=1 --"), isEmpty);
      expect((await history.messages('one')).map((e) => e.question), [
        '我的耳机在哪里？',
        '上次呢？',
        '谢谢',
      ]);
    },
  );

  test(
    '30 days is a per-exchange cutoff, including the exact millisecond',
    () async {
      await add('a', '过期问题', answer: '旧回答');
      await add('b', '另一段');
      now = start.add(const Duration(hours: 3));
      await add('a', '保留的追问');
      now = start
          .add(const Duration(days: 30))
          .subtract(const Duration(milliseconds: 1));
      expect((await history.messages('a')).length, 2);
      expect(await history.prune(), 0);
      now = now.add(const Duration(milliseconds: 1));
      expect((await history.sessions()).single.question, '保留的追问');
      expect(await history.sessions(search: '旧回答'), isEmpty);
      expect((await history.messages('a')).single.question, '保留的追问');
      expect(await history.messages('b'), isEmpty);
      expect(await history.prune(), 2);
      expect(await history.prune(), 0);
      now = now.add(const Duration(hours: 3));
      await add('c', '新对话');
      // A clock rollback cannot recover rows already removed on the write.
      now = start;
      expect((await history.sessions()).single.session, 'c');
    },
  );

  test(
    'opening the app purges old chats, and clearing chats keeps photos and position history',
    () async {
      final filename = '${newId()}.jpg';
      await db.file(filename).writeAsBytes([1, 2, 3]);
      final item = Memory(
        name: '耳机',
        created: start,
        raw: '',
        item: true,
        place: '抽屉',
        photos: [filename],
      );
      await db.save([item]);
      await db.save([db.library.get(item.id)!.copy()..place = '书架']);
      final permanent = db.backupData();
      await db.conversations.add(
        session: 'recent',
        kind: ChatInput.voice,
        question: '找一下我的耳机',
        answer: '耳机在书架。',
        photos: [filename],
      );
      await db.conversations.add(
        session: 'other',
        kind: ChatInput.photo,
        question: '',
        answer: '收到照片了',
      );
      expect(db.backupData(), permanent);
      await db.close();
      final path = '${dir.path}${Platform.pathSeparator}conversations.db';
      final seed = await databaseFactoryFfiNoIsolate.openDatabase(path);
      await seed.update(
        'chat_turns',
        {'expires': 0},
        where: 'session = ?',
        whereArgs: ['other'],
      );
      await seed.close();
      db = await testStore(dir);
      expect(await db.conversations.prune(), 0);
      final recent = (await db.conversations.sessions()).single;
      expect(recent.kind, ChatInput.voice);
      expect((await db.conversations.messages(recent.session)).single.photos, [
        filename,
      ]);
      await db.conversations.add(
        session: 'next',
        kind: ChatInput.text,
        question: '别的事',
        answer: '好的',
      );
      await db.conversations.deleteSession('recent');
      expect((await db.conversations.sessions()).single.session, 'next');
      await db.conversations.clear();
      expect(await db.conversations.sessions(), isEmpty);
      expect(db.library.get(item.id)?.history, hasLength(2));
      expect(await db.file(filename).readAsBytes(), [1, 2, 3]);
      expect(db.backupData(), permanent);
      expect(db.revision, 0);
    },
  );

  Future<Reply> exchange(
    Assistant bot,
    String input, {
    String session = 'thread',
  }) async {
    final answer = await bot.turn(input);
    await history.add(
      session: session,
      kind: ChatInput.text,
      question: input,
      answer: answer.text,
      context: bot.contextFor(answer),
    );
    return answer;
  }

  test(
    'upgrade reads the actual v1 schema and appends without replaying or extending expiry',
    () async {
      final old = '${dir.path}/legacy.db';
      final v1 = await databaseFactoryFfiNoIsolate.openDatabase(
        old,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, _) async {
            await db.execute(
              'CREATE TABLE chat_turns(id INTEGER PRIMARY KEY, session TEXT NOT NULL, at INTEGER NOT NULL, expires INTEGER NOT NULL, kind TEXT NOT NULL, question TEXT NOT NULL, answer TEXT NOT NULL, photos TEXT)',
            );
          },
        ),
      );
      final oldExpiry = start.add(const Duration(days: 1));
      await v1.insert('chat_turns', {
        'session': 'old',
        'at': start.millisecondsSinceEpoch,
        'expires': oldExpiry.millisecondsSinceEpoch,
        'kind': 'voice',
        'question': '耳机在哪',
        'answer': '耳机上次记录在抽屉。',
      });
      await v1.close();
      await history.close();
      history = ConversationStore(
        databaseFactoryFfiNoIsolate,
        old,
        clock: () => now,
      );
      final item = Memory(
        name: '耳机',
        raw: '',
        item: true,
        place: '客厅',
        created: start,
      );
      await db.save([item]);
      final original = db.revision;
      final bot = Assistant(db, Cloud(db));
      final saved = await history.messages('old');
      expect(saved.single.expires.isAtSameMomentAs(oldExpiry), isTrue);
      expect(saved.single.context, isNull);
      bot.resumeHistory(saved);
      expect(bot.focus, item.id);
      final result = await exchange(bot, '它现在在哪', session: 'old');
      expect(result.text, contains('客厅'));
      expect(db.revision, original);
      expect((await history.sessions()).single.count, 2);
      now = oldExpiry;
      expect((await history.messages('old')).single.context!.target, item.id);
      await bot.close();
    },
  );

  test(
    'restore a rename for correction but never replay a write or restore undo',
    () async {
      final cloud = Cloud(db);
      var bot = Assistant(db, cloud);
      await exchange(bot, '鼠标放在抽屉里');
      await exchange(bot, '名字改成鼠标2');
      final id = bot.focus;
      await bot.close();
      final before = db.revision;
      final saved = await history.messages('thread');
      bot = Assistant(db, cloud)..resumeHistory(saved);
      expect((await bot.turn('撤销改名')).changed, isFalse);
      expect(db.revision, before);
      await bot.turn('不对，是鼠标3');
      expect(bot.current!.id, id);
      expect(bot.current!.name, '鼠标3');
      expect(bot.current!.place, '抽屉');
      await bot.close();
      bot = Assistant(db, cloud)..resumeHistory(saved);
      expect((await bot.turn('不对，是鼠标4')).changed, isFalse);
      expect(bot.current!.name, '鼠标3');
      await bot.close();
      await db.save([db.library.get(id)!.copy()..private = true]);
      bot = Assistant(db, cloud)..resumeHistory(saved);
      expect(bot.current, isNull);
      await bot.close();
    },
  );

  test(
    'resume a draft without keeping temporary media paths, then finish it',
    () async {
      final cloud = Cloud(db);
      var bot = Assistant(db, cloud);
      final path = '${dir.path}/xy-photo-sensitive.jpg';
      await File(path).writeAsBytes([1, 2, 3]);
      bot.attach(path);
      await exchange(bot, '他的名字叫鼠标2');
      await bot.close();
      expect(await File(path).exists(), isFalse);
      final rows = await history.messages('thread');
      expect(rows.single.context!.encode(), isNot(contains(path)));
      bot = Assistant(db, cloud)..resumeHistory(rows);
      expect(bot.draft!.name, '鼠标2');
      expect(bot.draft!.needsPhoto, isTrue);
      expect(bot.draft!.photos, isEmpty);
      await bot.turn('不对，是鼠标3');
      await bot.turn('放在卧室');
      expect(db.library.ordered, isEmpty);
      await bot.turn('保存');
      expect(bot.current!.name, '鼠标3');
      expect(bot.current!.place, '卧室');
      expect(bot.current!.photos, isEmpty);
      await bot.close();
    },
  );

  test(
    'only the last two confirmed public model exchanges in this thread can accompany a follow-up',
    () async {
      final requests = <Json>[];
      final cloud = Cloud(
        db,
        transport: (_, body) async {
          requests.add(body);
          return {
            'choices': [
              {
                'message': {'content': '{"chat":true,"answer":"继续回答"}'},
              },
            ],
          };
        },
      )..key = 'fixture';
      await db.setOption('cloud', '1');
      await db.setOption('mode', 'smart');
      for (int i = 0; i < 3; i++) {
        await history.add(
          session: 'thread',
          kind: ChatInput.text,
          question: '问题$i',
          answer: '回答$i',
          context: const ChatContext(chat: true),
        );
      }
      await history.add(
        session: 'elsewhere',
        kind: ChatInput.text,
        question: '其它对话',
        answer: '敏感内容',
        context: const ChatContext(chat: true),
      );
      final bot = Assistant(db, cloud)
        ..resumeHistory(await history.messages('thread'));
      expect(requests, isEmpty);
      expect((await bot.turn('再详细一点')).text, '继续回答');
      final content = requests.single['messages'][1]['content'] as String;
      final payload = jsonDecode(content);
      expect(payload['recent'], [
        {'user': '问题1', 'assistant': '回答1'},
        {'user': '问题2', 'assistant': '回答2'},
      ]);
      expect(content, isNot(contains('其它对话')));
      expect(db.library.ordered, isEmpty);
      await bot.close();
    },
  );

  test(
    'only read-only numbered results can be resumed, not pending renames',
    () async {
      final cloud = Cloud(db);
      await db.save([
        for (final name in ['无线鼠标', '有线鼠标'])
          Memory(name: name, item: true, created: start, place: '客厅', raw: ''),
      ]);
      var bot = Assistant(db, cloud);
      final results = await exchange(bot, '鼠标在哪里');
      expect(results.choose, isTrue);
      await bot.close();
      final before = db.revision;
      bot = Assistant(db, cloud)
        ..resumeHistory(await history.messages('thread'));
      expect((await bot.turn('第二个')).ids, [results.ids.last]);
      final selection = await exchange(bot, '把鼠标改名为鼠标2');
      expect(selection.choose, isTrue);
      await bot.close();
      bot = Assistant(db, cloud)
        ..resumeHistory(await history.messages('thread'));
      await bot.turn('第二个');
      expect(db.revision, before);
      await bot.close();
    },
  );

  test(
    'pre-upgrade photo prompts can resume as unsaved text but cannot run old commands',
    () async {
      await history.add(
        session: 'old',
        kind: ChatInput.photo,
        question: '',
        answer: '收到照片了。你准备把它放在哪里？',
      );
      await add('old', '撤销改名', answer: '已撤销改名。你准备把鼠标2放在哪里？');
      final bot = Assistant(db, Cloud(db))
        ..resumeHistory(await history.messages('old'));
      expect(bot.draft!.name, '鼠标2');
      expect(bot.draft!.needsPhoto, isTrue);
      expect(bot.current, isNull);
      await bot.turn('卧室');
      expect(bot.draft!.place, '卧室');
      expect(db.library.ordered, isEmpty);
      await bot.close();
    },
  );
}
