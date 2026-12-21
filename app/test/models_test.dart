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
  late List<Json> requests;
  late List<Json> results;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('xy-models-');
    db = await testStore(dir);
    requests = [];
    results = [];
    cloud = Cloud(
      db,
      transport: (key, body) async {
        requests.add(body);
        if (results.isEmpty) throw const SocketException('offline');
        return {
          'usage': {'prompt_tokens': 1000, 'completion_tokens': 100},
          'choices': [
            {
              'message': {'content': jsonEncode(results.removeAt(0))},
            },
          ],
        };
      },
    )..key = 'fixture';
    bot = Assistant(db, cloud);
    await db.setOption('cloud', '1');
  });
  tearDown(() async {
    await bot.close();
    await db.close();
    await dir.delete(recursive: true);
  });
  test(
    'answer model is opt-in, separate from understanding and vision',
    () async {
      expect(cloud.understanding, AiModel.flash);
      expect(cloud.answering, isNull);
      await bot.turn('你好');
      expect(requests, isEmpty);
      await db.setOption('answering', AiModel.plus.id);
      results = [
        {'chat': true},
        {'answer': '先按使用频率分组，常用的放在外层。'},
        {'name': '数据线'},
      ];
      final reply = await bot.turn('给我一些收纳建议好吗？');
      expect(reply.text, contains('使用频率'));
      expect(db.library.ordered, isEmpty);
      expect(requests.map((e) => e['model']), [
        AiModel.flash.id,
        AiModel.plus.id,
      ]);
      expect(cloud.cost, closeTo(.0004 + .00128, .0000001));
      await cloud.describe([1, 2], localOnly: false);
      expect(requests.last['model'], AiModel.flash.id);
      await db.setOption('understanding', AiModel.plus.id);
      await db.setOption('answering', 'local');
      results = [
        {
          'query': ['眼镜'],
        },
      ];
      await cloud.understand('平时看书戴的东西', localOnly: false);
      expect(requests.last['model'], AiModel.plus.id);
      expect(cloud.answering, isNull);
    },
  );
  test(
    'location templates use local values and reject invented locations',
    () async {
      await bot.turn('手机放在冰箱上');
      final before = db.revision;
      await db.setOption('answering', AiModel.flash.id);
      results = [
        {'answer': '我记得，{物品}放在{位置}。'},
        {'answer': '你把手机放进卧室了。'},
      ];
      final r = await bot.turn('手机在哪');
      expect(r.text, '我记得，手机放在冰箱上。');
      expect(jsonEncode(requests), isNot(contains('冰箱上')));
      expect((await bot.turn('手机放哪了')).text, contains('冰箱上'));
      expect((await bot.turn('手机在哪')).text, contains('冰箱上'));
      expect(db.revision, before);
      expect(requests, hasLength(3));
    },
  );
  test(
    'private record, session and global privacy bypass both models',
    () async {
      await db.setOption('answering', AiModel.plus.id);
      await bot.turn('钥匙放在书桌上', localOnly: true);
      expect((await bot.turn('钥匙在哪')).text, contains('书桌上'));
      await bot.turn('你好', localOnly: true);
      await db.setOption('privacy', '1');
      await bot.turn('你好');
      await bot.turn('今天买了些好吃的');
      expect(db.library.ordered.every((x) => x.private), isTrue);
      expect(cloud.enabled, isFalse);
      await expectLater(
        cloud.identify([1, 2], localOnly: false),
        throwsA(isA<MemoryError>()),
      );
      expect(requests, isEmpty);
    },
  );
  test(
    'chat continuity is limited to this page and never changes records',
    () async {
      await db.setOption('answering', AiModel.plus.id);
      results = [
        {'answer': '你好，很高兴听到你。'},
        {'answer': '我可以记住物品。'},
        {'answer': '在呢。'},
      ];
      await bot.turn('你好');
      await bot.turn('你能做什么');
      expect(jsonEncode(requests[1]), contains('很高兴听到你'));
      await bot.close();
      bot = Assistant(db, cloud);
      await bot.turn('在吗');
      expect(jsonEncode(requests.last), isNot(contains('很高兴听到你')));
      expect(db.library.ordered, isEmpty);
    },
  );
  test(
    'a missing personal record and an exhausted budget never get invented answers',
    () async {
      await db.setOption('answering', AiModel.plus.id);
      results = [
        {'chat': true},
        {'answer': '它在书房'},
      ];
      final r = await bot.turn('我之前的钥匙放哪里了');
      expect(r.text, contains('还没找到'));
      await db.setOption('budget', '0');
      await bot.turn('你好');
      expect(requests, hasLength(1));
      expect(db.library.ordered, isEmpty);
    },
  );
}
