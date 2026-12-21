import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'memory.dart';
import 'store.dart';

class IatKeys {
  const IatKeys(this.appId, this.key, this.secret);
  final String appId, key, secret;
  bool get valid => [appId, key, secret].every(
    (v) => v.isNotEmpty && v.length <= 256 && !RegExp(r'[\s",]').hasMatch(v),
  );
  String encode() => jsonEncode([appId, key, secret]);
  static IatKeys? parse(String? value) {
    if (value == null || value.isEmpty) return null;
    final parts = jsonDecode(value);
    if (parts case [String appId, String key, String secret]) {
      final keys = IatKeys(appId, key, secret);
      if (keys.valid) return keys;
    }
    return null;
  }

  Uri endpoint(DateTime now) {
    const host = 'iat-api.xfyun.cn';
    const path = '/v2/iat';
    final date = HttpDate.format(now.toUtc());
    final source = 'host: $host\ndate: $date\nGET $path HTTP/1.1';
    final signature = Hmac(
      sha256,
      utf8.encode(secret),
    ).convert(utf8.encode(source));
    final auth =
        'api_key="$key", algorithm="hmac-sha256", headers="host date request-line", signature="${base64Encode(signature.bytes)}"';
    final authorization = Uri.encodeComponent(base64Encode(utf8.encode(auth)));
    return Uri.parse(
      'wss://$host$path?authorization=$authorization&date=${Uri.encodeComponent(date)}&host=$host',
    );
  }
}

typedef IatSocket = ({
  Stream<dynamic> messages,
  void Function(String) send,
  void Function() close,
});
Future<IatSocket> _connect(Uri endpoint) async {
  final socket = await WebSocket.connect(
    endpoint.toString(),
    compression: CompressionOptions.compressionOff,
  );
  return (
    messages: socket,
    send: socket.add,
    close: () {
      unawaited(
        socket.close(WebSocketStatus.normalClosure).catchError((_) => null),
      );
    },
  );
}

/// One app-wide preference for the provider, independent from text AI.
/// Reserve each handshake against the local cap, including failed attempts.
class Xunfei {
  Xunfei(
    this.store, {
    required this.online,
    required this.keys,
    this.connect = _connect,
    this.clock = DateTime.now,
  });
  final MemoryStore store;
  final Future<bool> Function() online;
  final Future<IatKeys?> Function() keys;
  final Future<IatSocket> Function(Uri) connect;
  final DateTime Function() clock;
  int _serial = 0;
  String get day =>
      stamp(clock().toUtc().add(const Duration(hours: 8)), time: false);
  int get limit =>
      (int.tryParse(store.option('iatLimit')) ?? 500).clamp(1, 500);
  int get used => int.tryParse(store.option('iatCalls-$day')) ?? 0;
  bool get configured => store.flag('iatConfigured');
  bool get selected => configured && store.flag('iat');
  bool get enabled => selected && !store.forceOffline;
  bool get blocked => store.option('iatBlocked') == day || used >= limit;
  String get status {
    if (store.flag('privacy')) return '隐私模式 · 仅离线';
    if (store.forceOffline) return '离线模式 · 内置听写';
    if (!enabled) return '本机离线';
    if (used >= limit || store.option('iatBlocked') == day) {
      return '今日额度已到上限 · 离线';
    }
    if (store.flag('iatAuth')) return '请检查讯飞授权 · 离线';
    return '讯飞优先 · 离线备用';
  }

  IatTurn? start({
    required bool private,
    required void Function(String) report,
    IatSource source = IatSource.shortcut,
  }) {
    if (private ||
        store.flag('privacy') ||
        !enabled ||
        blocked ||
        store.flag('iatAuth')) {
      return null;
    }
    return IatTurn._(this, ++_serial, report, source);
  }
}

enum IatSource {
  hold('按住说话'),
  tap('轻点连续对话'),
  next('回答后自动接听'),
  resume('点击继续'),
  shortcut('快捷入口');

  const IatSource(this.label);
  final String label;
}

/// A server final result can replace the local transcript once. A partial
/// transcript, timeout, cancellation or service error never submits a second turn.
class IatTurn {
  IatTurn._(this.service, this.id, this.report, this.source);
  IatSource source;
  int? _attempt;
  int _sentBytes = 0;
  String _outcome = '已取消';
  Future<void>? _logging;
  final Xunfei service;
  final int id;
  final void Function(String) report;
  final _frames = StreamController<Uint8List>();
  final _preRoll = <Uint8List>[];
  final _speech = Completer<void>();
  final _done = Completer<String?>();
  final _segments = <int, String>{};
  IatSocket? _socket;
  Timer? _startup;
  bool _started = false, _rejected = false;
  void Function()? onFinal;
  bool get _active => !_done.isCompleted;
  MemoryStore get _store => service.store;

  void audio(int stream, Uint8List bytes, {required bool speech}) {
    if (!_active || stream != id || _frames.isClosed || bytes.isEmpty) return;
    if (_store.flag('privacy') || !service.enabled) {
      cancel();
      return;
    }
    if (!_started) {
      _started = true;
      unawaited(_run());
    }
    // Hold the most recent 320 ms so a quiet onset isn't clipped. Check the
    // network early, but don't spend an attempt on an empty microphone.
    if (!_speech.isCompleted) {
      _preRoll.add(bytes);
      if (_preRoll.length > 8) _preRoll.removeAt(0);
      if (!speech) return;
      _startup = Timer(
        const Duration(milliseconds: 2400),
        () => _fallback('连接超时 · 已转离线'),
      );
      _speech.complete();
      _preRoll.forEach(_frames.add);
      _preRoll.clear();
    } else {
      _frames.add(bytes);
    }
  }

