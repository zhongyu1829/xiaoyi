import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoyi/assistant.dart';
import 'package:xiaoyi/cloud.dart';
import 'package:xiaoyi/conversations.dart';
import 'package:xiaoyi/device.dart';
import 'package:xiaoyi/iat.dart';
import 'package:xiaoyi/main.dart';
import 'package:xiaoyi/memory.dart';
import 'package:xiaoyi/store.dart';
import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory dir;
  late MemoryStore db;
  late VoiceSession voice;
  late List<String> calls, submitted, alerts;
  late List<Object?> engines;
  late Completer<String?> hearing;
  late Completer<bool> speaking;
  late Map<String, double> similarities;
  bool permission = true;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('xy-voice-');
    db = await testStore(dir);
    calls = [];
    engines = [];
    submitted = [];
    alerts = [];
    similarities = {};
    permission = true;
    messenger.setMockMethodCallHandler(device, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'permission':
          return permission;
        case 'connect':
          return [];
        case 'matchPhotos':
          return similarities;
        case 'listen':
          engines.add(call.arguments);
          hearing = Completer<String?>();
          return hearing.future;
        case 'speak':
          speaking = Completer<bool>();
          return speaking.future;
        default:
          return null;
      }
    });
    voice = VoiceSession(db, (text, valid) async {
      if (valid()) submitted.add(text);
      return const Reply('已回答');
    }, alerts.add);
  });
  tearDown(() async {
    voice.dispose();
    messenger.setMockMethodCallHandler(device, null);
    await db.close();
    await dir.delete(recursive: true);
  });
  Future<void> flush() => Future<void>.delayed(Duration.zero);
  Future<void> settleDatabase(WidgetTester tester) async {
    // Give pending SQLite calls time in the real event loop between frames.
    for (int i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(flush);
    }
    await tester.pumpAndSettle();
  }

  test(
    'dual engine submits only the final transcript, privacy beats system and cloud',
    () async {
      await db.setOption('iat', '1');
      await db.setOption('iatConfigured', '1');
      await db.setOption('speak', '0');
      final server = StreamController<String>();
      final finalResult = Completer<void>();
      final service = Xunfei(
        db,
        online: () async => true,
        keys: () async => const IatKeys('demo', 'test', 'secret'),
        connect: (uri) async => (
          messages: server.stream,
          send: (String data) {
            if (jsonDecode(data)['data']['status'] == 2) {
              server.add(
                '{"code":0,"data":{"status":2,"result":{"sn":1,"ws":[{"cw":[{"w":"联网结果"}]}]}}}',
              );
            }
          },
          close: () {
            unawaited(server.close());
          },
        ),
      );
      voice.dispose();
      voice = VoiceSession(
        db,
        (s, valid) async {
          submitted.add(s);
          if (!finalResult.isCompleted) finalResult.complete();
          return const Reply('好的');
        },
        alerts.add,
        xunfei: service,
      );
      voice.single();
      await flush();
      voice.audio(
        (engines.single as Map)['stream'],
        Uint8List.fromList(List.filled(1280, 10)),
        speech: true,
      );
      hearing.complete('本机识别');
      await finalResult.future.timeout(const Duration(seconds: 5));
      await flush();
      expect(submitted, ['联网结果']);
      expect(service.used, 1);
      await db.setOption('privacy', '1');
      await db.setOption('system', '1');
      voice.single();
      await flush();
      expect(engines.last, isTrue);
      hearing.complete('仅本机识别');
      await flush();
      expect(submitted, ['联网结果', '仅本机识别']);
      expect(service.used, 1);
    },
  );
  test(
    'hold buffers a final result until release, then stops after one response',
    () async {
      voice.down(5, Duration.zero, 0);
      await flush();
      hearing.complete('耳机在哪');
      await flush();
      expect(submitted, isEmpty);
      voice.up(5, const Duration(seconds: 1));
      await flush();
      expect(submitted, ['耳机在哪']);
      expect(voice.phase, Phase.reading);
      speaking.complete(true);
      await flush();
      expect(voice.active, isFalse);
      expect(calls.where((c) => c == 'listen'), hasLength(1));
    },
  );
  test(
    'release signals finish. Swipe cancels and ignores late results',
    () async {
      voice.down(5, Duration.zero, 300);
      await flush();
      voice.up(5, const Duration(milliseconds: 350));
      expect(calls, contains('finish'));
      hearing.complete('钥匙在包里');
      await flush();
      speaking.complete(true);
      await flush();
      voice.down(6, Duration.zero, 300);
      await flush();
      voice.move(6, 201);
      voice.up(6, const Duration(milliseconds: 440));
      hearing.complete('不应保存');
      await flush();
      expect(submitted, ['钥匙在包里']);
      expect(voice.active, isFalse);
    },
  );

  test(
    'tap waits for playback, pause and end invalidate old callbacks',
    () async {
      voice.down(1, Duration.zero, 0);
      voice.up(1, const Duration(milliseconds: 57));
      await flush();
      expect(voice.continuous, isTrue);
      hearing.complete('充电宝在哪？');
      await flush();
      expect(calls.where((c) => c == 'listen'), hasLength(1));
      speaking.complete(true);
      await flush();
      expect(calls.where((c) => c == 'listen'), hasLength(2));
      hearing.complete('它之前呢？');
      await flush();
      voice.end(pause: true);
      speaking.complete(true);
      await flush();
      expect(voice.paused, isTrue);
      expect(calls.where((c) => c == 'listen'), hasLength(2));
      voice.resume();
      await flush();
      voice.end();
      hearing.complete('切后台后不提交');
      await flush();
      expect(submitted, ['充电宝在哪？', '它之前呢？']);
      expect(voice.active, isFalse);
    },
  );
  test(
    'two questions with playback and an empty follow-up open exactly two sockets',
    () async {
      await db.setOption('iat', '1');
      await db.setOption('iatConfigured', '1');
      var connections = 0;
      final service = Xunfei(
        db,
        online: () async => true,
        keys: () async => const IatKeys('demo', 'test', 'secret'),
        connect: (_) async {
          final server = StreamController<String>();
          final question = ++connections == 1 ? '我的耳机在哪里？' : '第二个';
          return (
            messages: server.stream,
            send: (String packet) {
              if (jsonDecode(packet)['data']['status'] == 2) {
                server.add(
                  '{"code":0,"data":{"status":2,"result":{"sn":1,"ws":[{"cw":[{"w":"$question"}]}]}}}',
                );
              }
            },
            close: () {
              unawaited(server.close());
            },
          );
        },
      );
      voice.dispose();
      voice = VoiceSession(
        db,
        (text, valid) async {
          submitted.add(text);
          return submitted.length == 1
              ? const Reply('请选择物品', choose: true, lookup: true)
              : const Reply('耳机上次记录在抽屉里。');
        },
        alerts.add,
        xunfei: service,
      );
      Future<void> waitUntil(bool Function() ready) async {
        final timeout = Stopwatch()..start();
        while (!ready() && timeout.elapsed < const Duration(seconds: 4)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(ready(), isTrue);
      }

      voice.down(1, Duration.zero, 0);
      voice.up(1, const Duration(milliseconds: 65));
      for (int i = 1; i <= 2; i++) {
        await waitUntil(() => engines.length == i);
        final stream = (engines.last as Map)['stream'] as int;
        voice.audio(stream, Uint8List(1280), speech: false);
        voice.audio(
          stream,
          Uint8List.fromList(List.filled(1280, 10)),
          speech: true,
        );
        hearing.complete('离线备选');
        await waitUntil(() => voice.phase == Phase.reading);
        expect(connections, i);
        speaking.complete(true);
      }
      await waitUntil(() => engines.length == 3);
      final last = (engines.last as Map)['stream'] as int;
      for (int i = 0; i < 40; i++) {
        voice.audio(last, Uint8List(1280), speech: false);
      }
      hearing.complete('');
      await waitUntil(() => voice.paused);
      expect(submitted, ['我的耳机在哪里？', '第二个']);
      expect(calls.where((e) => e == 'speak'), hasLength(2));
      expect(service.used, 2);
      expect(connections, 2);
      expect((await db.iatAttempts()).map((row) => row['source']), [
        IatSource.next.label,
        IatSource.tap.label,
      ]);
    },
  );

  test('empty transcript and permission denial never submit', () async {
    voice.single();
    await flush();
    hearing.complete(' ');
    await flush();
    permission = false;
    voice.single();
    await flush();
    expect(submitted, isEmpty);
    expect(alerts.last, contains('权限'));
    expect(calls.where((c) => c == 'listen'), hasLength(1));
  });
  testWidgets(
    'continuous voice can see and choose a photo match, then leave cleanly',
    (tester) async {
      tester.view.physicalSize = const Size(360, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final date = DateTime(2026, 12, 21, 11, 30);
      final first = '${newId()}.jpg', second = '${newId()}.jpg';
      similarities = {first: .94, second: .76};
      await tester.runAsync(
        () => db.save([
          Memory(
            name: '银色转接头',
            created: date,
            raw: '',
            item: true,
            photos: [first],
            place: '玄关',
          ),
          Memory(
            name: '白色转接头',
            created: date,
            raw: '',
            item: true,
            photos: [second],
            place: '蓝盒子',
          ),
        ], at: date),
      );
      final revision = db.revision;
      await tester.pumpWidget(Xiaoyi(db, Cloud(db)));
      await tester.pumpAndSettle();
      final home = tester.state<HomeState>(find.byType(Home));
      home.addPhoto('${dir.path}/xy-photo-query.jpg');
      await tester.pumpAndSettle();
      expect(find.text('找位置'), findsOneWidget);
      speaking.complete(true);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.mic_none_rounded));
      await tester.pumpAndSettle();
      hearing.complete('这个东西之前放在哪里了');
      await tester.pumpAndSettle();
      expect(home.voice.phase, Phase.reading);
      expect(find.text('2. 白色转接头'), findsWidgets);
      speaking.complete(true);
      await tester.pumpAndSettle();
      expect(calls.where((call) => call == 'listen'), hasLength(2));
      hearing.complete('第二个');
      await tester.pumpAndSettle();
      expect(home.assistant.current?.name, '白色转接头');
      expect(find.text('白色转接头上次记录在蓝盒子。'), findsWidgets);
      expect(find.text('记录于 2026-12-21  11:30'), findsWidgets);
      expect(calls.where((call) => call == 'matchPhotos'), hasLength(1));
      speaking.complete(true);
      await tester.pumpAndSettle();
      await tester.tap(find.text('结束对话'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('打字'));
      await tester.pumpAndSettle();
      expect(home.assistant.draft, isNull);
      expect(home.assistant.current, isNull);
      expect(find.text('结束找物'), findsNothing);
      expect(find.textContaining('蓝盒子'), findsNothing);
      expect(db.revision, revision);
      await settleDatabase(tester);
      await tester.runAsync(() async {
        final session = (await db.conversations.sessions()).single;
        final recorded = await db.conversations.messages(session.session);
        expect(recorded.map((e) => e.kind), [
          ChatInput.photo,
          ChatInput.voice,
          ChatInput.voice,
        ]);
        expect(recorded.first.photos, isEmpty);
        expect(recorded.first.question, isEmpty);
        expect(recorded[1].answer, contains('2. 白色转接头'));
        expect(recorded.last.photos, [second]);
        expect(recorded.last.answer, contains('蓝盒子'));
      });
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'spoken name opens the stored photo while paused and can show the conversation again',
    (tester) async {
      tester.view.physicalSize = const Size(360, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final photo = '${newId()}.jpg';
      final date = DateTime(2026, 12, 21, 11, 30);
      await tester.runAsync(
        () => db.save([
          Memory(
            name: '耳机',
            created: date,
            raw: '',
            item: true,
            place: '在抽屉里',
            photos: [photo],
          ),
        ], at: date),
      );
      final revision = db.revision;
      await tester.pumpWidget(Xiaoyi(db, Cloud(db)));
      await tester.pumpAndSettle();
      final home = tester.state<HomeState>(find.byType(Home));
      home.voice.down(1, Duration.zero, 0);
      home.voice.up(1, const Duration(milliseconds: 85));
      await tester.pumpAndSettle();
      hearing.complete('我的耳机在哪里？');
      await tester.pumpAndSettle();
      expect(home.voice.phase, Phase.reading);
      expect(find.text('查找结果'), findsOneWidget);
      expect(find.text('耳机上次记录在抽屉里。'), findsWidgets);
      expect(find.text('抽屉里'), findsOneWidget);
      expect(find.text('记录于 2026-12-21  11:30'), findsWidgets);
      expect(calls, isNot(contains('matchPhotos')));
      speaking.complete(true);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.zoom_in_rounded));
      await tester.pumpAndSettle();
      expect(home.voice.paused, isTrue);
      expect(find.byType(InteractiveViewer), findsOneWidget);
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      expect(find.text('继续'), findsOneWidget);
      await tester.tap(find.byTooltip('收起结果'));
      await tester.pumpAndSettle();
      expect(find.text('查找结果'), findsNothing);
      await tester.tap(find.text('展开结果').hitTestable());
      await tester.pumpAndSettle();
      expect(find.text('查找结果'), findsOneWidget);
      await tester.tap(find.text('结束对话'));
      await tester.pumpAndSettle();
      expect(find.text('查找结果'), findsNothing);
      expect(home.assistant.current, isNull);
      expect(db.revision, revision);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('tap an alternate named match while the mic listens', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 680);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final date = DateTime(2026, 12, 21, 11, 30);
    await tester.runAsync(
      () => db.save([
        Memory(name: '耳机', created: date, raw: '', item: true, place: '在抽屉里'),
        Memory(
          name: '运动耳机',
          created: date,
          raw: '',
          item: true,
          place: '书架',
          photos: ['${newId()}.jpg'],
        ),
      ], at: date),
    );
    final revision = db.revision;
    await tester.pumpWidget(Xiaoyi(db, Cloud(db)));
    await tester.pumpAndSettle();
    final home = tester.state<HomeState>(find.byType(Home));
    home.voice.down(1, Duration.zero, 0);
    home.voice.up(1, const Duration(milliseconds: 85));
    await tester.pumpAndSettle();
    hearing.complete('我的耳机在哪里？');
    await tester.pumpAndSettle();
    expect(find.text('请确认物品'), findsOneWidget);
    speaking.complete(true);
    await tester.pumpAndSettle();
    expect(calls.where((e) => e == 'listen'), hasLength(2));
    await tester.tap(find.byTooltip('选第2个'));
    await tester.pumpAndSettle();
    expect(home.voice.paused, isTrue);
    expect(home.assistant.current?.name, '运动耳机');
    expect(find.text('查找结果'), findsOneWidget);
    expect(find.text('运动耳机上次记录在书架。'), findsWidgets);
    expect(db.revision, revision);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'settings shows a local attempt with time, trigger, audio length and outcome',
    (tester) async {
      tester.view.physicalSize = const Size(340, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final at = DateTime.now().toUtc();
      final bj = at.add(const Duration(hours: 8));
      await tester.runAsync(() async {
        final id = await db.beginIatAttempt(
          at,
          stamp(bj, time: false),
          IatSource.next.label,
          500,
          () => true,
        );
        await db.endIatAttempt(id!, '连接失败 · 已转离线', 1320);
      });
      await tester.pumpWidget(Xiaoyi(db, Cloud(db)));
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('讯飞调用明细'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('讯飞调用明细'));
        await db.iatAttempts();
      });
      await tester.pumpAndSettle();
      expect(find.text('回答后自动接听'), findsOneWidget);
      expect(find.text('连接失败 · 已转离线'), findsOneWidget);
      expect(find.text('今日 1 / 500 次'), findsOneWidget);
      expect(find.text('已发 1.32 秒'), findsOneWidget);
      expect(find.textContaining(stamp(bj).substring(5)), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'new chats stay independent, opening a saved chat resumes it and supports deletion',
    (tester) async {
      tester.view.physicalSize = const Size(360, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(Xiaoyi(db, Cloud(db)));
      await tester.pumpAndSettle();
      final home = tester.state<HomeState>(find.byType(Home));
      home.voice.single();
      await tester.pumpAndSettle();
      hearing.complete('我的耳机在哪里？');
      await tester.pumpAndSettle();
      speaking.complete(true);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '你好');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('打字'));
      await tester.pumpAndSettle();
      expect(find.text('你好'), findsNothing);
      expect(home.assistant.current, isNull);
      await tester.enterText(find.byType(TextField), '谢谢');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('对话记录'));
      await settleDatabase(tester);
      expect(find.text('2 轮'), findsOneWidget);
      expect(find.text('1 轮'), findsOneWidget);
      expect(find.text('我的耳机在哪里？'), findsOneWidget);
      await tester.enterText(find.byType(TextField), '找到相关');
      await tester.pump(const Duration(milliseconds: 240));
      await settleDatabase(tester);
      expect(find.text('谢谢'), findsNothing);
      await tester.tap(find.text('我的耳机在哪里？'));
      await settleDatabase(tester);
      expect(find.text('继续对话'), findsOneWidget);
      expect(find.textContaining('语音转写'), findsOneWidget);
      expect(find.text('你好'), findsOneWidget);
      expect(calls.where((c) => c == 'listen'), hasLength(1));
      expect(home.turns, isEmpty);
      await tester.enterText(find.byType(TextField), '早上好');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await settleDatabase(tester);
      await tester.tap(find.byType(BackButton));
      await settleDatabase(tester);
      expect(find.text('3 轮'), findsOneWidget);
      expect(find.text('谢谢'), findsNothing);
      await tester.tap(find.text('我的耳机在哪里？'));
      await settleDatabase(tester);
      expect(find.text('早上好'), findsOneWidget);
      await tester.tap(find.byTooltip('删除这段对话'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('你好'), findsOneWidget);
      await tester.tap(find.byTooltip('删除这段对话'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('删除'));
      await settleDatabase(tester);
      expect(find.text('没有找到相关对话'), findsOneWidget);
      await tester.tap(find.byTooltip('清除搜索'));
      await tester.pump(const Duration(milliseconds: 230));
      await settleDatabase(tester);
      expect(find.text('谢谢'), findsOneWidget);
      await tester.tap(find.text('清空'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全部清空'));
      await settleDatabase(tester);
      expect(find.text('还没有对话记录'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(db.revision, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'privacy, local-only and private lookup responses are not logged',
    (tester) async {
      await tester.runAsync(() async {
        await db.save([
          Memory(
            name: '证件',
            item: true,
            private: true,
            place: '抽屉',
            raw: '',
            created: DateTime.now(),
          ),
        ]);
        await db.setOption('privacy', '1');
      });
      await tester.pumpWidget(Xiaoyi(db, Cloud(db)));
      await tester.pumpAndSettle();
      final home = tester.state<HomeState>(find.byType(Home));
      await tester.runAsync(() async {
        await home.submit('你好');
        await db.setOption('privacy', '0');
        home.go(0);
        await home.submit('秘密在哪里？', private: true);
        await home.submit('我的证件在哪里？');
        home.go(0);
        expect(await db.conversations.sessions(), isEmpty);
        await home.submit('耳机在哪里？');
        home.go(0);
        final session = (await db.conversations.sessions()).single;
        expect(session.kind, ChatInput.text);
        expect(session.question, '耳机在哪里？');
        expect(session.count, 1);
      });
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('past location in the reply and current location on the card', (
    tester,
  ) async {
    final cloud = Cloud(db);
    final bot = Assistant(db, cloud);
    await tester.runAsync(() async {
      await bot.turn('充电宝放在书房蓝盒子里');
      await bot.turn('蓝盒子搬到卧室衣柜了');
    });
    await tester.pumpWidget(Xiaoyi(db, cloud));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('打字'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '充电宝之前在哪？');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();
    expect(find.text('之前在书房 › 蓝盒子。'), findsOneWidget);
    expect(find.text('最新位置 · 卧室衣柜 › 蓝盒子'), findsOneWidget);
    await tester.tap(find.text('充电宝'));
    await tester.pumpAndSettle();
    expect(find.text('位置变化'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'voice and keyboard share one draft until the user leaves the page',
    (tester) async {
      tester.view.physicalSize = const Size(360, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(Xiaoyi(db, Cloud(db)));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('打字'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '我的手机');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      expect(find.text('待保存'), findsOneWidget);
      expect(find.textContaining('准备把手机放在哪里'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.mic_none_rounded));
      await tester.pumpAndSettle();
      hearing.complete('冰箱上');
      await tester.pumpAndSettle();
      expect(find.text('冰箱上'), findsWidgets);
      expect(find.text('正在回答'), findsOneWidget);
      speaking.complete(true);
      await tester.pumpAndSettle();
      await tester.tap(find.text('改用打字'));
      await tester.pumpAndSettle();
      expect(find.text('手机'), findsOneWidget);
      expect(find.text('待保存'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('打字'));
      await tester.pumpAndSettle();
      expect(find.text('手机'), findsNothing);
      expect(find.text('待保存'), findsNothing);
      expect(find.textContaining('冰箱上'), findsNothing);
      expect(db.library.ordered, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a nonresponsive engine cannot stay preparing or submit a late result',
    (tester) async {
      voice.down(1, Duration.zero, 50);
      voice.up(1, const Duration(milliseconds: 12));
      await tester.pump();
      expect(voice.phase, Phase.preparing);
      await tester.pump(const Duration(seconds: 8));
      expect(voice.paused, isTrue);
      expect(calls.last, 'cancel');
      expect(alerts.last, contains('没有响应'));
      hearing.complete('无效结果');
      await tester.pump();
      expect(submitted, isEmpty);
    },
  );
  testWidgets(
    'empty start, voice gesture and keyboard fallback on a small screen',
    (tester) async {
      tester.view.physicalSize = const Size(360, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(Xiaoyi(db, Cloud(db)));
      await tester.pumpAndSettle();
      expect(find.text('想记点什么？'), findsOneWidget);
      expect(db.library.entries, isEmpty);
      expect(calls, ['connect']);
      await tester.tap(find.byIcon(Icons.mic_none_rounded));
      await tester.pumpAndSettle();
      expect(find.text('连续对话'), findsOneWidget);
      await tester.tap(find.text('结束对话'));
      await tester.pumpAndSettle();
      hearing.complete('should not submit');
      await tester.tap(find.byTooltip('打字'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '我的钥匙在哪儿？');
      await tester.pump();
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      expect(find.textContaining('还没找到相关记录'), findsOneWidget);
      expect(db.library.entries, isEmpty);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('记忆'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '蓝盒子');
      await tester.pumpAndSettle();
      expect(find.text('没有找到，换个关键词试试'), findsOneWidget);
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      expect(find.text('导入配置'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('联网 AI'), 200);
      expect(find.text('联网 AI'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  test(
    'offline mode suspends both remote speech and system even after configuration',
    () async {
      for (final name in ['iat', 'iatConfigured', 'system']) {
        await db.setOption(name, '1');
      }
      await db.setOption('speak', '0');
      await db.setOption('mode', 'offline');
      expect(voice.xunfei.selected, isTrue);
      expect(voice.xunfei.enabled, isFalse);
      voice.single();
      await flush();
      expect(engines.single, isTrue);
      hearing.complete('名字叫鼠标二');
      await flush();
      expect(submitted, ['名字叫鼠标二']);
      expect(voice.xunfei.used, 0);
      await db.setOption('mode', 'economy');
      expect(voice.xunfei.enabled, isTrue);
      await db.setOption('iat', '0');
      await db.setOption('mode', 'offline');
      voice.single();
      await flush();
      expect(engines.last, isTrue);
      hearing.complete('不对，是鼠标三');
      await flush();
      expect(submitted.last, '不对，是鼠标三');
    },
  );

  testWidgets('switch assistant modes without discarding keys', (tester) async {
    await tester.runAsync(() => db.setOption('cloud', '1'));
    final cloud = Cloud(db)..key = 'fixture';
    await tester.pumpWidget(Xiaoyi(db, cloud));
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    for (final choice in [
      AssistantMode.offline,
      AssistantMode.smart,
      AssistantMode.economy,
    ]) {
      await tester.ensureVisible(find.text('助手模式'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('助手模式'));
      await tester.pumpAndSettle();
      expect(find.text('选择助手模式'), findsOneWidget);
      final tile = find.text('${choice.label}模式').last;
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await settleDatabase(tester);
      expect(db.mode, choice);
      expect(cloud.enabled, choice != AssistantMode.offline);
      expect(cloud.configured, isTrue);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'voice draft keeps the transcript and lets me confirm, type and undo only the name',
    (tester) async {
      tester.view.physicalSize = const Size(360, 736);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(Xiaoyi(db, Cloud(db)));
      await tester.pumpAndSettle();
      final home = tester.state<HomeState>(find.byType(Home));
      home.addPhoto('${dir.path}/xy-photo-name.jpg');
      await tester.pumpAndSettle();
      speaking.complete(true);
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.mic_none_rounded));
      await tester.pumpAndSettle();
      hearing.complete('他的名字叫鼠标而');
      await tester.pumpAndSettle();
      expect(find.text('语音转写'), findsWidgets);
      expect(find.text('他的名字叫鼠标而'), findsWidgets);
      expect(home.assistant.draft!.name, isEmpty);
      speaking.complete(true);
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认改名').hitTestable().last);
      await tester.pumpAndSettle();
      expect(home.assistant.draft!.name, '鼠标2');
      expect(home.voice.paused, isTrue);
      final listens = calls.where((c) => c == 'listen').length;
      await tester.tap(find.text('纠正名称').hitTestable().last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '鼠标3');
      await tester.tap(find.text('只改名称'));
      await tester.pumpAndSettle();
      expect(home.assistant.draft!.name, '鼠标3');
      expect(home.assistant.draft!.place, isEmpty);
      await tester.tap(find.text('撤销改名').hitTestable().last);
      await tester.pumpAndSettle();
      expect(home.assistant.draft!.name, '鼠标2');
      expect(home.assistant.draft!.photos, hasLength(1));
      expect(calls.where((c) => c == 'listen'), hasLength(listens));
      expect(db.library.ordered, isEmpty);
      expect(tester.takeException(), isNull);
      await settleDatabase(tester);
    },
  );

  testWidgets(
    'old thread keeps its session, original location and microphone choice after a move',
    (tester) async {
      await tester.runAsync(() => db.setOption('speak', '0'));
      await tester.pumpWidget(Xiaoyi(db, Cloud(db)));
      await tester.pumpAndSettle();
      final home = tester.state<HomeState>(find.byType(Home));
      late String id, session;
      await tester.runAsync(() async {
        await home.submit('我的鼠标放在书房');
        id = home.assistant.focus;
        home.go(0);
        session = (await db.conversations.sessions()).single.session;
        await db.save([db.library.get(id)!.copy()..place = '卧室']);
      });
      final rev = db.revision;
      await tester.pumpAndSettle();
      await tester.tap(find.text('对话记录'));
      await settleDatabase(tester);
      await tester.tap(find.text('我的鼠标放在书房'));
      await settleDatabase(tester);
      expect(find.text('继续对话'), findsOneWidget);
      expect(find.textContaining('记下了，鼠标在书房'), findsOneWidget);
      expect(home.assistant.current!.id, id);
      expect(home.assistant.current!.place, '卧室');
      expect(db.revision, rev);
      expect(engines, isEmpty);
      expect(find.byTooltip('拍照'), findsOneWidget);
      home.voice.single();
      await tester.pumpAndSettle();
      hearing.complete('它现在在哪');
      await settleDatabase(tester);
      expect(engines, hasLength(1));
      await tester.runAsync(() async {
        final rows = await db.conversations.messages(session);
        expect(rows, hasLength(2));
        expect(rows.last.kind, ChatInput.voice);
        expect(rows.last.answer, contains('卧室'));
        expect(rows.first.answer, contains('书房'));
        expect(await db.conversations.sessions(), hasLength(1));
      });
      expect(db.revision, rev);
      home.voice.single();
      await tester.pumpAndSettle();
      hearing.complete('把它移到厨房');
      await settleDatabase(tester);
      expect(db.library.get(id)!.place, '厨房');
      expect(db.library.ordered, hasLength(1));
      // History writes run after the memory transaction. Keep advancing the
      // widget clock while the queued SQLite read waits for those writes.
      List<ChatEntry>? messages;
      for (var i = 0; i < 5 && home.busy; i++) {
        await settleDatabase(tester);
      }
      expect(home.busy, isFalse);
      unawaited(
        db.conversations.messages(session).then((v) {
          messages = v;
        }),
      );
      for (var i = 0; i < 5 && messages == null; i++) {
        await settleDatabase(tester);
      }
      expect(messages, hasLength(3));
      expect(messages!.first.answer, contains('书房'));
      expect(messages!.last.answer, contains('厨房'));
      home.go(0);
      await tester.pumpAndSettle();
      expect(home.assistant.current, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'settings file import masks secrets and needs explicit confirmation',
    (tester) async {
      tester.view.physicalSize = const Size(360, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final credentials = <Map>[];
      messenger.setMockMethodCallHandler(device, (call) async {
        if (call.method == 'connect') return [];
        if (call.method == 'pickConfig') {
          return 'DASHSCOPE_API_KEY=sk-private-test\n助手模式=智能\nAPPID=example\nAPIKey=testing\nAPISecret=dummy';
        }
        if (call.method == 'saveServiceKeys') {
          credentials.add(call.arguments as Map);
        }
        return null;
      });
      final cloud = Cloud(db);
      await tester.pumpWidget(Xiaoyi(db, cloud));
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('导入配置'));
      await tester.pumpAndSettle();
      expect(find.text('复制模板'), findsOneWidget);
      await tester.tap(find.text('选择文件'));
      await tester.pumpAndSettle();
      expect(find.textContaining('private-test'), findsNothing);
      expect(find.textContaining('dummy'), findsNothing);
      expect(find.text('讯飞凭据 · 已读取 3 项'), findsOneWidget);
      expect(cloud.configured, isFalse);
      expect(credentials, isEmpty);
      await tester.ensureVisible(find.text('确认导入'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('确认导入'));
        await db.iatAttempts();
      });
      await settleDatabase(tester);
      expect(credentials.single.keys, unorderedEquals(['api', 'iat']));
      expect(cloud.enabled, isTrue);
      expect(cloud.smart, isTrue);
      expect(voice.xunfei.enabled, isTrue);
      expect(find.text('导入模型与语音配置'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'clipboard is read only on demand and cancelling leaves keys unchanged',
    (tester) async {
      int reads = 0;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') {
          reads++;
          return {'text': 'sk-clipboard-fixture'};
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final cloud = Cloud(db);
      await tester.pumpWidget(Xiaoyi(db, cloud));
      await tester.pumpAndSettle();
      await tester.tap(find.text('设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('导入配置'));
      await tester.pumpAndSettle();
      expect(reads, 0);
      await tester.tap(find.text('粘贴文本'));
      await tester.pumpAndSettle();
      expect(reads, 1);
      expect(find.text('千问密钥 · 已读取'), findsOneWidget);
      expect(find.textContaining('clipboard-fixture'), findsNothing);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(cloud.key, isEmpty);
      expect(db.flag('cloud'), isFalse);
      expect(calls, isNot(contains('saveServiceKeys')));
    },
  );

  testWidgets(
    'continuous speech changes one selected item, then records and queries a loan',
    (tester) async {
      tester.view.physicalSize = const Size(360, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final rows = [
        for (final place in ['玄关', '书房'])
          Memory(
            name: '耳机',
            raw: '',
            created: DateTime.now(),
            item: true,
            place: place,
          ),
      ];
      await tester.runAsync(() => db.save(rows));
      await tester.pumpWidget(Xiaoyi(db, Cloud(db)));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.mic_none_rounded));
      await tester.pumpAndSettle();
      hearing.complete('把耳机移动到床头');
      await settleDatabase(tester);
      expect(find.byTooltip('选第2个'), findsOneWidget);
      speaking.complete(true);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('选第2个'));
      await settleDatabase(tester);
      expect(db.library.ordered.where((m) => m.place == '床头'), hasLength(1));
      expect(db.library.ordered, hasLength(2));
      await tester.tap(find.text('继续'));
      await tester.pumpAndSettle();
      hearing.complete('小李差我五百元');
      await settleDatabase(tester);
      expect(db.library.totalLoans.receivable, 50000);
      speaking.complete(true);
      await tester.pumpAndSettle();
      hearing.complete('我借出去多少钱');
      await settleDatabase(tester);
      expect(find.textContaining('还没收回 500 元'), findsWidgets);
      expect(db.library.ordered.where((m) => m.loan != null), hasLength(1));
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('结束对话'));
      speaking.complete(true);
      await settleDatabase(tester);
    },
  );

  testWidgets(
    'ledger can enter a loan on a narrow screen and expand to edit details',
    (tester) async {
      tester.view.physicalSize = const Size(360, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(Xiaoyi(db, Cloud(db)));
      await tester.pumpAndSettle();
      Future<void> tap(String text) async {
        await tester.tap(find.text(text));
        await tester.pumpAndSettle();
      }

      await tap('记忆');
      await tap('借还账本');
      expect(find.text('还没有借还记录'), findsOneWidget);
      await tap('记一笔');
      await tester.enterText(find.widgetWithText(TextField, '对方姓名'), '小王');
      await tester.enterText(find.widgetWithText(TextField, '金额（元）'), '123.45');
      await tester.pump();
      await tester.tap(find.text('记下'));
      await settleDatabase(tester);
      expect(db.library.totalLoans.receivable, 12345);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tap('记忆');
      await tap('借还账本');
      expect(find.text('欠我 123.45 元'), findsOneWidget);
      await tap('小王');
      await tap('借出  123.45 元');
      expect(find.text('借还详情'), findsOneWidget);
      await tap('补充或更正');
      await tester.enterText(find.widgetWithText(TextField, '金额（元）'), '123');
      await tester.pump();
      await tester.tap(find.text('保存更改'));
      await settleDatabase(tester);
      expect(db.library.totalLoans.receivable, 12300);
      expect(tester.takeException(), isNull);
    },
  );
}
