# 小忆 Android

2026-12-21 · v0.1.2 个人测试版 · Android 8.0 及以上

## 运行

本地开发使用 Flutter 3.32.8、Dart 3.8.1、JDK 21 和 Android SDK。工程只生成 Android 目标。以下命令在 `app` 目录执行。

首次构建自动从 [Vosk 官方模型库](https://alphacephei.com/vosk/models)获取 `vosk-model-small-cn-0.22.zip`，校验 SHA-256 后打入 APK。模型约 42 MiB，使用 [Apache 2.0 许可](android/app/src/main/assets/LICENSE-Apache-2.0.txt)。如果构建机无法自动获取，可将[原始压缩包](https://alphacephei.com/vosk/models/vosk-model-small-cn-0.22.zip)放进 `android/app/src/main/assets` 后重试。用户手机无需再下载模型。

拍照找物使用 [MediaPipe Image Embedder](https://developers.google.com/edge/mediapipe/solutions/vision/image_embedder) 的 MobileNet V3 Small 模型，在 Android 端用 [LiteRT](https://ai.google.dev/edge/litert/android) 比较图片特征。构建时也会下载并校验[约 4 MB 的模型文件](https://storage.googleapis.com/mediapipe-models/image_embedder/mobilenet_v3_small/float32/1/mobilenet_v3_small.tflite)。可提前放到 `android/app/src/main/assets/mobilenet_v3_small.tflite`，许可为 Apache 2.0。

```powershell
flutter pub get
flutter analyze --no-pub lib test
flutter test --no-pub
flutter run
```

构建自用安装包并覆盖安装到已连接的设备。

```powershell
flutter build apk --release
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

应用包名为 `com.zhongyu.xiaoyi`。当前使用开发机的本地调试签名，供本人试用。更新时保留原签名和应用数据。更换签名前请先导出备份。安装包、密钥、构建日志和本地测试资料均不入库。

## 试用范围

拍照或输入「我的手机」可开始物品草稿。说出位置、名称、备注，输入方式可在同一页切换。说「保存」或点「记下」提交草稿，想修改字段可以点「修改」。明确陈述如「我的手机放在冰箱上」会直接保存并提供撤销。切回首页、结束对话、切换栏目或从对话页退到后台，会丢弃未保存的草稿和本轮上下文。暂停、改用打字和临时调用相机会保留草稿。

| 功能 | 试用方式 |
| --- | --- |
| 语音优先首页 | 按住约 350 毫秒进入单句，松开发送，上滑取消。轻点连续对话，等播报结束后再收音。支持暂停和结束。 |
| 本地对话 | 试试「充电宝放进蓝盒子了，耳机借给小王了」「蓝盒子搬到卧室衣柜了」「充电宝在哪」「它之前呢」。 |
| 记账与生活 | 输入「上周六给车换了机油，花了 350 元」，再问「上次保养花了多少」。用「刚才说错了，是 380 元」纠正金额。 |
| 照片和分享 | 首页拍照或从系统分享文字、图片到小忆。允许留空名称和位置。分享先预览，文字不会自动执行。记忆页右上角可手动添加或从相册选图。 |
| 拍照找物 | 拍照后说「这个东西我之前放哪儿了？」或点「找位置」。比对本次第一张照片与已保存的物品照片。候选可点选，也能说「第二个」。查不到时可直接说物品名或别名。 |
| 搜索与详情 | 可按日期、名称、别名、位置和原话检索。点开卡片可移动、更正或查看历史。撤销仅覆盖当前进程最近一次更改。 |
| 桌面入口 | 在安卓桌面添加「小忆快捷入口」，包含说一句、拍照和搜索。 |
| 数据与备份 | SQLite 和照片留在应用私有目录。导出时选位置并设置密码，妥善保存密码和备份。恢复将整体替换设备内记忆。 |

## 语音、隐私和用量

- 首次使用语音才申请录音权限。默认通过 AudioRecord 采集单声道音频并用 [Vosk Android](https://alphacephei.com/vosk/install) 在手机上听写。音频只在内存里处理。可在设置开启「优先使用系统识别」，该服务可能上传音频，启动无响应时切回内置识别。「仅本机」始终使用内置引擎。
- 回答优先使用已安装的离线中文音色。缺少音色时，常用问题和确认语使用随包附带的合成提示音，具体物品名称和位置可看屏幕。拍照后会先提问，点语音键才开始收音。
- 普通搜索始终在本机完成。对话页右上角可切换「仅本机」。启用联网 AI 后，本地规则未处理的输入可能发送至通义千问。识图单独确认，发送首张照片的缩小副本。仅本机的记录禁止联网识图和重试整理。
- 拍照找物默认离线。第一次查找可能需要一些时间，图片特征仅在内存中缓存。拍摄角度、背景和外形相近的物品会影响结果，请核对历史照片。位置和时间取自本机记录，查询不会新增记忆或移动物品。
- 已开启联网 AI 且本机没匹配到时，经确认可用本次缩略图识别名称和别名，查找只有文字的记录。识图结果在当前照片上复用，找物时不发送库存照片、位置或对话。取消发送、联网失败或用完预算仍可说出名称再查。
- 联网 AI 需要自行提供阿里云百炼北京地域的专用 API 密钥，使用 `qwen3.5-flash`。默认只保留到应用进程退出，选择记住后使用 Android Keystore 加密保存。密钥不进备份。
- 应用根据模型返回的用量估算本月费用，默认达到 5 元后暂停。估算口径见[开发文档](../docs/xiaoyi-android-v0.1.md)。没有收到有效用量的请求可能漏计，实际费用以服务商账单为准。

## 当前边界

简短明确的中文句式通过本机规则处理。联网模型负责整理字段、辅助提取检索词和识图，查找结果由本机记录生成。复杂口语、同名人物区分、多事件拆分仍需核对。原话、结构化字段和位置历史保存在记录中，尚未实现独立的人物关系库或完整的多来源事件版本管理。

Flutter 测试使用临时 SQLite 数据库、模拟语音接口和模拟模型返回。Android 仪器测试通过真实本机模型比对生成的测试图片，验证损坏图片和重复查询的处理。语音测试可以在 `android/app/src/androidTest/assets` 放入 16 kHz 单声道 16 位 PCM WAV 合成样本，缺少样本时对应测试会跳过。样本文件名和内容见下表。

| 文件 | 合成内容 |
| --- | --- |
| `mandarin-sample.wav` | 我的手机放在冰箱上 |
| `photo-locate.wav` | 这个东西之前放在哪里了 |
| `photo-choice.wav` | 第二个 |

实际麦克风、手机朗读音色和带密钥的线上请求需要在本人手机上验证。更多试用场景见[真机验收清单](../docs/xiaoyi-android-v0.1.md#7-按这个顺序做真机验收)。
