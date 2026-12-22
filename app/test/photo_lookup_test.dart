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
  late Cloud cloud;
  late File query;
  late List<Json> requests;
  late Map<String, double> similarities;
  late int previews, scans;
  final first = '${newId()}.jpg', second = '${newId()}.jpg';
  final day = DateTime(2026, 12, 21, 11, 30);

  Memory item(
    String name, {
    String place = '',
    List<String> photos = const [],
    String aliases = '',
  }) => Memory(
    name: name,
    raw: '',
    item: true,
    created: day,
    place: place,
    aliases: aliases,
    photos: photos.toList(),
  );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('xy-lookup-');
    db = await testStore(dir);
    requests = [];
    similarities = {};
    previews = scans = 0;
    query = await File(
      '${dir.path}/xy-photo-${newId()}.jpg',
    ).writeAsBytes([1, 2, 3]);
    cloud = Cloud(
      db,
      transport: (key, body) async {
        requests.add(body);
        return {
          'choices': [
            {
              'message': {
                'content': jsonEncode({
                  'name': 'USB-C 转接器',
                  'aliases': ['Type-C 转接头', '转接头'],
                  'use': '连接设备',
                  'place': '虚构的位置',
                }),
              },
            },
          ],
        };
      },
    )..key = 'test-only';
    bot = Assistant(
      db,
      cloud,
      comparePhotos: (path, photos) async {
        scans++;
        expect(path, query.path);
        return {for (final name in photos) name: similarities[name] ?? 0};
      },
      requestPreview: (path, finding) async {
        previews++;
        expect(path, query.path);
        return [7, 8, 9];
      },
    );
  });
  tearDown(() async {
    await bot.close();
    await db.close();
    await dir.delete(recursive: true);
  });

  test('detects location questions before identification and drafting', () {
    for (final q in [
      '我这个东西放在哪里了吗',
      '这个东西我之前放在哪里了？',
      '这是什么，原来放哪儿了',
      '它 在 哪',
      '上次我把它放哪了',
      '这个放到什么地方了',
      '找位置',
    ]) {
      expect(photoIntent(q), PhotoIntent.locate, reason: q);
    }
    expect(photoIntent('这是什么？'), PhotoIntent.identify);
    expect(photoIntent('这是手机，准备放在冰箱上'), PhotoIntent.other);
  });

  test(
    'closest saved photo and latest container position, then previous position',
    () async {
      final box = item('蓝盒子', place: '书房');
      final row = item('转接头', photos: [first, second])..parent = box.id;
      await db.save([box, row], at: day);
      await db.save([
        box..place = '卧室衣柜',
      ], at: day.add(const Duration(days: 1)));
      final revision = db.revision;
      similarities = {first: .78, second: .98};
      await db.setOption('cloud', '1');
      bot.attach(query.path);
      final answer = await bot.turn('这个东西我之前放在哪里了？');
      expect(answer.text, contains('转接头上次记录在卧室衣柜 › 蓝盒子'));
      expect(answer.photoMatches, {row.id: second});
      expect((await bot.turn('那它以前呢')).text, contains('书房 › 蓝盒子'));
      await bot.turn('保存');
      expect(db.revision, revision);
      expect(scans, 1);
      expect(previews, 0);
      await bot.close();
      expect(await query.exists(), isFalse);
      expect(bot.draft, isNull);
    },
  );

  test(
    'two images require an explicit choice and do not run another search',
    () async {
      final a = item('照片记忆', photos: [first]);
      final b = item('耳机', photos: [second])..borrower = '小林';
      await db.save([a, b]);
      similarities = {first: .99, second: .95};
      bot.attach(query.path);
      final multi = await bot.turn('上次放哪了？');
      expect(multi.choose, isTrue);
      expect(multi.ids, [a.id, b.id]);
      expect(bot.focus, isEmpty);
      expect((await bot.turn('第九个')).ids, isEmpty);
      expect((await bot.turn('第二个')).text, contains('借给了小林'));
      expect(bot.focus, b.id);
      expect(scans, 1);
      expect(requests, isEmpty);
    },
  );

  test(
    'a weak single match asks for confirmation, missing location stays missing',
    () async {
      final a = item('照片记忆', photos: [first]);
      await db.save([a]);
      similarities = {first: .72};
      bot.attach(query.path);
      expect((await bot.turn('找位置')).choose, isTrue);
      expect(bot.focus, isEmpty);
      final answer = await bot.turn('确认');
      expect(answer.text, contains('还没记录'));
      expect(answer.ids, [a.id]);
    },
  );

  test(
    'unrelated photo and bare spoken alias find only an item, never notes',
    () async {
      final row = item(
        '小白',
        aliases: '移动电源,旅行电池',
        place: '行李箱',
        photos: [first],
      );
      final unrelated = Memory(
        name: '充电宝',
        raw: '我的日记',
        created: day,
        photos: [second],
      );
      await db.save([row, unrelated]);
      final revision = db.revision;
      similarities = {first: .2, second: .99};
      bot.focus = row.id;
      bot.attach(query.path);
      expect((await bot.turn('这东西放哪了')).ids, isEmpty);
      expect(bot.focus, isEmpty);
      expect((await bot.turn('充电宝')).text, contains('行李箱'));
      expect(scans, 1);
      await bot.turn('保存');
      expect(db.revision, revision);
      await bot.turn('结束找物');
      expect(bot.draft, isNull);
      expect(await query.exists(), isFalse);
    },
  );

  test('returning to recording retains the original photo and draft', () async {
    bot.attach(query.path);
    await bot.turn('这是手机');
    expect((await bot.turn('它在哪里')).text, contains('还没有物品'));
    await bot.turn('改为记录');
    expect(bot.draft?.search, isNull);
    await bot.turn('在冰箱上');
    await bot.turn('保存');
    final row = db.library.ordered.single;
    expect(row.name, '手机');
    expect(row.place, '冰箱上');
    expect(row.photos, hasLength(1));
  });

  test(
    'one consented thumbnail can locate text-only records, never model places',
    () async {
      await db.setOption('cloud', '1');
      final item1 = item('显示器配件', place: '书房蓝盒子', aliases: 'USB‑C转接头');
      await db.save([item1]);
      bot.attach(query.path);
      final answer = await bot.turn('这个东西我之前放在哪里了');
      expect(answer.text, contains('书房蓝盒子'));
      expect(answer.text, isNot(contains('虚构')));
      expect(answer.ids, [item1.id]);
      expect(previews, 1);
      expect(requests, hasLength(1));
      final serialized = jsonEncode(requests.single);
      expect(serialized, contains(base64Encode([7, 8, 9])));
      for (final private in ['书房', '显示器配件', item1.id, query.path, '我之前放在哪里了']) {
        expect(serialized, isNot(contains(private)));
      }
      expect((await bot.turn('这是什么')).text, contains('USB-C 转接器'));
      expect(requests, hasLength(1));
      expect(db.library.ordered, hasLength(1));
    },
  );

  test(
    'identify then find using aliases without a second request or upload',
    () async {
      await db.setOption('cloud', '1');
      final a = item('转接头', place: '玄关');
      final b = item('转接头', place: '厨房');
      await db.save([a, b]);
      bot.attach(query.path);
      expect((await bot.turn('这是什么')).text, contains('连接设备'));
      final matches = await bot.turn('它放在哪里');
      expect(matches.choose, isTrue);
      expect((await bot.turn('第二个', chosen: b.id)).text, contains('厨房'));
      expect(previews, 1);
      expect(requests, hasLength(1));
    },
  );

  test('only-local and exhausted budget avoid all upload prompts', () async {
    await db.setOption('cloud', '1');
    await db.save([item('适配器')]);
    bot.attach(query.path, localOnly: true);
    expect((await bot.turn('是什么')).text, contains('本机'));
    await bot.turn('放在哪了');
    await bot.turn('改为记录');
    bot.draft!.local = false;
    await db.setOption('budget', '0');
    expect((await bot.turn('放在哪了')).ids, isEmpty);
    expect(previews, 0);
    expect(requests, isEmpty);
  });

  test(
    'a failed or declined request stays read-only and supports local follow-up',
    () async {
      await db.setOption('cloud', '1');
      final row = item('相机', place: '桌上');
      await db.save([row]);
      final version = db.revision;
      for (final denied in [true, false]) {
        final failed = Cloud(
          db,
          transport: (key, body) async {
            requests.add(body);
            throw const SocketException('offline');
          },
        )..key = 'test-only';
        bot = Assistant(
          db,
          failed,
          requestPreview: (path, finding) async => denied ? null : [2],
        );
        final file = await File('${dir.path}/xy-photo-${newId()}.jpg').create();
        bot.attach(file.path);
        expect((await bot.turn('我这个东西放在哪里了吗')).ids, isEmpty);
        expect((await bot.turn('相机')).text, contains('桌上'));
        await bot.close();
      }
      expect(requests, hasLength(1));
      expect(db.revision, version);
    },
  );

  test('cannot use a stale candidate after the library changes', () async {
    final row = item('相机', place: '桌上', photos: [first]);
    await db.save([row]);
    similarities = {first: .77};
    bot.attach(query.path);
    await bot.turn('找位置');
    await db.save([row..place = '别处']);
    expect((await bot.turn('第一个', chosen: row.id)).ids, isEmpty);
    expect(bot.focus, isEmpty);
    expect((await bot.turn('找位置')).choose, isTrue);
    expect((await bot.turn('第一个')).text, contains('别处'));
  });

  test(
    'leaving while scanning drops late results and skips the network',
    () async {
      final wait = Completer<Map<String, double>>();
      bot = Assistant(
        db,
        cloud,
        comparePhotos: (path, names) => wait.future,
        requestPreview: (path, finding) async {
          previews++;
          return [3];
        },
      );
      await db.setOption('cloud', '1');
      await db.save([
        item('手机', photos: [first]),
      ]);
      bot.attach(query.path);
      final future = bot.turn('在哪里');
      await bot.close();
      wait.complete({first: .96});
      expect((await future).ids, isEmpty);
      expect(bot.focus, isEmpty);
      expect(previews, 0);
      expect(requests, isEmpty);
      expect(await query.exists(), isFalse);
    },
  );

  test(
    'find by spoken name includes exact, partial and alternate names, then chooses without a write',
    () async {
      final a = item('耳机', place: '在抽屉里', photos: [first]);
      final b = item('蓝牙耳机', place: '书架', photos: [second]);
      final c = item('旅行套装', aliases: '运动耳机', place: '柜子');
      await db.save([a, b, c]);
      final revision = db.revision;
      final r = await bot.turn('我的耳机在哪里？');
      expect(r.itemResult, isTrue);
      expect(r.choose, isTrue);
      expect(r.ids.first, a.id);
      expect(r.ids, unorderedEquals([a.id, b.id, c.id]));
      expect((await bot.turn('第九个')).choose, isTrue);
      final selected = await bot.turn('第一个。');
      expect(selected.text, '耳机上次记录在抽屉里。');
      expect(selected.ids, [a.id]);
      expect(bot.current?.photos, [first]);
      expect(bot.current?.place, '在抽屉里');
      expect((await bot.turn('蓝牙耳机在哪里？')).ids, [b.id]);
      expect(db.revision, revision);
      expect(scans, 0);
      expect(requests, isEmpty);
    },
  );

  test('numbered selection expires when the saved records change', () async {
    await db.save([item('白色耳机'), item('耳机')]);
    expect((await bot.turn('我的耳机在哪里？')).choose, isTrue);
    await db.save([item('新耳机')]);
    expect((await bot.turn('第二个')).text, contains('记录已更新'));
    expect(bot.current, isNull);
  });

  test(
    'uncertain visual matches show up to three best photos for confirmation',
    () async {
      final files = List.generate(5, (_) => '${newId()}.jpg');
      final items = [
        for (final file in files) item('小物', place: '抽屉里', photos: [file]),
      ];
      await db.save(items);
      final revision = db.revision;
      similarities = Map.fromIterables(files, [.60, .57, .65, .64, .54]);
      bot.attach(query.path);
      final r = await bot.turn('找位置');
      expect(r.choose, isTrue);
      expect(r.text, contains('请核对照片'));
      expect(r.text, isNot(contains('抽屉里')));
      expect(r.ids, [items[2].id, items[3].id, items[0].id]);
      expect(bot.focus, isEmpty);
      expect((await bot.turn('第二个')).ids, [items[3].id]);
      expect(db.revision, revision);
      expect(scans, 1);
    },
  );

  test(
    'one weak candidate requires confirmation and unrelated photographs stay hidden',
    () async {
      final a = item('收纳袋', place: '衣柜', photos: [first]);
      final b = item('移动电源', photos: [second]);
      await db.save([a, b]);
      similarities = {first: .55, second: .54};
      bot.attach(query.path);
      final r = await bot.turn('找位置');
      expect(r.ids, [a.id]);
      expect(r.choose, isTrue);
      expect(bot.focus, isEmpty);
      expect((await bot.turn('确认')).text, contains('衣柜'));
    },
  );

  test(
    'move after finding by image keeps original photos and discards the search file',
    () async {
      final original = item('鼠标', place: '床头', photos: [first, second]);
      await db.save([original]);
      similarities = {first: .99, second: .68};
      bot.attach(query.path);
      expect((await bot.turn('这个东西放在哪里了')).ids, [original.id]);
      final changed = await bot.turn('把它移到书房', spokenInput: true);
      expect(changed.changed, isTrue, reason: changed.text);
      expect(bot.current!.id, original.id);
      expect(db.library.get(original.id)!.place, '书房');
      expect(db.library.get(original.id)!.photos, [first, second]);
      expect(await query.exists(), isFalse);
      expect(bot.draft, isNull);
      expect(requests, isEmpty);
    },
  );
}