  Future<void> _run() async {
    try {
      if (!await service.online()) return _fallback('无网络 · 本机离线');
      await _speech.future;
      if (!_active) return;
      final keys = await service.keys();
      if (keys == null || !keys.valid) return _fallback('密钥不可用 · 本机离线');
      if (!_active ||
          _store.flag('privacy') ||
          !service.enabled ||
          service.blocked) {
        cancel();
        return;
      }
      final at = service.clock();
      final day = stamp(at.toUtc().add(const Duration(hours: 8)), time: false);
      _attempt = await _store.beginIatAttempt(
        at,
        day,
        source.label,
        service.limit,
        () =>
            _active &&
            service.enabled &&
            !_store.flag('privacy') &&
            !service.blocked,
      );
      if (_attempt == null) return _fallback('已切换本机离线');
      if (!_active) {
        await _writeOutcome();
        return;
      }
      if (_store.flag('privacy') || !service.enabled) {
        cancel();
        return;
      }
      final socket = await service.connect(keys.endpoint(service.clock()));
      if (!_active) {
        socket.close();
        return;
      }
      _startup?.cancel();
      _socket = socket;
      report('讯飞听写中');
      socket.messages.listen(
        _receive,
        onError: (Object _) {
          if (!_rejected) _fallback('网络中断 · 已转离线');
        },
        onDone: () {
          if (!_rejected) _fallback('连接已断开 · 已转离线');
        },
      );
      var first = true;
      final pacing = Stopwatch();
      await for (final frame in _frames.stream) {
        if (!_active) break;
        final delay = 40 - pacing.elapsedMilliseconds;
        if (!first && delay > 0) {
          await Future<void>.delayed(Duration(milliseconds: delay));
        }
        if (_rejected) break;
        if (!_active || _store.flag('privacy') || !service.enabled) {
          cancel();
          return;
        }
        socket.send(
          jsonEncode({
            if (first) 'common': {'app_id': keys.appId},
            if (first)
              'business': {
                'language': 'zh_cn',
                'domain': 'iat',
                'accent': 'mandarin',
                'vad_eos': 1500,
              },
            'data': _packet(first ? 0 : 1, base64Encode(frame)),
          }),
        );
        _sentBytes += frame.length;
        pacing
          ..reset()
          ..start();
        first = false;
      }
      if (_active && !first && !_rejected) {
        socket.send(jsonEncode({'data': _packet(2, '')}));
      }
    } catch (_) {
      // Never expose an exception containing a signed WebSocket URL to UI or logs.
      _fallback('连接失败 · 已转离线');
    }
  }

  Json _packet(int status, String audio) => {
    'status': status,
    'format': 'audio/L16;rate=16000',
    'encoding': 'raw',
    'audio': audio,
  };

  void _receive(dynamic message) {
    if (!_active || _rejected) return;
    try {
      final body = jsonDecode(message as String) as Json;
      final code = body['code'] as int;
      if (code != 0) {
        _rejected = true;
        unawaited(_reject(code));
        return;
      }
      final data = body['data'] as Json;
      if (data['result'] case final Json result) {
        final words = (result['ws'] as List)
            .map((word) => word['cw'][0]['w'] as String)
            .join();
        _segments[result['sn'] as int] = words;
      }
      if (data['status'] == 2) {
        final order = _segments.keys.toList()..sort();
        final text = order.map((n) => _segments[n]).join().trim();
        if (text.isEmpty) return _fallback('未识别到文字 · 已转离线');
        report('讯飞听写');
        _end(text);
        onFinal?.call();
      }
    } catch (_) {
      _fallback();
    }
  }

  Future<void> _reject(int code) async {
    try {
      if (code == 11201) {
        await _store.setOption('iatBlocked', service.day);
      } else if (const {11200, 11203, 10010, 10110}.contains(code)) {
        await _store.setOption('iatAuth', '1');
      }
    } catch (_) {
      /* Always return the local result on storage failure. */
    }
    _fallback('讯飞 $code · 已转离线');
  }

  Future<String> finish(String local) async {
    if (!_speech.isCompleted) cancel();
    if (!_frames.isClosed) unawaited(_frames.close());
    final text = await _done.future.timeout(
      const Duration(seconds: 3),
      onTimeout: () {
        _fallback('等待结果超时 · 已转离线');
        return null;
      },
    );
    await _logging;
    return text ?? local;
  }

  void _fallback([String reason = '讯飞暂不可用 · 本机离线']) {
    if (!_active) return;
    _outcome = reason;
    report(reason);
    cancel();
  }

  Future<void> _writeOutcome() async {
    final id = _attempt;
    if (id == null) return;
    try {
      await _store.endIatAttempt(id, _outcome, _sentBytes ~/ 32);
    } catch (_) {
      // Losing a log update must never replace the transcript or retry a call.
    }
  }

  void cancel() => _end(null);

  void _end(String? text) {
    if (!_active) return;
    _startup?.cancel();
    if (!_speech.isCompleted) _speech.complete();
    _preRoll.clear();
    if (text != null) _outcome = '讯飞已识别';
    _logging = _writeOutcome();
    _done.complete(text);
    if (!_frames.isClosed) unawaited(_frames.close());
    _socket?.close();
  }
}
