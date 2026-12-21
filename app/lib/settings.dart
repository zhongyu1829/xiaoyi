part of 'main.dart';

class Settings extends StatefulWidget {
  final HomeState home;
  const Settings(this.home, {super.key});
  @override
  State<Settings> createState() => _SettingsState();
}

class _SettingsState extends State<Settings> {
  HomeState get home => widget.home;
  MemoryStore get db => home.db;
  Cloud get cloud => home.cloud;

  Future<void> configure({bool enable = true}) async {
    String secret = '';
    bool remember = db.flag('remember') && cloud.key.isNotEmpty;
    final change = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          scrollable: true,
          title: const Text('联网 AI'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                '使用通义千问北京地域的 Qwen3.5-Flash。需要理解的输入文字和主动识别的图片会发送给服务商，可能产生费用。',
              ),
              space,
              TextField(
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (s) => secret = s.trim(),
                decoration: InputDecoration(
                  labelText: cloud.key.isEmpty ? '专用 API 密钥' : '留空沿用当前密钥',
                ),
              ),
              CheckboxListTile(
                value: remember,
                contentPadding: EdgeInsets.zero,
                title: const Text('在这台手机记住'),
                onChanged: (v) => set(() => remember = v == true),
              ),
              const Text('默认仅当前应用进程可用。记住后密钥由安卓密钥库加密保存，不随备份导出。', style: small),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(enable ? '开启' : '保存'),
            ),
          ],
        ),
      ),
    );
    if (change != true || !mounted) return;
    if (secret.isEmpty) secret = cloud.key;
    if (secret.isEmpty || secret.contains(RegExp(r'\s'))) {
      home.notice('请填写有效的 API 密钥');
      return;
    }
    try {
      await device.invokeMethod<void>('saveKey', remember ? secret : '');
      cloud.key = secret;
      await db.setOption('remember', remember ? '1' : '0');
      await db.setOption('cloud', enable ? '1' : '0');
    } catch (e) {
      home.notice(failure(e));
    }
  }

  Future<void> budget() async {
    var value = cloud.budget;
    final changed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('每月提醒金额'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextFormField(
              initialValue: '$value',
              decoration: const InputDecoration(suffixText: '元'),
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              onChanged: (s) => value = double.tryParse(s) ?? -1,
            ),
            space,
            const Text('估算达到此值后暂停请求。可提高金额继续，服务商实际账单可能不同。', style: small),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (changed != true || !mounted) return;
    if (!value.isFinite || value <= 0) {
      home.notice('请填写大于 0 的金额');
      return;
    }
    await db.setOption('budget', '$value');
  }

  Future<void> backup(bool save) async {
    var first = '', second = '', error = '';
    final accepted = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(save ? '导出加密备份' : '恢复备份'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                save
                    ? '包括所有本机记录、历史和照片。请保管好密码，遗忘后无法找回。'
                    : '输入导出时使用的密码，再选择 .xybackup 文件。',
              ),
              space,
              TextField(
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                onChanged: (s) => first = s,
                decoration: InputDecoration(
                  labelText: save ? '密码，至少 8 位' : '备份密码',
                ),
              ),
              if (save) ...[
                space,
                TextField(
                  obscureText: true,
                  enableSuggestions: false,
                  autocorrect: false,
                  onChanged: (s) => second = s,
                  decoration: const InputDecoration(labelText: '再次输入密码'),
                ),
              ],
              if (error.isNotEmpty)
                Text(error, style: const TextStyle(color: Colors.red)),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () {
                if (first.isEmpty ||
                    save && (first.trim().length < 8 || first != second)) {
                  set(
                    () =>
                        error = first != second && save ? '两次输入不一致' : '请检查密码长度',
                  );
                } else {
                  Navigator.pop(c, true);
                }
              },
              child: Text(save ? '选择保存位置' : '选择文件'),
            ),
          ],
        ),
      ),
    );
    if (accepted != true || !mounted) return;
    final revision = db.revision;
    final owner = home;
    final store = db;
    final nav = Navigator.of(context);
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => PopScope(
          canPop: false,
          child: AlertDialog(
            content: Row(
              children: [
                const CircularProgressIndicator(),
                gap,
                Text(save ? '正在备份…' : '正在校验…'),
              ],
            ),
          ),
        ),
      ),
    );
    var open = true;
    Directory? stage;
    try {
      if (save) {
        final result = await device.invokeMethod<bool>('export', {
          'password': first,
          'payload': store.backupData(),
          'photos': store.library.entries.values
              .expand((m) => m.photos)
              .toSet()
              .toList(),
        });
        if (result == true) {
          await store.setOption('backup', stamp(DateTime.now()));
          owner.notice('已导出加密备份');
        }
      } else {
        final data = await device.invokeMapMethod<String, String>('import', {
          'password': first,
        });
        if (data == null) return;
        stage = Directory(data['folder']!);
        if (!mounted) return;
        nav.pop();
        open = false;
        final ok = await confirm(
          context,
          '用备份替换本机记忆？',
          '备份已解密。恢复将覆盖当前的 ${store.library.entries.length} 条记录，无法撤销。建议先导出当前资料。',
          '替换并恢复',
        );
        if (!ok || !mounted) return;
        if (revision != store.revision) throw MemoryError('本机资料已更新，请重新操作');
        await store.restore(data['payload']!, stage);
        owner.turns.clear();
        owner.assistant.focus = '';
        owner.input.clear();
        owner.search.clear();
        owner.date = null;
        owner.notice('已恢复 ${store.library.entries.length} 条记录');
      }
    } catch (e) {
      owner.notice(failure(e));
    } finally {
      if (open && mounted) nav.pop();
      if (stage != null && p.basename(stage.path).startsWith('stage-')) {
        try {
          await stage.delete(recursive: true);
        } on FileSystemException {
          /* Temporary cache only. */
        }
      }
      owner._handleEntries();
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget title(String t) => Padding(
      padding: const EdgeInsets.fromLTRB(3, 22, 0, 9),
      child: Text(t, style: small),
    );
    Widget toggle(
      IconData icon,
      String name,
      bool value,
      ValueChanged<bool> action, {
      String? note,
    }) => SwitchListTile(
      value: value,
      onChanged: action,
      secondary: Icon(icon, color: teal),
      title: Text(name),
      subtitle: note == null ? null : Text(note, style: small),
    );
    return ListView(
      padding: inset,
      children: [
        const SizedBox(height: 18),
        const Text(
          '设置',
          style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
        ),
        title('语音与智能'),
        panel(
          Column(
            children: [
              toggle(
                Icons.volume_up_outlined,
                '语音播报',
                db.flag('speak', true),
                (v) => db.setOption('speak', v ? '1' : '0'),
                note: '优先用手机离线中文音色。缺少音色时只朗读常用提示，打字默认静音',
              ),
              toggle(
                Icons.mic_none_rounded,
                '优先使用系统识别',
                db.flag('system'),
                (v) async {
                  if (v &&
                      !await confirm(
                        context,
                        '使用系统语音服务？',
                        '手机可能将音频传给系统语音服务商。仅本机模式始终使用内置离线识别。',
                        '允许',
                      )) {
                    return;
                  }
                  await db.setOption('system', v ? '1' : '0');
                },
                note: '默认使用内置中文识别。系统识别启动失败时自动切回内置识别。',
              ),
              toggle(Icons.cloud_outlined, '联网 AI', cloud.enabled, (v) {
                if (v) {
                  configure();
                } else {
                  db.setOption('cloud', '0');
                }
              }),
              if (cloud.key.isNotEmpty)
                ListTile(
                  title: const Text('管理 API 密钥'),
                  subtitle: Text(db.flag('remember') ? '本机加密保存' : '仅本次使用'),
                  onTap: () => configure(enable: cloud.enabled),
                  trailing: TextButton(
                    onPressed: () async {
                      if (!await confirm(
                        context,
                        '移除密钥？',
                        '本机不再保留此密钥，联网 AI 将关闭。',
                        '移除',
                      )) {
                        return;
                      }
                      try {
                        await device.invokeMethod<void>('saveKey', '');
                        cloud.key = '';
                        await db.setOption('cloud', '0');
                        await db.setOption('remember', '0');
                      } catch (e) {
                        home.notice(failure(e));
                      }
                    },
                    child: const Text('移除'),
                  ),
                ),
              const Divider(height: 1, indent: 15, endIndent: 15),
              ListTile(
                title: Text('本月估算  ·  ${cloud.calls} 次'),
                subtitle: Text(cloud.paused ? '已暂停，点此调整提醒值' : '达到提醒金额后暂停'),
                trailing: Text(
                  '¥${cloud.cost.toStringAsFixed(4)} / ¥${cloud.budget}',
                  style: heavy,
                ),
                onTap: budget,
              ),
            ],
          ),
        ),
        title('本机资料'),
        panel(
          Column(
            children: [
              ListTile(
                leading: const Icon(Icons.file_upload_outlined),
                title: const Text('导出加密备份'),
                subtitle: Text(db.option('backup', '还未备份')),
                onTap: () => backup(true),
                trailing: const Icon(Icons.chevron_right),
              ),
              ListTile(
                leading: const Icon(Icons.restore_outlined),
                title: const Text('恢复备份'),
                onTap: () => backup(false),
                trailing: const Icon(Icons.chevron_right),
              ),
            ],
          ),
        ),
        title('桌面小组件'),
        panel(
          const Padding(
            padding: EdgeInsets.all(19),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                Text('说一句', style: heavy),
                Text('拍照', style: heavy),
                Text('搜索', style: heavy),
              ],
            ),
          ),
        ),
        space,
        const Text(
          '长按安卓桌面空白处，在小组件中选择「小忆」。\n\n记录保存在这台手机。卸载应用会清除资料，请定期导出备份并另存一份。',
          style: small,
        ),
        space,
      ],
    );
  }
}
