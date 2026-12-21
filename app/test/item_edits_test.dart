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
  late List<Json> calls;
  late List<Json> replies;

  Future<String> photo() async {
    final file = File('${dir.path}/xy-photo-${newId()}.jpg');
    await file.writeAsBytes([1, 2, 3]);
    return file.path;
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('xy-rename-');
    db = await testStore(dir);
    calls = [];
    replies = [];
    cloud = Cloud(
      db,
      transport: (_, body) async {
        calls.add(body);
        if (replies.isEmpty) throw const SocketException('offline');
        return {
          'choices': [
            {
              'message': {'content': jsonEncode(replies.removeAt(0))},
            },
          ],
        };
      },
    )..key = 'fixture';
    bot = Assistant(db, cloud);
  });
  tearDown(() async {
    await bot.close();
    await db.close();
    await dir.delete(recursive: true);
  });

  test(
    'photo draft takes the actual name, corrects and undoes without saving',
    () async {
      final path = await photo();
      bot.attach(path);
      await bot.turn('他的名字叫鼠标2。');
      expect(bot.draft!.name, '鼠标2');
      expect(bot.draft!.place, isEmpty);
      await bot.turn('不对，是鼠标3');
      expect(bot.draft!.name, '鼠标3');
      expect(bot.draft!.place, isEmpty);
      await bot.turn('撤销改名');
      expect(bot.draft!.name, '鼠标2');
      await bot.turn('放在抽屉里');
      await bot.turn('备注黑色的');
      await bot.turn('它的名字叫鼠标3');
      expect(bot.draft!.name, '鼠标3');
      expect(bot.draft!.place, '抽屉');
      expect(bot.draft!.notes, '黑色的');
      expect(bot.draft!.photos, [path]);
      expect(db.library.ordered, isEmpty);
      await bot.turn('保存');
      expect(bot.current!.name, '鼠标3');
      expect(bot.current!.place, '抽屉');
      expect(await db.file(bot.current!.photos.single).readAsBytes(), [
        1,
        2,
        3,
      ]);
      expect(calls, isEmpty);
    },
  );

  test(
    'photo only save and name correction target the original object',
    () async {
      bot.attach(await photo());
      await bot.turn('只存照片');
      final initial = bot.current!;
      await bot.turn('它的名字叫鼠标2');
      expect(bot.current!.name, '鼠标2');
      expect(bot.current!.place, isEmpty);
      await bot.turn('不对，是鼠标3');
      expect(bot.current!.name, '鼠标3');
      expect(bot.current!.place, isEmpty);
      expect(bot.current!.id, initial.id);
      expect(bot.current!.photos, initial.photos);
      expect(bot.current!.history.length, initial.history.length);
      await bot.turn('撤销');
      expect(bot.current!.name, '鼠标2');
      await bot.turn('放在桌上');
      expect(bot.current!.place, '桌上');
      expect(db.library.ordered, hasLength(1));
    },
  );

  test(
    'saved rename leaves notes, loans, containers and history intact',
    () async {
      final box = Memory(
        name: '工具箱',
        item: true,
        raw: '',
        created: DateTime.now(),
        place: '卧室',
      );
      final item = Memory(
        name: '鼠标',
        item: true,
        raw: '原始记录',
        created: DateTime.now(),
        parent: box.id,
        notes: '蓝色',
        aliases: '备用鼠标',
        borrower: '同事',
        photos: ['${newId()}.jpg'],
      );
      await db.save([box, item]);
      final before = db.library.get(item.id)!.toJson();
      final r = await bot.turn('请把鼠标改名为鼠标2');
      expect(r.changed, isTrue);
      expect(bot.current!.name, '鼠标2');
      await bot.turn('不对，是鼠标3');
      final after = bot.current!.toJson();
      for (final key in before.keys.where(
        (k) => k != 'name' && k != 'updated',
      )) {
        expect(after[key], before[key], reason: key);
      }
      expect(after['name'], '鼠标3');
      await db.undo();
      expect(db.library.get(item.id)!.name, '鼠标2');
    },
  );

  Memory item(String name, {String place = '抽屉', bool private = false}) =>
      Memory(
        name: name,
        item: true,
        created: DateTime.now(),
        raw: '原始测试文字',
        notes: '原始备注',
        place: place,
        private: private,
      );
  Future<void> smart() async {
    await db.setOption('mode', 'smart');
    await db.setOption('cloud', '1');
  }

  test(
    'offline speech keeps a homophone pending until confirmation or correction',
    () async {
      bot.attach(await photo());
      final prompt = await bot.turn('他的名字叫鼠标而', spokenInput: true);
      expect(prompt.proposedName, '鼠标2');
      expect(bot.draft!.name, isEmpty);
      expect(bot.draft!.place, isEmpty);
      await bot.turn('不对是鼠标三', spokenInput: true);
      expect(bot.draft!.name, '鼠标3');
      await bot.turn('他的名字叫鼠标而', spokenInput: true);
      await bot.turn('取消');
      expect(bot.draft!.name, '鼠标3');
      await bot.turn('他的名字叫鼠标而', spokenInput: true);
      await bot.turn('确认');
      expect(bot.draft!.name, '鼠标2');
      await bot.turn('不对，是鼠标三。', spokenInput: true);
      expect(bot.draft!.name, '鼠标3');
      await bot.turn('他的名字叫鼠标二');
      expect(bot.draft!.name, '鼠标二');
      expect(bot.draft!.place, isEmpty);
      expect(calls, isEmpty);
    },
  );

  test(
    'undo name never undoes creation, a later move or another write',
    () async {
      bot.attach(await photo());
      await bot.turn('它的名字叫鼠标二', spokenInput: true);
      expect(bot.draft!.name, '鼠标2');
      await bot.turn('保存');
      final id = bot.focus;
      expect((await bot.turn('撤销改名')).text, contains('没有'));
      expect(db.library.get(id)!.name, '鼠标2');
      await bot.turn('不对，是鼠标3');
      expect(bot.current!.name, '鼠标3');
      await bot.turn('放在桌上');
      await bot.turn('撤销改名');
      expect(bot.current!.place, '桌上');
      await bot.turn('改名为鼠标4');
      await db.save([item('另一件')]);
      await bot.turn('撤销');
      expect(db.library.ordered, hasLength(2));
      expect(bot.current!.name, '鼠标4');
    },
  );

  test(
    'several matches need a specific choice and recheck the revision',
    () async {
      final a = item('鼠标'), b = item('蓝牙鼠标', place: '书架');
      await db.save([a, b]);
      final first = await bot.turn('把鼠标改名为鼠标2');
      expect(first.choose, isTrue);
      expect(first.ids, unorderedEquals([a.id, b.id]));
      final version = db.revision;
      await bot.turn('确认');
      await bot.turn('第三个');
      expect(db.revision, version);
      await bot.turn('第二个');
      expect(bot.current!.id, first.ids.last);
      expect(bot.current!.name, '鼠标2');
      expect(bot.current!.place, first.ids.last == a.id ? a.place : b.place);
      expect(db.library.get(first.ids.first)!.name, isNot('鼠标2'));
      await bot.turn('把鼠标改名为鼠标3');
      await db.save([item('台灯')]);
      final stale = await bot.turn('第一个');
      expect(stale.changed, isFalse);
      expect(stale.text, contains('变化'));
      final current = db.revision;
      await bot.turn('把鼠标改名为鼠标3');
      await bot.turn('第二个？');
      expect(db.revision, current);
    },
  );

  test(
    'unclear field, unrelated question and negation leave name and location alone',
    () async {
      await bot.turn('鼠标放在抽屉里');
      final rev = db.revision;
      for (final text in [
        '不对，是鼠标3',
        '不要把鼠标改名为鼠标2',
        '把它改成鼠标3',
        '它的名字叫鼠标2吗？',
        '名字改成',
        '不对',
      ]) {
        await bot.turn(text);
        expect(db.revision, rev, reason: text);
      }
      await bot.turn('鼠标在哪');
      await bot.turn('不对，是鼠标3');
      expect(db.revision, rev);
      await bot.turn('它的名字叫鼠标2');
      await bot.turn('不对，是在床头柜');
      expect(bot.current!.name, '鼠标2');
      expect(bot.current!.place, '抽屉');
      await bot.turn('位置改成床头柜');
      expect(bot.current!.name, '鼠标2');
      expect(bot.current!.place, '床头柜');
    },
  );

  test(
    'name-only editor treats its input literally even for a command',
    () async {
      bot.attach(await photo());
      await bot.turn('位置改成书房');
      await bot.correctName('放在卧室', localOnly: false);
      expect(bot.draft!.place, '书房');
      expect(bot.draft!.name, '放在卧室');
      await bot.turn('保存');
      await smart();
      await bot.correctName('找位置', localOnly: false);
      expect(bot.current!.name, '找位置');
      expect(bot.current!.place, '书房');
      expect(calls, isEmpty);
    },
  );

  test(
    'renaming a container changes the visible path without a move',
    () async {
      final box = item('纸盒', place: '书房');
      final child = item('鼠标', place: '')..parent = box.id;
      await db.save([box, child]);
      final before = db.library.get(child.id)!.toJson();
      await bot.turn('把纸盒改名为配件盒');
      expect(db.library.location(db.library.get(child.id)!), contains('配件盒'));
      expect(db.library.get(child.id)!.toJson(), before);
    },
  );

  test('economy skips the model for explicit edits even with a key', () async {
    await db.setOption('cloud', '1');
    expect(db.mode, AssistantMode.economy);
    bot.attach(await photo());
    await bot.turn('他的名字叫鼠标2');
    await bot.turn('不对，是鼠标3');
    await bot.turn('保存');
    await bot.turn('改名为我的鼠标');
    expect(bot.current!.name, '我的鼠标');
    expect(calls, isEmpty);
  });

  test(
    'smart uses one request, minimal fields, local target and literal digits',
    () async {
      await smart();
      final row = item('鼠标', place: '未公开的位置')..photos = ['${newId()}.jpg'];
      await db.save([row, item('其它物品')]);
      bot.afterEditor(row);
      replies.addAll([
        {
          'operation': 'set_location',
          'changes': {'place': '鼠标2'},
        },
        {
          'operation': 'rename',
          'changes': {'name': '鼠标'},
        },
      ]);
      await bot.turn('他的名字叫鼠标2');
      expect(calls.single['model'], AiModel.flash.id);
      expect(bot.current!.name, '鼠标2');
      await db.setOption('understanding', AiModel.plus.id);
      await bot.turn('不对，是鼠标3');
      expect(calls, hasLength(2));
      expect(calls.last['model'], AiModel.plus.id);
      final payload = jsonDecode(calls.last['messages'][1]['content']);
      expect(payload, {
        'text': '不对，是鼠标3',
        'item': {'draft': false, 'name': '鼠标2', 'hasPlace': true},
        'lastField': 'name',
      });
      for (final s in [
        row.id,
        row.raw,
        row.place,
        row.notes,
        row.photos.single,
        '其它物品',
      ]) {
        expect(jsonEncode(calls), isNot(contains(s)));
      }
      expect(bot.current!.id, row.id);
      expect(bot.current!.name, '鼠标3');
      expect(bot.current!.place, row.place);
      expect(bot.current!.notes, row.notes);
      await bot.turn('撤销');
      expect(calls, hasLength(2));
    },
  );

  test(
    'smart validates one field, confirms a suggested name, falls back without retry',
    () async {
      await smart();
      bot.attach(await photo());
      replies.addAll([
        {
          'operation': 'rename',
          'changes': {'name': '小灰', 'place': '书房'},
        },
        {
          'operation': 'rename',
          'changes': {'name': '小白'},
        },
        {
          'operation': 'rename',
          'changes': {'name': '小灰'},
        },
        {
          'operation': 'append_note',
          'changes': {'notes': '灰色'},
        },
        {
          'operation': 'set_location',
          'changes': {'place': '客厅的书架'},
        },
      ]);
      for (int i = 0; i < 2; i++) {
        final invalid = await bot.turn('以后管它叫小灰');
        expect(invalid.proposedName, isNull);
        expect(bot.draft!.name, isEmpty);
        expect(bot.draft!.place, isEmpty);
      }
      final reply = await bot.turn('以后管它叫小灰');
      expect(reply.proposedName, '小灰');
      expect(bot.draft!.name, isEmpty);
      await bot.turn('确认');
      expect(bot.draft!.name, '小灰');
      expect(calls, hasLength(3));
      await bot.turn('特点是灰色');
      await bot.turn('我打算搁在客厅的书架');
      expect(bot.draft!.notes, '灰色');
      expect(bot.draft!.place, '客厅的书架');
      await bot.turn('名字改成鼠标2');
      expect(bot.draft!.name, '鼠标2');
      expect(bot.draft!.place, '客厅的书架');
      expect(calls, hasLength(6));
      await db.setOption('budget', '0');
      await bot.turn('不对，是鼠标3');
      expect(bot.draft!.name, '鼠标3');
      expect(calls, hasLength(6));
    },
  );

  test(
    'smart combines understanding and answer, honours Plus and local choice',
    () async {
      await smart();
      expect(cloud.answering, AiModel.flash);
      await db.setOption('answering', AiModel.plus.id);
      replies.add({'chat': true, 'answer': '按使用频率整理。'});
      final answer = await bot.turn('给我一些收纳建议好吗？');
      expect(answer.text, '按使用频率整理。');
      expect(calls.single['model'], AiModel.plus.id);
      await db.setOption('answering', 'local');
      replies.add({'chat': true, 'answer': '云端回答'});
      expect((await bot.turn('整理工具有什么妙招吗？')).text, isNot('云端回答'));
      expect(calls, hasLength(2));
      expect(db.library.ordered, isEmpty);
    },
  );

  test(
    'offline, privacy and local sessions suppress text, photo and edit calls',
    () async {
      await smart();
      await db.setOption('mode', 'offline');
      expect(cloud.configured, isTrue);
      expect(cloud.enabled, isFalse);
      await bot.turn('你好');
      await bot.turn('鼠标放在书房');
      await bot.turn('它的名字叫鼠标2');
      await bot.turn('鼠标2在哪里');
      await expectLater(
        cloud.describe([1, 2], localOnly: false),
        throwsA(isA<MemoryError>()),
      );
      await db.setOption('mode', 'smart');
      expect(cloud.enabled, isTrue);
      await bot.turn('改名为鼠标3', localOnly: true);
      await bot.turn('不对，是鼠标4');
      expect(bot.current!.private, isTrue);
      expect(bot.current!.name, '鼠标4');
      await db.setOption('privacy', '1');
      bot.attach(await photo());
      await bot.turn('他的名字叫鼠标2');
      await db.setOption('privacy', '0');
      await bot.turn('不对，是鼠标3');
      expect(bot.draft!.name, '鼠标3');
      expect(calls, isEmpty);
    },
  );

  test('late smart results cannot mutate the next draft', () async {
    await smart();
    final started = Completer<void>(), result = Completer<Json>();
    bot = Assistant(
      db,
      Cloud(
        db,
        transport: (_, body) {
          started.complete();
          return result.future;
        },
      )..key = 'fixture',
    );
    bot.attach(await photo());
    final pending = bot.turn('名字改成鼠标2');
    await started.future;
    await bot.close();
    result.complete({
      'choices': [
        {
          'message': {'content': '{}'},
        },
      ],
    });
    expect((await pending).changed, isFalse);
    expect(db.library.ordered, isEmpty);
  });

  test(
    'a bare replacement device name never becomes the missing place',
    () async {
      bot.attach(await photo());
      await bot.turn('他的名字叫鼠标2');
      await bot.turn('不对');
      final offer = await bot.turn('鼠标三', spokenInput: true);
      expect(offer.proposedName, '鼠标3');
      expect(bot.draft!.name, '鼠标2');
      expect(bot.draft!.place, isEmpty);
      await bot.turn('是的');
      expect(bot.draft!.name, '鼠标3');
      await bot.turn('保存');
      expect((await bot.turn('鼠标4')).proposedName, '鼠标4');
      expect(bot.current!.place, isEmpty);
      await bot.turn('取消');
      expect(bot.current!.name, '鼠标3');
    },
  );

  test(
    'name and location in the same photo turn still set both explicitly',
    () async {
      bot.attach(await photo());
      await bot.turn('它的名字叫鼠标2，放在抽屉里');
      expect(bot.draft!.name, '鼠标2');
      expect(bot.draft!.place, '抽屉');
      await bot.turn('不对，是鼠标3');
      expect(bot.draft!.name, '鼠标2');
      expect(bot.draft!.place, '抽屉');
      await bot.turn('名字改成鼠标3');
      expect(bot.draft!.name, '鼠标3');
      expect(bot.draft!.place, '抽屉');
    },
  );

  test(
    'model clarification, cancellation and a private parent prevent accidental edits',
    () async {
      await smart();
      replies.add({'operation': 'clarify', 'changes': {}});
      bot.attach(await photo());
      await bot.turn('就是刚才那样');
      expect(bot.draft!.place, isEmpty);
      expect(bot.draft!.notes, isEmpty);
      await bot.turn('取消');
      final box = item('旅行箱', private: true);
      final child = item('鼠标', place: '')..parent = box.id;
      await db.save([box, child]);
      await bot.turn('把鼠标的名字改成鼠标2');
      expect(bot.current!.name, '鼠标2');
      expect(bot.current!.parent, box.id);
      expect(calls, hasLength(1));
    },
  );
}
