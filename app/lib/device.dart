import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'assistant.dart';
import 'iat.dart';
import 'store.dart';
import 'memory.dart';

const device = MethodChannel('xiaoyi/device');

String failure(Object e) {
  if (e is MemoryError) return e.message;
  if (e is PlatformException &&
      ['speech', 'io', 'device', 'busy'].contains(e.code)) {
    return e.message ?? '系统服务不可用';
  }
  return '操作未完成，请检查权限和可用空间后重试';
}

enum Phase { idle, permission, preparing, listening, thinking, reading, paused }

/// The press and the recognizer finish independently. Never submit a partial
/// transcript, and wait for the finger to lift even if speech recognition ends.
class VoiceSession extends ChangeNotifier {
  final MemoryStore store;
  final Future<Reply> Function(String text, bool Function() valid) submit;
  final void Function(String text) notice;
  VoiceSession(this.store, this.submit, this.notice, {Xunfei? xunfei})
    : xunfei =
          xunfei ??
          Xunfei(
            store,
            online: () async =>
                await device.invokeMethod<bool>('online') == true,
            keys: () async =>
                IatKeys.parse(await device.invokeMethod<String>('loadIat')),
          );
  final Xunfei xunfei;
  IatTurn? _relay;
  String engine = '本机离线';
  void audio(int stream, Uint8List pcm, {required bool speech}) {
    if (_listening && !localOnly && !store.flag('privacy')) {
      _relay?.audio(stream, pcm, speech: speech);
    }
  }

  void detectorUnavailable(int stream) {
    if (_relay?.id != stream || !_listening) return;
    _relay?.cancel();
    engine = '人声检测不可用 · 本机离线';
    notifyListeners();
  }

  Phase phase = Phase.idle;
  bool continuous = false, dragCancel = false, holding = false;
  String draft = '';
  double level = 0;
  Timer? _startGuard;
  bool _prompting = false;
  bool get active => phase != Phase.idle;
  bool get paused => phase == Phase.paused;
  bool get audible => store.flag('speak', true);
  bool localOnly = false;
  int _epoch = 0;
  double _start = 0;
  int? _pointer;
  Duration _when = Duration.zero;
  Completer<void>? _release;
  bool _listening = false;

  void _set(Phase next) {
    phase = next;
    notifyListeners();
  }

  void event(String kind, String? text) {
    if (!_listening) return;
    if (kind == 'partial') draft = text ?? '';
    if (kind == 'ready' || kind == 'partial') {
      if (phase == Phase.preparing) {
        _startGuard?.cancel();
        _startGuard = Timer(const Duration(seconds: 50), () {
          if (!_listening) return;
          end(pause: continuous);
          notice('听写超时，请重新开始');
        });
      }
      _set(Phase.listening);
    }
  }

  void updateLevel(double value) {
    if (!_listening || phase != Phase.listening) return;
    level = (level * .35 + value * .65).clamp(0.0, 1.0);
    notifyListeners();
  }

  Future<void> prompt(String text) async {
    if (active || !audible) return;
    stopPrompt();
    _prompting = true;
    final id = ++_epoch;
    try {
      final ok = await device
          .invokeMethod<bool>('speak', text)
          .timeout(const Duration(seconds: 15), onTimeout: () => false);
      if (id == _epoch && ok != true) notice('未找到离线中文音色，问题已显示在对话里');
    } catch (_) {
      if (id == _epoch) notice('朗读暂不可用，可以看文字提示回答');
    } finally {
      if (id == _epoch) _prompting = false;
    }
  }

  void stopPrompt() {
    if (!_prompting) return;
    _prompting = false;
    ++_epoch;
    unawaited(device.invokeMethod<void>('cancel'));
  }

  void down(int id, Duration time, double y) {
    if (active) return;
    _start = y;
    _when = time;
    _pointer = id;
    holding = true;
    continuous = false;
    _release = Completer<void>();
    _run();
  }

  void move(int id, double y) {
    if (_pointer != id) return;
    final cancel = y < _start - 58;
    if (cancel != dragCancel) {
      dragCancel = cancel;
      notifyListeners();
    }
  }

  void up(int id, Duration time) {
    if (_pointer != id) return;
    if (dragCancel) {
      end();
      return;
    }
    continuous = (time - _when).inMilliseconds < 350;
    if (continuous) _relay?.source = IatSource.tap;
    _lift();
    if (!continuous && _listening) finish();
    notifyListeners();
  }

