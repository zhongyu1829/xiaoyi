import 'dart:convert';

import 'cloud.dart';
import 'iat.dart';
import 'memory.dart';
import 'store.dart';

/// Only the explicitly listed service preferences may be imported. Credentials
/// have their own Android Keystore-backed path and are never SQLite options.
class ServiceConfig {
  ServiceConfig._(this.options, this._qwen, this._speech);
  final Map<String, String> options;
  final String? _qwen;
  final IatKeys? _speech;
  static const maxBytes = 32768;
  static const template = '''# 小忆配置，等号后填入自己的密钥。不用的行可删掉。
千问APIKey=
讯飞AppID=
讯飞APIKey=
讯飞APISecret=
# 可选项，去掉行首的 # 后生效
# 助手模式=智能
# 理解模型=Flash
# 回答模型=Flash
# 每月预算=5
# 讯飞每日上限=500
# 语音播报=开
''';

  static String _normal(String key) =>
      key.toLowerCase().replaceAll(RegExp(r'[\s._\-]'), '');

  static String? _field(String key) => switch (_normal(key)) {
    '千问apikey' ||
    '千问密钥' ||
    '千问api' ||
    '大模型apikey' ||
    '模型apikey' ||
    '通义千问apikey' ||
    '百炼apikey' ||
    'qwenapikey' ||
    'qwenkey' ||
    'dashscopeapikey' ||
    'bailianapikey' => 'qwen',
    '讯飞appid' ||
    '讯飞应用id' ||
    'appid' ||
    'xfyunappid' ||
    'iatappid' ||
    'xfappid' ||
    'iflytekappid' => 'appId',
    '讯飞apikey' ||
    'xfyunapikey' ||
    'iatapikey' ||
    'xfapikey' ||
    'iflytekapikey' => 'iatKey',
    '讯飞apisecret' ||
    'apisecret' ||
    'xfyunapisecret' ||
    'iatapisecret' ||
    'xfapisecret' ||
    'iflytekapisecret' => 'secret',
    'apikey' => 'key',
    '助手模式' || '模式' || 'mode' || 'assistantmode' => 'mode',
    '模型' ||
    '理解模型' ||
    '理解与识图模型' ||
    'model' ||
    'qwenmodel' ||
    'understanding' ||
    'understandingmodel' => 'understanding',
    '回答模型' ||
    '回复模型' ||
    'answering' ||
    'answermodel' ||
    'answeringmodel' => 'answering',
    '每月预算' || '月预算' || '每月提醒金额' || 'budget' || 'monthlybudget' => 'budget',
    '讯飞每日上限' ||
    '每日上限' ||
    '讯飞上限' ||
    'iatlimit' ||
    'xfyunlimit' ||
    'xfyundailylimit' => 'iatLimit',
    '语音播报' || '播报' || 'speak' || 'tts' => 'speak',
    '联网ai' || 'cloud' || 'qwenenabled' => 'cloud',
    '讯飞听写' || '讯飞双引擎' || 'iat' || 'xfyunenabled' => 'iat',
    '系统识别' || '优先使用系统识别' || 'system' || 'systemspeech' => 'system',
    '听写引擎' || '语音识别' || '语音引擎' || 'speechengine' => 'engine',
    _ => null,
  };

