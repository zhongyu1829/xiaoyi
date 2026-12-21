part of 'main.dart';

class _ConfigImport extends StatefulWidget {
  const _ConfigImport(this.cloud);
  final Cloud cloud;
  @override
  State<_ConfigImport> createState() => _ConfigImportState();
}

class _ConfigImportState extends State<_ConfigImport> {
  ServiceConfig? _config;
  String? _error;
  bool _busy = false;

  Future<void> _read({required bool file}) async {
    if (_busy) return;
    setState(() {
      _error = null;
      _busy = true;
      _config = null;
    });
    try {
      final input = file
          ? await device.invokeMethod<String>('pickConfig')
          : (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      if (!mounted || file && input == null) return;
      if (input == null || input.trim().isEmpty) {
        throw MemoryError(file ? '文件是空的' : '请先复制配置文本');
      }
      _config = ServiceConfig.parse(input, widget.cloud);
    } on MemoryError catch (e) {
      _error = e.message;
    } catch (_) {
      _error = file ? '无法读取，请选择 32 KB 以内的 UTF-8 文本文件' : '请先复制配置，或改用文本文件';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _apply() async {
    final config = _config;
    if (config == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await config.apply(
        widget.cloud,
        (keys) => device.invokeMethod<void>('saveServiceKeys', keys),
      );
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '未能保存配置，请检查设备存储后重试';
        });
      }
    }
  }

  Future<void> _copyTemplate() async {
    try {
      await Clipboard.setData(
        const ClipboardData(text: ServiceConfig.template),
      );
      if (mounted) message(context, '已复制空白模板，填好后再粘贴导入');
    } catch (_) {
      if (mounted) message(context, '复制失败，请手动选择模板文字');
    }
  }

  @override
  Widget build(BuildContext context) {
    final config = _config;
    final db = widget.cloud.store;
    final offline =
        db.flag('privacy') ||
        (config?.options['mode'] ?? db.mode.name) == 'offline';
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        appBar: AppBar(title: const Text('导入模型与语音配置')),
        body: SafeArea(
          top: false,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 22),
            children: [
              const Text('千问和讯飞可分开导入。只更新你填写的项目，原有用量和隐私设置保持不变。', style: small),
              space,
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: _busy ? null : () => _read(file: false),
                      icon: const Icon(Icons.content_paste_rounded, size: 18),
                      label: const Text('粘贴文本'),
                    ),
                  ),
                  gap,
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: _busy ? null : () => _read(file: true),
                      icon: const Icon(Icons.folder_open_outlined, size: 18),
                      label: const Text('选择文件'),
                    ),
                  ),
                ],
              ),
              space,
              if (_busy) const LinearProgressIndicator(),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              if (config != null) ...[
                panel(
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('确认要更新的项目', style: heavy),
                        const SizedBox(height: 10),
                        for (final line in config.preview)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.check_circle_outline,
                                  size: 17,
                                  color: teal,
                                ),
                                gap,
                                Expanded(child: Text(line)),
                              ],
                            ),
                          ),
                        const Divider(height: 24),
                        if (config.hasSecrets)
                          const Text(
                            '新密钥会替换对应的旧密钥，并加密保存在这台手机上。密钥有效性在首次调用时验证。',
                            style: small,
                          ),
                        if (config.usesRemoteSpeech)
                          const Text('开启讯飞或系统识别后，语音可能发送给对应的服务商。', style: small),
                        if (config.options['cloud'] == '1' ||
                            config.options['mode'] == 'smart')
                          const Text(
                            '开启联网 AI 后，相关内容可能发送给千问并产生费用。',
                            style: small,
                          ),
                        if (offline)
                          const Text(
                            '当前处于离线或隐私模式，联网功能保持暂停。',
                            style: TextStyle(color: teal),
                          ),
                      ],
                    ),
                  ),
                ),
                space,
                FilledButton(
                  onPressed: _busy ? null : _apply,
                  child: const Text('确认导入'),
                ),
                space,
              ],
              if (config == null)
                panel(
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Expanded(child: Text('配置模板', style: heavy)),
                            TextButton.icon(
                              onPressed: _busy ? null : _copyTemplate,
                              icon: const Icon(Icons.copy, size: 16),
                              label: const Text('复制模板'),
                            ),
                          ],
                        ),
                        const SelectableText(
                          ServiceConfig.template,
                          style: TextStyle(fontSize: 14, height: 1.6),
                        ),
                        const Divider(),
                        const Text(
                          '可单独粘贴千问 sk- 开头的密钥。讯飞需要一起填写三项凭据。支持等号、冒号及 UTF-8 文本文件。',
                          style: small,
                        ),
                      ],
                    ),
                  ),
                ),
              space,
              const Text(
                '小忆只在你点粘贴时读取剪贴板。配置原文不会写入对话记录或记忆备份。导入后请妥善保管原文件。',
                style: small,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
