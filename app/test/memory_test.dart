import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoyi/assistant.dart';
import 'package:xiaoyi/cloud.dart';
import 'package:xiaoyi/memory.dart';
import 'package:xiaoyi/store.dart';
import 'support.dart';

void main() {
  late Directory dir;
  late MemoryStore db;
  late Assistant bot;
  final day = DateTime(2026, 12, 21, 11, 30);
  Memory one(String name) => db.library.named(name).single;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('xy-test-');
    db = await testStore(dir);
    bot = Assistant(db, Cloud(db));
  });
  tearDown(() async {
    await bot.close();
    await db.close();
    await dir.delete(recursive: true);
  });

  Future<File> photo() =>
      File('${dir.path}/xy-photo-${newId()}.jpg').writeAsBytes([1, 2, 3]);

  test(
    'photo, spoken location, name and description form just one record',
    () async {
      final tmp = await photo();
      final reply = bot.attach(tmp.path, localOnly: true);
      expect(reply.text, contains('放在哪里'));
      expect((await bot.turn('冰箱上')).text, contains('叫什么'));
      expect((await bot.turn('我的手机')).text, contains('保存'));
      await bot.turn('备注黑色的');
      expect(db.library.ordered, isEmpty);
      expect((await bot.turn('保存')).changed, isTrue);
      final item = one('手机');
      expect(item.place, '冰箱上');
      expect(item.private, isTrue);
      expect(item.notes, contains('黑色的'));
      expect(await db.file(item.photos.single).readAsBytes(), [1, 2, 3]);
      expect(bot.draft, isNull);
      await bot.turn('保存');
      expect(db.library.ordered, hasLength(1));
    },
  );

  test('a single spoken sentence can complete an unnamed photo', () async {
    bot.attach((await photo()).path);
    await bot.turn('这是转接头，放在书房蓝盒子里。');
    expect(bot.draft?.name, '转接头');
    expect(bot.draft?.place, '书房蓝盒子');
    await bot.turn('帮我保存吧');
    expect(one('转接头').photos, hasLength(1));
    expect(db.library.location(one('转接头')), '书房 › 蓝盒子');
    await db.undo();
    expect(db.library.ordered, isEmpty);
  });

  test(
    'a text-first item can be completed by voice or camera without duplicate notes',
    () async {
      expect((await bot.turn('你好')).text, startsWith('我在'));
      expect((await bot.turn('我的充电宝')).text, contains('放在哪里'));
      bot.attach((await photo()).path);
      await bot.turn('放在玄关第二个抽屉里');
      await bot.turn('记下');
      await bot.turn('补充一下白色的');
      expect(db.library.ordered.single.name, '充电宝');
      expect(db.library.ordered.single.place, '玄关第二个抽屉');
      expect(db.library.ordered.single.notes, '白色的');
      expect(one('充电宝').photos, hasLength(1));
    },
  );

  test(
    'exit discards photos, transcript and pronouns but preserves confirmed items',
    () async {
      await bot.turn('我的手机放在冰箱上');
      final tmp = await photo();
      bot.attach(tmp.path);
      await bot.turn('这是电脑');
      await bot.close();
      expect(bot.focus, isEmpty);
      expect(bot.draft, isNull);
      expect(await tmp.exists(), isFalse);
      bot = Assistant(db, Cloud(db));
      await bot.turn('放在桌上');
      expect(db.library.ordered.single.place, '冰箱上');
      expect((await bot.turn('手机在哪')).text, contains('冰箱上'));
    },
  );

  test(
    'explicit photo-only save and subsequent updates preserve the same photo',
    () async {
      bot.attach((await photo()).path);
      await bot.turn('只存照片');
      final id = bot.focus;
      expect(bot.current!.photos, hasLength(1));
      await bot.turn('这是手机，放在冰箱上');
      expect(db.library.ordered.single.id, id);
      expect(one('手机').place, '冰箱上');
    },
  );

  test(
    'late cloud response cannot create a note after leaving the conversation',
    () async {
      final job = Completer<Json>();
      final remote = Cloud(db, transport: (k, v) => job.future)
        ..key = 'fixture';
      await db.setOption('cloud', '1');
      bot = Assistant(db, remote);
      final request = bot.turn('下午和小林一起逛公园');
      bot.close();
      job.complete({
        'choices': [
          {
            'message': {'content': '{"title":"逛公园"}'},
          },
        ],
      });
      await request;
      expect(db.library.ordered, isEmpty);
    },
  );

  test('nested location snapshots, correction, undo and restart', () async {
    await bot.turn('我把充电宝放在书房蓝盒子里');
    expect(db.library.location(one('充电宝')), '书房 › 蓝盒子');
    await bot.turn('蓝盒子搬到卧室衣柜了');
    expect((await bot.turn('我的充电宝在哪儿？')).text, contains('卧室衣柜'));
    expect((await bot.turn('那它之前呢？')).text, contains('书房'));
    expect((await bot.turn('蓝盒子里还有什么？')).text, contains('充电宝'));
    await bot.turn('刚才说错了，是客厅');
    expect(db.library.location(one('充电宝')), '客厅 › 蓝盒子');
    expect(one('充电宝').history.length, 2);
    await db.undo();
    await db.close();
    db = await testStore(dir);
    expect(db.library.location(one('充电宝')), '卧室衣柜 › 蓝盒子');
    expect(db.library.search('蓝盒子').length, 2);
    expect(one('充电宝').history.first.path, '书房 › 蓝盒子');
  });

  test(
    'incomplete corrections do not write, movement and a correction differ',
    () async {
      await bot.turn('钥匙放在客厅');
      final revision = db.revision;
      expect((await bot.turn('钥匙')).clarify, isTrue);
      expect((await bot.turn('刚才说错了')).changed, isFalse);
      expect(db.revision, revision);
      await bot.turn('我刚把它拿到厨房');
      expect(one('钥匙').place, '厨房');
      await bot.turn('刚才说错了，是餐厅');
      expect(one('钥匙').place, '餐厅');
      expect(one('钥匙').history.map((s) => s.path), ['客厅', '餐厅']);
    },
  );

  test('a photo with no description can be placed later', () async {
    final photo = Memory(name: '照片记忆', raw: '', item: true, created: day);
    await db.save([photo]);
    bot.focus = photo.id;
    await bot.turn('放在书房蓝盒子里');
    expect(db.library.location(bot.current!), '书房 › 蓝盒子');
    expect(bot.focus, photo.id);
    await bot.turn('这是转接头，放在书房蓝盒子里');
    expect(one('转接头').id, photo.id);
    await bot.turn('蓝盒子搬到卧室衣柜了');
    expect(db.library.location(db.library.get(photo.id)!), '卧室衣柜 › 蓝盒子');
  });

  test(
    'cycles and deleting a populated container do not change any rows',
    () async {
      await bot.turn('钥匙放进蓝盒子');
      final before = db.backupData();
      await expectLater(
        db.save([one('蓝盒子').copy()..parent = one('钥匙').id]),
        throwsA(isA<MemoryError>()),
      );
      await expectLater(db.remove(one('蓝盒子').id), throwsA(isA<MemoryError>()));
      expect(db.backupData(), before);
    },
  );
  test('multi action and loans share a source and undo as a unit', () async {
    await bot.turn('充电宝放进蓝盒子了，耳机借给小王了');
    expect(one('耳机').borrower, '小王');
    expect(one('耳机').source, one('充电宝').source);
    await db.undo();
    expect(db.library.entries, isEmpty);
    await bot.turn('电钻放在工具箱里');
    await bot.turn('电钻借给小王了');
    expect((await bot.turn('电钻在哪')).text, contains('小王'));
    await bot.turn('还了');
    expect(db.library.location(one('电钻')), '待补位置');
    expect(one('电钻').history.first.path, '工具箱');
  });

  test(
    'questions, ambiguous names and explicit searches do not mutate storage',
    () async {
      await db.save([
        for (final place in ['公司', '玄关'])
          Memory(name: '钥匙', raw: '', item: true, created: day, place: place),
      ]);
      final before = db.backupData();
      final choices = await bot.turn('钥匙是不是在客厅？');
      expect(choices.choose, isTrue);
      await bot.turn('钥匙放在门口', queryOnly: true);
      expect((await bot.turn('钥匙放在书房')).choose, isTrue);
      expect(db.backupData(), before);
      await bot.turn('钥匙放在书房', chosen: choices.ids.last);
      expect(db.library.get(choices.ids.last)!.place, '书房');
      expect(db.library.get(choices.ids.first)!.place, '公司');
    },
  );

  test(
    'expense and event date come from source. Fix only the amount',
    () async {
      const raw = '今天和小王去吃火锅，花了 268 元，发现他不吃香菜。这家店叫海底捞，味道还不错。';
      await bot.turn(raw, clock: day);
      expect(db.library.ordered.single.cents, 26800);
      expect((await bot.turn('上次和小王吃火锅是什么时候？')).text, contains('2026-12-21'));
      expect((await bot.turn('那顿饭花了多少？')).text, contains('268 元'));
      expect((await bot.turn('请小王吃饭有什么忌口？')).text, contains('不吃香菜'));
      expect((await bot.turn('上次说味道不错的火锅店叫什么？')).text, contains('海底捞'));
      await bot.turn('刚才说错了，是 286 元');
      expect(db.library.ordered.single.raw, raw);
      expect(db.library.ordered.single.cents, 28600);
      expect(db.library.ordered.single.notes, contains('小王'));
      expect((await bot.turn('那顿饭花了多少？')).text, contains('286 元'));
      await db.undo();
      expect(db.library.ordered.single.cents, 26800);
      await bot.turn('上周六给车换了机油，花了 350 元', clock: day);
      expect(db.library.search('机油', date: DateTime(2026, 12, 19)).length, 1);
      expect((await bot.turn('上次保养花了多少')).text, contains('350 元'));
    },
  );

  test(
    'restore validates filenames and images, keeps original data on failure',
    () async {
      final name = '${newId()}.jpg';
      await db.file(name).writeAsBytes([1, 2, 3]);
      await db.save([
        Memory(name: '照片记忆', item: true, raw: '', created: day, photos: [name]),
      ]);
      await db.setOption('speak', '0');
      final backup = db.backupData();
      expect(backup, isNot(contains('speak')));
      await bot.turn('第二条记录');
      await expectLater(db.restore(backup, dir), throwsA(isA<MemoryError>()));
      await expectLater(
        db.restore(backup.replaceAll(name, '../test.db'), dir),
        throwsA(isA<MemoryError>()),
      );
      expect(db.library.ordered, hasLength(2));
      await db.restore(backup, db.media);
      final newName = db.library.ordered.single.photos.single;
      expect(newName, isNot(name));
      expect(await db.file(newName).readAsBytes(), [1, 2, 3]);
      expect(db.canUndo, isFalse);
    },
  );

  test(
    'no implicit cloud traffic, private content, budget and network fallback',
    () async {
      final calls = <String>[];
      final cloud = Cloud(
        db,
        transport: (k, j) async {
          calls.add(jsonEncode(j));
          if (calls.length == 2) throw const SocketException('offline');
          return {
            'usage': {'prompt_tokens': 1000, 'completion_tokens': 100},
            'choices': [
              {
                'message': {
                  'content': jsonEncode({'title': '见朋友', 'notes': '和小王见面'}),
                },
              },
            ],
          };
        },
      )..key = 'fixture';
      bot = Assistant(db, cloud);
      await bot.turn('禁用时的日记');
      await db.setOption('cloud', '1');
      await bot.turn('这是私人内容', localOnly: true);
      await expectLater(
        cloud.identify([1], localOnly: true),
        throwsA(isA<MemoryError>()),
      );
      db.library.search('私人内容');
      expect(calls, isEmpty);
      await bot.turn('和小王见面');
      expect(calls.single, isNot(contains('私人内容')));
      expect(cloud.cost, closeTo(.0004, .000001));
      expect(cloud.calls, 1);
      expect((await bot.turn('断网的笔记')).failed, isTrue);
      expect(bot.current!.pending, isTrue);
      await db.setOption('budget', '0.0001');
      expect(cloud.paused, isTrue);
      await bot.turn('超预算的笔记');
      expect(calls.length, 2);
      expect(db.backupData(), isNot(contains('fixture')));
    },
  );

  test(
    'late model response cannot overwrite an edit or a cancelled request',
    () async {
      final pending = Completer<Json>();
      final cloud = Cloud(db, transport: (k, b) => pending.future)
        ..key = 'fixture';
      bot = Assistant(db, cloud);
      await db.setOption('cloud', '1');
      final result = bot.turn('和小李吃饭');
      await db.save([Memory(name: '编辑', raw: '', created: day)]);
      pending.complete({
        'choices': [
          {
            'message': {'content': '{"title":"聚会"}'},
          },
        ],
      });
      await result;
      expect(db.library.ordered.single.name, '编辑');
    },
  );
}
