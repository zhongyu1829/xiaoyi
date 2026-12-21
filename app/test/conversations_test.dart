import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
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
}