  static Map<String, String> _read(String input) {
    if (input.length > maxBytes || utf8.encode(input).length > maxBytes) {
      throw MemoryError('配置文件请控制在 32 KB 以内');
    }
    final raw = input.replaceFirst('\ufeff', '').trim();
    final fields = <String, String>{};
    void put(String key, String value, int line) {
      final field = _field(key);
      if (field == null) throw MemoryError('第 $line 项无法识别，请对照模板检查字段名');
      if (value.isEmpty) return;
      if (fields.containsKey(field)) throw MemoryError('第 $line 项有重复字段，请只保留一份');
      fields[field] = value;
    }

    if (raw.startsWith('{')) {
      try {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        var i = 0;
        for (final entry in data.entries) {
          final value = entry.value;
          if (value is Map) {
            for (final inner in value.entries) {
              put(
                '${entry.key}${inner.key}',
                inner.value.toString().trim(),
                ++i,
              );
            }
          } else if (value != null) {
            put(entry.key, value.toString().trim(), ++i);
          }
        }
      } on MemoryError {
        rethrow;
      } catch (_) {
        throw MemoryError('JSON 格式错误，请检查引号和逗号');
      }
    } else if (RegExp(r'^sk-[A-Za-z0-9_-]+$').hasMatch(raw)) {
      put('千问APIKey', raw, 1);
    } else {
      final lines = const LineSplitter().convert(raw);
      for (int i = 0; i < lines.length; i++) {
        final line = lines[i].trim();
        if (line.isEmpty || line.startsWith('#') || line.startsWith('//')) {
          continue;
        }
        final match = RegExp(r'^([^=：:]+)[=：:](.*)$').firstMatch(line);
        if (match == null) throw MemoryError('第 ${i + 1} 行请用「字段名=内容」');
        var value = match[2]!.trim();
        if (value.length >= 2 &&
            (value.startsWith('"') && value.endsWith('"') ||
                value.startsWith("'") && value.endsWith("'"))) {
          value = value.substring(1, value.length - 1).trim();
        }
        put(match[1]!, value, i + 1);
      }
    }
    final key = fields.remove('key');
    if (key != null) {
      final speech =
          fields.containsKey('secret') || fields.containsKey('appId');
      final name = speech && !key.startsWith('sk-') ? 'iatKey' : 'qwen';
      if (fields.containsKey(name)) {
        throw MemoryError('请分别注明千问 APIKey 和讯飞 APIKey');
      }
      fields[name] = key;
    }
    if (fields.isEmpty) throw MemoryError('没有读到配置，请填入密钥或设置项');
    return fields;
  }

  static String _switch(String value) => switch (value.toLowerCase()) {
    '开' || '开启' || '是' || '1' || 'true' || 'on' || 'yes' => '1',
    '关' || '关闭' || '否' || '0' || 'false' || 'off' || 'no' => '0',
    _ => throw MemoryError('开关项请填写「开」或「关」'),
  };
  static String _model(String value, bool answer) {
    final text = _normal(value);
    if (answer && ['local', '本机回答', '本地', '本机'].contains(text)) return 'local';
    for (final model in AiModel.values) {
      if ([model.name, _normal(model.id), 'qwen${model.name}'].contains(text)) {
        return model.id;
      }
    }
    throw MemoryError('模型仅支持 Flash 或 Plus，回答模型也可以选本机');
  }

