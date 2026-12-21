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
  Xunfei get iat => home.voice.xunfei;

  Future<void> importServices() async {
    final owner = home;
    owner.voice.end();
    final saved = await Navigator.of(
      context,
    ).push<bool>(MaterialPageRoute(builder: (_) => _ConfigImport(owner.cloud)));
    if (!mounted) return;
    if (saved == true) {
      owner.redraw();
      owner.notice(db.forceOffline ? '配置已导入，当前仍只用本机' : '配置已导入，可直接使用');
    }
    owner._handleEntries();
  }

  Future<void> showIatHistory() async {
    try {
      final rows = await db.iatAttempts();
      if (!mounted) return;
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (c) => SafeArea(
          top: false,
          child: SizedBox(
            height: MediaQuery.sizeOf(c).height * .70,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: inset,
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '讯飞调用明细',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 20,
                          ),
                        ),
                      ),
                      Text(
                        '今日 ${iat.used} / ${iat.limit} 次',
                        style: const TextStyle(
                          color: teal,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 10, 20, 15),
                  child: Text(
                    '近 7 天 · 北京时间。仅统计本机尝试连接的次数，实际用量以讯飞控制台为准。不保存录音和文字。',
                    style: small,
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: rows.isEmpty
                      ? const Center(
                          child: Text('暂无明细，升级前的调用只有次数', style: small),
                        )
                      : ListView.separated(
                          itemCount: rows.length,
                          separatorBuilder: (_, __) =>
                              const Divider(indent: 20, height: 1),
                          itemBuilder: (_, index) {
                            final row = rows[index];
                            final time = DateTime.fromMillisecondsSinceEpoch(
                              row['at'] as int,
                              isUtc: true,
                            ).add(const Duration(hours: 8));
                            final when =
                                '${stamp(time).substring(5)}:${time.second.toString().padLeft(2, '0')}';
                            final outcome =
                                row['outcome'] as String? ?? '未收到最终结果';
                            final ms = row['audioMs'] as int?;
                            return ListTile(
                              contentPadding: inset,
                              leading: CircleAvatar(
                                radius: 18,
                                backgroundColor: tint,
                                child: Icon(
                                  row['source'] == IatSource.next.label
                                      ? Icons.replay_rounded
                                      : Icons.mic_none_rounded,
                                  color: teal,
                                  size: 21,
                                ),
                              ),
                              title: Text(
                                row['source'] as String,
                                style: heavy,
                              ),
                              subtitle: Text(outcome, style: small),
                              trailing: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(when, style: small),
                                  if (ms != null)
                                    Text(
                                      '已发 ${(ms / 1000).toStringAsFixed(2)} 秒',
                                      style: small,
                                    ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        ),
      );
    } catch (e) {
      if (mounted) home.notice(failure(e));
    }
  }

  Future<void> configureSpeech() async {
    var appId = '', key = '', secret = '', limit = iat.limit.toString();
    String? error;
    final configured = iat.configured;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) {
          Widget field(
            String name,
            ValueChanged<String> update, {
            bool hidden = false,
          }) => Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: TextField(
              obscureText: hidden,
              enableSuggestions: false,
              autocorrect: false,
              onChanged: (v) => update(v.trim()),
              decoration: InputDecoration(labelText: name),
            ),
          );
          return AlertDialog(
            scrollable: true,
            title: const Text('讯飞语音听写'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('开启后，每句录音会发给讯飞，手机同步离线听写。断网或达到上限时只用本机。'),
                space,
                Text(
                  configured ? '三项留空可沿用原密钥。' : '填写讯飞开放平台「语音听写（流式版）」的三项凭据。',
                  style: small,
                ),
                space,
                field('AppID', (v) => appId = v),
                field('APIKey', (v) => key = v, hidden: true),
                field('APISecret', (v) => secret = v, hidden: true),
                TextFormField(
                  initialValue: limit,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: '每日调用上限（1 至 500）',
                  ),
                  onChanged: (v) => limit = v.trim(),
                ),
                const SizedBox(height: 8),
                const Text(
                  '额度和费用以讯飞控制台为准。这里只统计本机尝试次数，按北京时间换日。密钥在手机加密保存，不随备份导出。',
                  style: small,
                ),
                if (error != null)
                  Text(
                    error!,
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                  ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () {
                  final n = int.tryParse(limit);
                  if (n == null || n < 1 || n > 500) {
                    set(() => error = '请填写 1 到 500 之间的整数');
                    return;
                  }
                  if ((!configured ||
                          [appId, key, secret].any((v) => v.isNotEmpty)) &&
                      !IatKeys(appId, key, secret).valid) {
                    set(() => error = '请完整填写三项凭据');
                    return;
                  }
                  Navigator.pop(ctx, true);
                },
                child: const Text('开启双引擎'),
              ),
            ],
          );
        },
      ),
    );
    if (accepted != true || !mounted) return;
    try {
      if (appId.isNotEmpty) {
        await device.invokeMethod<void>(
          'saveIat',
          IatKeys(appId, key, secret).encode(),
        );
        await db.setOption('iatConfigured', '1');
        await db.setOption('iatAuth', '0');
      }
      await db.setOption('iatLimit', limit);
      await db.setOption('system', '0');
      await db.setOption('iat', '1');
    } catch (e) {
      if (mounted) home.notice(failure(e));
    }
  }

  Future<void> removeSpeech() async {
    if (!await confirm(context, '移除讯飞密钥？', '将关闭讯飞听写，保留本机离线识别。', '移除') ||
        !mounted) {
      return;
    }
    try {
      await db.setOption('iat', '0');
      await device.invokeMethod<void>('saveIat', '');
      await db.setOption('iatConfigured', '0');
    } catch (e) {
      if (mounted) home.notice(failure(e));
    }
  }

  Future<void> selectMode() async {
    final choice = await showModalBottomSheet<AssistantMode>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        top: false,
        child: ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 20),
          children: [
            const Padding(
              padding: inset,
              child: Text(
                '选择助手模式',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
            ),
            space,
            for (final mode in AssistantMode.values)
              ListTile(
                leading: Icon(switch (mode) {
                  AssistantMode.economy => Icons.eco_outlined,
                  AssistantMode.smart => Icons.auto_awesome_outlined,
                  AssistantMode.offline => Icons.cloud_off_outlined,
                }),
                title: Text('${mode.label}模式', style: heavy),
                subtitle: Text(mode.description),
                trailing: mode == db.mode
                    ? const Icon(Icons.check_circle, color: teal)
                    : null,
                onTap: () => Navigator.pop(sheet, mode),
              ),
            const Divider(),
            const Padding(
              padding: inset,
              child: Text(
                '智能模式可发送本轮原话、当前物品名、是否已有位置和上次修改的字段。照片仍需单独确认。隐私模式和「仅本机」始终优先。',
                style: small,
              ),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null || choice == db.mode) return;
    await db.setOption('mode', choice.name);
    if (!mounted) return;
    if (db.flag('privacy')) {
      home.notice('已切换，隐私模式仍然只用本机');
    } else if (choice == AssistantMode.smart && !cloud.configured) {
      home.notice('开启下方「联网 AI」后可用千问，目前使用本机');
    }
  }

  Future<void> selectModel({required bool answer}) async {
    final current = answer ? cloud.answering : cloud.understanding;
    final selection = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(answer ? '回答模型' : '理解与识图模型'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              answer
                  ? '选联网模型后，可发送问题、这段对话最近两轮非私密闲聊和命中的非私密生活摘要。物品位置由手机填入。每轮可能增加一次收费请求。'
                  : '用于理解口语、提取检索词、整理记录和经确认的识图。智能模式还会参考当前物品和上次修改字段。',
              style: small,
            ),
            space,
            for (final model in <AiModel?>[if (answer) null, ...AiModel.values])
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(model?.label ?? '本机回答'),
                subtitle: Text(
                  model == null
                      ? '无额外请求'
                      : model == AiModel.flash
                      ? '省费用，适合日常使用'
                      : '适合复杂问题，单价更高',
                ),
                trailing: current == model
                    ? const Icon(Icons.check_circle, color: teal)
                    : null,
                onTap: () => Navigator.pop(ctx, model?.id ?? 'local'),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (selection == null || !mounted) return;
    await db.setOption(answer ? 'answering' : 'understanding', selection);
    if (mounted && !cloud.configured && selection != 'local') {
      home.notice('已选择模型，开启联网 AI 后生效');
    }
  }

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
                '使用阿里云百炼北京地域。需要理解的问题、主动识别的缩略图，以及选择联网回答时的相关非私密摘要会发送给服务商，可能产生费用。',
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
                    ? '包括本机记忆、位置历史和已存照片。对话和密钥不进备份。请保管好密码。'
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
        Row(
          children: [
            const Expanded(
              child: Text(
                '设置',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
              ),
            ),
            TextButton.icon(
              onPressed: importServices,
              icon: const Icon(Icons.file_download_outlined, size: 20),
              label: const Text('导入配置'),
            ),
          ],
        ),
        title('语音与隐私'),
        panel(
          Column(
            children: [
              toggle(
                Icons.privacy_tip_outlined,
                '隐私模式',
                db.flag('privacy'),
                (v) async {
                  await db.setOption('privacy', v ? '1' : '0');
                  if (mounted) {
                    home.local = v;
                    home.voice.localOnly = v;
                    home.redraw();
                  }
                },
                note: '只用内置听写和本机回答，暂停讯飞、系统识别和联网 AI，不保留新对话。',
              ),
              toggle(
                Icons.volume_up_outlined,
                '语音播报',
                db.flag('speak', true),
                (v) => db.setOption('speak', v ? '1' : '0'),
                note: '优先用手机离线中文音色。缺少音色时只朗读常用提示，打字默认静音',
              ),
              toggle(
                Icons.graphic_eq_rounded,
                '讯飞双引擎',
                iat.selected,
                (v) async {
                  if (v) {
                    await configureSpeech();
                  } else {
                    await db.setOption('iat', '0');
                  }
                },
                note: db.forceOffline || iat.enabled
                    ? iat.status
                    : '联网优先讯飞，失败自动使用本机结果',
              ),
              if (iat.configured)
                ListTile(
                  leading: const Icon(Icons.key_outlined),
                  title: const Text('讯飞密钥与每日上限'),
                  subtitle: Text('今日已尝试 ${iat.used} / ${iat.limit} 次'),
                  onTap: configureSpeech,
                  trailing: TextButton(
                    onPressed: removeSpeech,
                    child: const Text('移除'),
                  ),
                ),
              ListTile(
                leading: const Icon(Icons.history_rounded, color: teal),
                title: const Text('讯飞调用明细'),
                subtitle: const Text('查看时间、触发方式和结果', style: small),
                trailing: const Icon(Icons.chevron_right),
                onTap: showIatHistory,
              ),
              if (!iat.selected)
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
                  note: db.forceOffline
                      ? '当前只使用内置离线中文识别'
                      : '默认使用内置中文识别。系统识别启动失败时自动切回内置识别。',
                ),
            ],
          ),
        ),
        title('理解与回答'),
        panel(
          Column(
            children: [
              ListTile(
                leading: const Icon(Icons.tune_rounded),
                title: const Text('助手模式'),
                subtitle: Text(
                  '${db.mode.label}模式${cloud.smart && !cloud.configured ? ' · 待开启联网 AI' : ''}',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: selectMode,
              ),
              toggle(
                Icons.cloud_outlined,
                '联网 AI',
                cloud.configured,
                (v) {
                  if (v) {
                    configure();
                  } else {
                    db.setOption('cloud', '0');
                  }
                },
                note: db.flag('privacy')
                    ? '隐私模式已暂停所有联网请求'
                    : db.forceOffline
                    ? '离线模式已暂停所有联网请求'
                    : '使用阿里云百炼北京地域密钥',
              ),
              ListTile(
                leading: const Icon(Icons.psychology_outlined, color: teal),
                title: const Text('理解与识图模型'),
                subtitle: Text(cloud.understanding.label),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => selectModel(answer: false),
              ),
              ListTile(
                leading: const Icon(Icons.forum_outlined, color: teal),
                title: const Text('回答模型'),
                subtitle: Text(cloud.answering?.label ?? '本机回答'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => selectModel(answer: true),
              ),
              if (cloud.key.isNotEmpty)
                ListTile(
                  title: const Text('管理 API 密钥'),
                  subtitle: Text(db.flag('remember') ? '本机加密保存' : '仅本次使用'),
                  onTap: () => configure(enable: cloud.configured),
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
                leading: const Icon(Icons.history_rounded),
                title: const Text('对话记录'),
                subtitle: const Text('保留 30 天，仅存本机，不随备份导出'),
                onTap: home.openHistory,
                trailing: const Icon(Icons.chevron_right),
              ),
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
