import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoyi/cloud.dart';
import 'package:xiaoyi/iat.dart';
import 'package:xiaoyi/memory.dart';
import 'package:xiaoyi/service_config.dart';
import 'package:xiaoyi/store.dart';

import 'support.dart';

void main() {
  late MemoryStore db;
  late Directory dir;
  late Cloud cloud;
  late Map<String, String> keys;
  late Xunfei voice;
  late List<Json> calls;
  Future<void> apply(String text) async {
    await ServiceConfig.parse(
      text,
      cloud,
    ).apply(cloud, (batch) async => keys.addAll(batch));
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('xy-configuration-');
    db = await testStore(dir);
    keys = {};
    calls = [];
    cloud = Cloud(
      db,
      transport: (key, body) async {
        expect(key, keys['api']);
        calls.add(body);
        return {
          'choices': [
            {
              'message': {'content': '{"answer":"测试回答"}'},
            },
          ],
        };
      },
    );
    voice = Xunfei(
      db,
      online: () async => false,
      keys: () async => IatKeys.parse(keys['iat']),
    );
  });
  tearDown(() async {
    await db.close();
    await dir.delete(recursive: true);
  });

  const all = '''
千问APIKey=sk-test-placeholder
讯飞AppID：testapp
讯飞APIKey: voice-key
讯飞APISecret="voice-secret"
助手模式=智能
理解与识图模型=Flash
回答模型=Plus
每月预算=3.5
讯飞每日上限=87
语音播报=关
''';

  test(
    'Chinese text checks the complete file before saving and works immediately',
    () async {
      await db.setOption('system', '1');
      await db.setOption('iatAuth', '1');
      await db.setOption('iatCalls-${voice.day}', '6');
      final config = ServiceConfig.parse(
        '\uFEFF# 测试\r\n${all.replaceAll('\n', '\r\n')}',
        cloud,
      );
      expect(config.preview.join(), isNot(contains('voice-key')));
      expect(config.preview.join(), isNot(contains('test-placeholder')));
      expect(jsonEncode(config.options), isNot(contains('voice-secret')));
      expect(cloud.enabled, isFalse);
      expect(voice.enabled, isFalse);
      var writes = 0;
      await config.apply(cloud, (batch) async {
        writes++;
        keys.addAll(batch);
      });
      expect(writes, 1);
      expect(db.mode, AssistantMode.smart);
      expect(db.flag('speak', true), isFalse);
      expect(db.flag('system'), isFalse);
      expect(db.flag('remember'), isTrue);
      expect(db.flag('iatAuth'), isFalse);
      expect(voice.enabled, isTrue);
      expect(voice.used, 6);
      expect(voice.limit, 87);
      expect(IatKeys.parse(keys['iat'])!.secret, 'voice-secret');
      expect(cloud.enabled, isTrue);
      expect(cloud.understanding, AiModel.flash);
      expect(cloud.answering, AiModel.plus);
      expect(cloud.budget, 3.5);
      expect(cloud.calls, 0);
      expect(calls, isEmpty);
      expect(await cloud.answer('你好', localOnly: false), '测试回答');
      expect(calls.single['model'], AiModel.plus.id);
      expect(await db.conversations.sessions(), isEmpty);
      expect(db.backupData(), isNot(contains('voice-secret')));
      await db.close();
      db = await testStore(dir);
      expect(db.flag('cloud'), isTrue);
      expect(db.flag('iat'), isTrue);
      expect(db.mode, AssistantMode.smart);
      final raw = latin1.decode(
        await File('${dir.path}/test.db').readAsBytes(),
      );
      expect(raw, isNot(contains('voice-secret')));
      expect(raw, isNot(contains('test-placeholder')));
    },
  );

  test(
    'standalone, common vendor fields, and partial imports preserve other options',
    () async {
      await apply('sk-test-one');
      expect(keys.keys, ['api']);
      await apply('APPID = demo\nAPIKey = testing\nAPISecret = abcdef==');
      expect(voice.enabled, isTrue);
      expect(IatKeys.parse(keys['iat'])!.secret, 'abcdef==');
      final first = keys['iat'];
      await apply(
        'DASHSCOPE_API_KEY=sk-test-two\nANSWER_MODEL=qwen3.5-plus\nMODE=economy',
      );
      expect(cloud.key, 'sk-test-two');
      expect(cloud.answering, AiModel.plus);
      expect(keys['iat'], first);
      expect(voice.enabled, isTrue);
      await apply('语音识别=离线\n回答模型=本机');
      expect(cloud.answering, isNull);
      expect(db.flag('system'), isFalse);
      expect(voice.enabled, isFalse);
      expect(keys['iat'], first);
      await apply('讯飞双引擎=开');
      expect(voice.enabled, isTrue);
      await apply('语音识别=系统');
      expect(voice.enabled, isFalse);
      expect(db.flag('system'), isTrue);
    },
  );

  test(
    'JSON and prefixed fields cannot override offline or privacy silently',
    () async {
      await db.setOption('mode', 'offline');
      await apply(
        '{"qwen":{"apiKey":"sk-sample","model":"plus"},"xfyun":{"appId":"abc","apiKey":"key","apiSecret":"token","dailyLimit":75},"speak":true}',
      );
      expect(voice.limit, 75);
      expect(cloud.understanding, AiModel.plus);
      expect(cloud.configured, isTrue);
      expect(cloud.enabled, isFalse);
      expect(voice.selected, isTrue);
      expect(voice.enabled, isFalse);
      await db.setOption('privacy', '1');
      await apply(
        '助手模式=经济\nXFYUN_APP_ID=a\nXFYUN_API_KEY=b\nXFYUN_API_SECRET=c',
      );
      expect(db.flag('privacy'), isTrue);
      expect(cloud.enabled, isFalse);
      expect(voice.enabled, isFalse);
      expect(calls, isEmpty);
    },
  );

  test(
    'invalid or incomplete text never imports partial settings or exposes input',
    () async {
      await apply('sk-initial');
      for (final text in [
        ServiceConfig.template,
        '千问APIKey=sk-sensitive\n讯飞AppID=aa',
        '预算=bad',
        'iatLimit=501',
        'iatLimit=0',
        'budget=NaN',
        'budget=0',
        'mode=免费',
        '回答模型=auto',
        'APPID=app\nAPIKey=a',
        'QWEN_API_KEY=sk-a\n千问APIKey=sk-b',
        'sk-sensitive=abc',
        '{invalid',
        'speak=sometimes',
        'privacy=0',
        'iat=1',
        'iat=1\nsystem=1',
        'speak=1\nbad',
        'x' * 32769,
      ]) {
        try {
          await apply(text);
          fail('Invalid text was accepted');
        } on MemoryError catch (e) {
          expect(e.message, isNot(contains('sk-sensitive')));
        }
      }
      expect(cloud.key, 'sk-initial');
      expect(keys, {'api': 'sk-initial'});
      expect(db.option('speak'), isEmpty);
      expect(db.flag('iatConfigured'), isFalse);
    },
  );

  test(
    'credential failure rolls back model, mode and speech preferences',
    () async {
      await apply('sk-initial');
      final config = ServiceConfig.parse(all, cloud);
      await expectLater(
        config.apply(cloud, (_) async => throw StateError('mock')),
        throwsStateError,
      );
      expect(cloud.key, 'sk-initial');
      expect(db.mode, AssistantMode.economy);
      expect(cloud.answering, isNull);
      expect(voice.enabled, isFalse);
      await db.close();
      db = await testStore(dir);
      expect(db.option('iatConfigured'), isEmpty);
      expect(db.option('mode'), isEmpty);
    },
  );
}