  void cancelPointer(int id) {
    if (id == _pointer) end();
  }

  void _lift() {
    _pointer = null;
    holding = false;
    dragCancel = false;
    _release?.complete();
    _release = null;
  }

  void finish() {
    if (_listening) {
      unawaited(device.invokeMethod<void>('finish'));
    }
  }

  void single() {
    if (active) return;
    continuous = false;
    _run();
  }

  void resume() {
    if (paused) _run();
  }

  void end({bool pause = false}) {
    stopPrompt();
    _relay?.cancel();
    _relay = null;
    if (!active) return;
    _startGuard?.cancel();
    level = 0;
    ++_epoch;
    _listening = false;
    _lift();
    draft = '';
    unawaited(device.invokeMethod<void>('cancel'));
    if (!pause) continuous = false;
    _set(pause ? Phase.paused : Phase.idle);
  }

  Future<void> _run() async {
    stopPrompt();
    var source = paused
        ? IatSource.resume
        : holding
        ? IatSource.hold
        : IatSource.shortcut;
    final id = ++_epoch;
    final startedDown = holding;
    bool valid() => id == _epoch;
    _set(Phase.permission);
    try {
      final granted = await device
          .invokeMethod<bool>('permission')
          .timeout(const Duration(seconds: 20), onTimeout: () => false);
      if (!valid()) return;
      if (granted != true) throw MemoryError('未获得麦克风权限，可以改用键盘输入');
      if (startedDown && !continuous && !holding) {
        throw MemoryError('麦克风已就绪，请重新按住说话');
      }
      do {
        draft = '';
        level = 0;
        final private = localOnly || store.flag('privacy');
        final useSystem = !private && !xunfei.enabled && store.flag('system');
        final relay = xunfei.start(
          private: private,
          source: source == IatSource.hold && continuous
              ? IatSource.tap
              : source,
          report: (status) {
            if (valid()) {
              engine = status;
              notifyListeners();
            }
          },
        );
        _relay = relay;
        relay?.onFinal = () {
          if (valid() && _relay == relay && !holding) finish();
        };
        engine = private
            ? '仅本机 · 离线听写'
            : useSystem
            ? '系统识别'
            : xunfei.status;
        _set(Phase.preparing);
        _listening = true;
        _startGuard = Timer(const Duration(seconds: 7), () {
          if (!valid() || !_listening || phase != Phase.preparing) return;
          end(pause: continuous);
          notice('麦克风没有响应，请检查录音权限后重试，也可改用打字');
        });
        final localResult = await device.invokeMethod<String>(
          'listen',
          relay == null ? !useSystem : {'stream': relay.id},
        );
        if (!valid()) return;
        _startGuard?.cancel();
        _listening = false;
        if (localResult == null) break;
        if (relay != null) _set(Phase.thinking);
        final result = relay == null
            ? localResult
            : await relay.finish(localResult);
        if (!valid()) return;
        _relay = null;
        draft = result.trim();
        notifyListeners();
        if (_release != null) await _release!.future;
        if (!valid()) return;
        if (draft.isEmpty) {
          if (continuous) end(pause: true);
          notice('没有听清，可以再说一次');
          break;
        }
        _set(Phase.thinking);
        final reply = await submit(draft, valid);
        if (!valid()) return;
        if (audible) {
          _set(Phase.reading);
          final ok = await device
              .invokeMethod<bool>(
                'speak',
                brief(reply.text, 120).replaceAll(' › ', '的'),
              )
              .timeout(const Duration(seconds: 25), onTimeout: () => false);
          if (!valid()) return;
          if (ok != true && audible) notice('手机暂无可用的离线中文朗读，已显示文字回复');
        }
        // Item candidates can be selected on the next voice turn.
        if (reply.failed ||
            reply.choose && !reply.itemResult ||
            reply.clarify ||
            !continuous) {
          break;
        }
        source = IatSource.next;
        // Don't feed the end of the speaker's audio back to the detector.
        if (audible && xunfei.enabled && !localOnly) {
          await Future<void>.delayed(const Duration(milliseconds: 230));
        }
      } while (valid());
    } catch (e) {
      if (valid()) notice(failure(e));
    } finally {
      if (valid()) end();
    }
  }

  @override
  void dispose() {
    _relay?.cancel();
    _relay = null;
    _startGuard?.cancel();
    stopPrompt();
    ++_epoch;
    _lift();
    if (active) unawaited(device.invokeMethod<void>('cancel'));
    super.dispose();
  }
}
