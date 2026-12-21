import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'assistant.dart';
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

enum Phase { idle, preparing, listening, thinking, reading, paused }

/// The press and the recognizer finish independently. Never submit a partial
/// transcript, and wait for the finger to lift even if speech recognition ends.
class VoiceSession extends ChangeNotifier {
  final MemoryStore store;
  final Future<Reply> Function(String text, bool Function() valid) submit;
  final void Function(String text) notice;
  VoiceSession(this.store, this.submit, this.notice);
  Phase phase = Phase.idle;
  bool continuous = false, dragCancel = false, holding = false;
  String draft = '';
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
    if (kind == 'ready' || kind == 'partial') _set(Phase.listening);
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
    if (!active) return;
    ++_epoch;
    _listening = false;
    _lift();
    draft = '';
    unawaited(device.invokeMethod<void>('cancel'));
    if (!pause) continuous = false;
    _set(pause ? Phase.paused : Phase.idle);
  }

  Future<void> _run() async {
    final id = ++_epoch;
    final startedDown = holding;
    bool valid() => id == _epoch;
    _set(Phase.preparing);
    try {
      final granted = await device.invokeMethod<bool>('permission');
      if (!valid()) return;
      if (granted != true) throw MemoryError('未获得麦克风权限，可以改用键盘输入');
      if (startedDown && !continuous && !holding) {
        throw MemoryError('麦克风已就绪，请重新按住说话');
      }
      do {
        draft = '';
        _set(Phase.preparing);
        _listening = true;
        final result = await device.invokeMethod<String>(
          'listen',
          localOnly || !store.flag('system'),
        );
        if (!valid()) return;
        _listening = false;
        if (result == null) break;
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
          final ok = await device.invokeMethod<bool>(
            'speak',
            brief(reply.text, 120).replaceAll(' › ', '的'),
          );
          if (!valid()) return;
          if (ok != true && audible) notice('手机暂无可用的离线中文朗读，已显示文字回复');
        }
        if (reply.failed || reply.choose || reply.clarify || !continuous) break;
      } while (valid());
    } catch (e) {
      if (valid()) notice(failure(e));
    } finally {
      if (valid()) end();
    }
  }

  @override
  void dispose() {
    ++_epoch;
    _lift();
    if (active) unawaited(device.invokeMethod<void>('cancel'));
    super.dispose();
  }
}
