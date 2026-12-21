import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:xiaoyi/iat.dart';
import 'package:xiaoyi/store.dart';
import 'support.dart';

void main() {
  late Directory dir;
  late MemoryStore db;
  late Xunfei service;
  late StreamController<String> server;
  late List<Map> packets;
  late List<String> status;
  late DateTime clock;
  late bool online, fail;
  late int connections, reads, closes;
  late void Function() onEnd;
  final frame = Uint8List.fromList(List.generate(1280, (i) => i % 255));
  const keys = IatKeys('example', 'test-api', 'test-secret');
  String segment(int sn, String text, {bool last = false}) => jsonEncode({
    'code': 0,
    'data': {
      'status': last ? 2 : 1,
      'result': {
        'sn': sn,
        'ws': [
          {
            'cw': [
              {'w': text},
              {'w': '备用'},
            ],
          },
        ],
      },
    },
  });
  IatTurn start() => service.start(private: false, report: status.add)!;
  Future<String> run() {
    final turn = start();
    turn.audio(turn.id, frame);
    return turn.finish('本机结果');
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('xy-iat-');
    db = await testStore(dir);
    await db.setOption('iat', '1');
    await db.setOption('iatConfigured', '1');
    server = StreamController<String>();
    packets = [];
    status = [];
    clock = DateTime.utc(2026, 12, 21, 15, 59);
    online = true;
    fail = false;
    connections = reads = closes = 0;
    onEnd = () {};
    service = Xunfei(
      db,
      online: () async => online,
      keys: () async {
        reads++;
        return keys;
      },
      clock: () => clock,
      connect: (uri) async {
        connections++;
        if (fail) throw const SocketException('offline');
        return (
          messages: server.stream,
          send: (String data) {
            final body = jsonDecode(data) as Map;
            packets.add(body);
            if (body['data']['status'] == 2) onEnd();
          },
          close: () {
            closes++;
          },
        );
      },
    );
  });
  tearDown(() async {
    unawaited(server.close());
    await db.close();
    await dir.delete(recursive: true);
  });
  test(
    'signed request targets IAT, includes GMT date and never sends APISecret',
    () {
      final uri = keys.endpoint(clock);
      expect(uri.scheme, 'wss');
      expect(uri.host, 'iat-api.xfyun.cn');
      expect(uri.path, '/v2/iat');
      expect(uri.queryParameters['date'], 'Mon, 21 Dec 2026 15:59:00 GMT');
      final auth = utf8.decode(
        base64Decode(uri.queryParameters['authorization']!),
      );
      expect(auth, contains('api_key="test-api"'));
      expect(auth, contains('headers="host date request-line"'));
      expect(auth, isNot(contains(keys.secret)));
      expect(IatKeys.parse(keys.encode())?.appId, keys.appId);
    },
  );
  test(
    'online final wins once and only matching audio frames are streamed',
    () async {
      onEnd = () {
        server.add(segment(1, '第二'));
        server.add(segment(2, '个', last: true));
        server.add(segment(3, '多余', last: true));
      };
      final turn = start();
      turn.audio(99, frame);
      turn.audio(turn.id, frame);
      turn.audio(turn.id, frame);
      expect(await turn.finish('离线'), '第二个');
      expect(packets.map((e) => e['data']['status']), [0, 1, 2]);
      expect(packets.first['common']['app_id'], 'example');
      expect(packets.first['business']['language'], 'zh_cn');
      expect(packets[1].containsKey('common'), isFalse);
      expect(base64Decode(packets.first['data']['audio']), frame);
      expect(packets.last['data']['audio'], '');
      expect(service.used, 1);
      expect(closes, 1);
    },
  );
  test(
    'silence never consumes a call, preserves only a short lead-in',
    () async {
      final silent = start();
      for (int i = 0; i < 40; i++) {
        silent.audio(silent.id, Uint8List(1280));
      }
      expect(await silent.finish(''), '');
      expect(service.used, 0);
      expect(connections, 0);
      final speaking = start();
      for (int i = 0; i < 15; i++) {
        speaking.audio(speaking.id, Uint8List(1280));
      }
      onEnd = () => server.add(segment(1, '下一句', last: true));
      speaking.audio(speaking.id, frame);
      expect(await speaking.finish(''), '下一句');
      expect(packets, hasLength(9));
      expect(base64Decode(packets[7]['data']['audio']), frame);
    },
  );
  test('offline, privacy and cancellation never start an upload', () async {
    online = false;
    expect(await run(), '本机结果');
    expect(service.start(private: true, report: status.add), isNull);
    final turn = start();
    turn.cancel();
    turn.audio(turn.id, frame);
    await db.setOption('privacy', '1');
    expect(service.start(private: false, report: status.add), isNull);
    expect(connections, 0);
    expect(reads, 0);
    expect(service.used, 0);
  });
  test(
    'failed handshake keeps local text, cap survives restart and resets on Beijing date',
    () async {
      await db.setOption('iatLimit', '1');
      fail = true;
      expect(await run(), '本机结果');
      expect(service.blocked, isTrue);
      expect(service.start(private: false, report: status.add), isNull);
      final reopened = Xunfei(
        db,
        online: () async => true,
        keys: () async => keys,
        clock: () => clock,
      );
      expect(reopened.blocked, isTrue);
      clock = clock.add(const Duration(minutes: 1));
      expect(reopened.blocked, isFalse);
      expect(reopened.used, 0);
    },
  );
  test(
    'server daily cap immediately blocks another call, including a close race',
    () async {
      onEnd = () {
        server.add('{"code":11201}');
        unawaited(server.close());
      };
      expect(await run(), '本机结果');
      expect(service.blocked, isTrue);
      expect(service.start(private: false, report: status.add), isNull);
      expect(connections, 1);
      clock = clock.add(const Duration(days: 1));
      expect(service.blocked, isFalse);
    },
  );
  test('expired authorization is not retried each turn', () async {
    onEnd = () => server.add('{"code":11200}');
    expect(await run(), '本机结果');
    expect(db.flag('iatAuth'), isTrue);
    expect(service.start(private: false, report: status.add), isNull);
  });
  test(
    'network loss after a partial result still uses the same local utterance',
    () async {
      onEnd = () {
        server.add(segment(1, '不完整'));
        server.addError(const SocketException('lost'));
      };
      expect(await run(), '本机结果');
      expect(service.blocked, isFalse);
      expect(closes, 1);
    },
  );
  test(
    'cancel while awaiting final result closes stream and ignores late text',
    () async {
      final sent = Completer<void>();
      onEnd = sent.complete;
      final turn = start();
      turn.audio(turn.id, frame);
      final result = turn.finish('本机结果');
      await sent.future;
      turn.cancel();
      server.add(segment(1, '太晚了', last: true));
      expect(await result, '本机结果');
      expect(closes, 1);
    },
  );
}