  factory ServiceConfig.parse(String input, Cloud cloud) {
    final db = cloud.store;
    final fields = _read(input);
    final prefs = <String, String>{};
    final key = fields['qwen'];
    final speech = IatKeys(
      fields['appId'] ?? '',
      fields['iatKey'] ?? '',
      fields['secret'] ?? '',
    );
    final hasSpeech = [
      speech.appId,
      speech.key,
      speech.secret,
    ].any((v) => v.isNotEmpty);
    if (key != null) {
      if (!RegExp(r'^sk-[a-zA-Z0-9_-]+$').hasMatch(key) || key.length > 512) {
        throw MemoryError('千问密钥格式错误，请填写 sk- 开头的百炼 API Key');
      }
      prefs['remember'] = '1';
      prefs['cloud'] = '1';
    }
    if (hasSpeech) {
      if (!speech.valid ||
          [
            speech.appId,
            speech.key,
            speech.secret,
          ].any((v) => !RegExp(r'^[a-zA-Z0-9_+=./-]+$').hasMatch(v))) {
        throw MemoryError('请完整填写讯飞 AppID、APIKey 和 APISecret，检查空格或占位符');
      }
      prefs.addAll({'iatConfigured': '1', 'iatAuth': '0', 'iat': '1'});
    }
    if (fields['mode'] case final String value) {
      final mode = AssistantMode.values
          .where(
            (m) =>
                [m.name, m.label, '${m.label}模式'].contains(value.toLowerCase()),
          )
          .firstOrNull;
      if (mode == null) throw MemoryError('助手模式请选择经济、智能或离线');
      prefs['mode'] = mode.name;
    }
    for (final name in ['understanding', 'answering']) {
      if (fields[name] case final String value) {
        prefs[name] = _model(value, name == 'answering');
      }
    }
    if (fields['budget'] case final String value) {
      final n = double.tryParse(value);
      if (n == null || !n.isFinite || n <= 0) {
        throw MemoryError('每月预算请填写大于 0 的金额');
      }
      prefs['budget'] = n.toString();
    }
    if (fields['iatLimit'] case final String value) {
      final n = int.tryParse(value);
      if (n == null || n < 1 || n > 500) {
        throw MemoryError('讯飞每日上限请填写 1 到 500 的整数');
      }
      prefs['iatLimit'] = n.toString();
    }
    for (final name in ['speak', 'cloud', 'iat', 'system']) {
      if (fields[name] case final String v) prefs[name] = _switch(v);
    }
    if (fields['engine'] case final String v) {
      if (fields.containsKey('iat') || fields.containsKey('system')) {
        throw MemoryError('请只指定一种听写引擎');
      }
      final engine = switch (v.toLowerCase()) {
        'xfyun' || 'iat' || '讯飞' || '讯飞双引擎' => 'iat',
        '本机' || '离线' || '内置' || 'offline' || 'local' => 'local',
        '系统' || '系统识别' || 'system' => 'system',
        _ => throw MemoryError('听写引擎请选择讯飞、系统或离线'),
      };
      prefs['iat'] = engine == 'iat' ? '1' : '0';
      prefs['system'] = engine == 'system' ? '1' : '0';
    }
    if (prefs['system'] == '1' &&
        fields.containsKey('system') &&
        !fields.containsKey('iat')) {
      prefs['iat'] = '0';
    }
    if (prefs['iat'] == '1' && prefs['system'] == '1') {
      throw MemoryError('讯飞与系统识别不能同时开启');
    }
    if (prefs['iat'] == '1') prefs['system'] = '0';
    if (prefs['cloud'] == '1' && key == null && cloud.key.isEmpty) {
      throw MemoryError('开启联网 AI 需要先填写千问 APIKey');
    }
    if (prefs['iat'] == '1' && !hasSpeech && !db.flag('iatConfigured')) {
      throw MemoryError('开启讯飞听写需要完整的三项凭据');
    }
    return ServiceConfig._(
      Map.unmodifiable(prefs),
      key,
      hasSpeech ? speech : null,
    );
  }

  List<String> get preview => [
    if (_qwen != null) '千问密钥 · 已读取',
    if (_speech != null) '讯飞凭据 · 已读取 3 项',
    if (options['mode'] case final String v)
      '助手模式 · ${AssistantMode.values.byName(v).label}',
    if (options['understanding'] case final String v)
      '理解与识图 · ${AiModel.read(v)!.label}',
    if (options['answering'] case final String v)
      '回答模型 · ${AiModel.read(v)?.label ?? '本机'}',
    if (options['budget'] case final String v) '每月预算 · $v 元',
    if (options['iatLimit'] case final String v) '讯飞每日上限 · $v 次',
    for (final entry in const {
      'cloud': '联网 AI',
      'iat': '讯飞听写',
      'system': '系统识别',
      'speak': '语音播报',
    }.entries)
      if (options.containsKey(entry.key))
        '${entry.value} · ${options[entry.key] == '1' ? '开' : '关'}',
  ];
  bool get hasSecrets => _qwen != null || _speech != null;
  bool get usesRemoteSpeech =>
      options['iat'] == '1' || options['system'] == '1';

  Future<void> apply(
    Cloud cloud,
    Future<void> Function(Map<String, String>) saveKeys,
  ) async {
    final keys = <String, String>{
      if (_qwen != null) 'api': _qwen,
      if (_speech != null) 'iat': _speech.encode(),
    };
    await cloud.store.importSettings(options, () async {
      if (keys.isNotEmpty) await saveKeys(keys);
    });
    if (_qwen != null) cloud.key = _qwen;
  }
}
