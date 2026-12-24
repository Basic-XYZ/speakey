# 快语 Speakey

在 Mac 上按住右侧 Option 说话，松开后将文字写入当前光标。可在「词库与记忆」保存常用词或添加 `思微夫特 -> SwiftUI` 这样的纠错规则。首次使用可先在概览页点「模拟试说」，不需要凭据或麦克风权限。

## 安装与运行

适用于 Apple Silicon 和 macOS 15 及以上版本。打开 `build/Speakey-macOS-arm64.dmg`，把 Speakey 拖入「应用程序」。当前构建为本地 ad-hoc 签名，未经 Apple 公证，换机可能被系统拦截。也可在装有 Swift 6 和 macOS SDK 的 Mac 上从源码构建，无外部 Swift 包。

```sh
./scripts/run-tests.sh
./scripts/build-app.sh
open build/Speakey.app
./scripts/package-dmg.sh
```

关闭主窗口后从菜单栏重新打开。点击左下角主题名，可从六套手绘主题中选择，主控台、气泡、侧栏与运行时 Dock 图标会同步变化。黑白墨水漫画可再切换「暗墨 / 白纸」，默认暗墨。Finder 中的应用图标保持黑白 SK。漫画气泡显示聆听、润色和上屏进度。热键卡支持左右修饰键和自定义组合键。单次听写最多 90 秒。提示音默认开启，在「引擎与模型 → SenseVoice · 本地」关闭。

## 权限

- 麦克风用于真实听写。主控台的麦克风试说只显示结果，不向其他应用写入。
- 在「系统设置 → 隐私与安全性 → 辅助功能」授权 Speakey 后可使用全局热键、光标写入和语境采集。重新签名后系统可能要求重新授权。
- Apple 端侧识别需要语音识别许可和本机中文语音资源。系统不支持或未授权时会提示失败，不会改用 Apple 云端识别。

## 使用自己的服务密钥

进入「引擎与模型」，选定主用服务后分别填写并保存凭据。测速会发送短静音或固定测试文本，可能产生供应商费用。

| 服务 | 配置 |
|---|---|
| 火山 Seed-ASR 2.0 | 优先保存 API Key。未配置 API Key 时可展开「旧版凭据」保存 App ID 和 Token。确认已开通流式识别资源 `volc.seedasr.sauc.duration`。 |
| 通义 | 保存 DashScope API Key，按需填写北京 Workspace ID。Fun-ASR 可填预编译热词表 ID，实时 Qwen-ASR 使用本地词库纠偏。 |
| 纠偏与润色 | 默认关闭。选择预设或自定义中转站，填模型 ID 和密钥，再选择主用及可选备用。中转站 Base URL 填至版本路径，例如 `https://example.org/v1`。OpenAI 兼容协议自动追加 `chat/completions`，Anthropic 兼容协议追加 `messages`。仅本机回环允许 HTTP。 |

## 断网接管

默认开启。缺少语音凭据或云端连接失败时，优先使用已校验、已配置适配器的 SenseVoice，否则尝试 Apple 端侧识别。联网中断前已经发送给服务商的录音无法撤回。接管时重放本次完整缓冲，跳过联网润色。识别准确度取决于模型。

应用内不含离线权重。点击「按需下载」获取约 240 MB 的 [SenseVoice 量化模型与词表](https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/tree/2365baeacb507f821a0c8120fcee3d484dba7a07)。也可填写提供相同文件的 HTTPS 镜像目录。文件需通过大小和 SHA-256 校验。

**SenseVoice 还需单独选择可信的本地推理程序。** 程序接收一个位置参数，即含 `model.int8.onnx` 和 `tokens.txt` 的目录。标准输入为无文件头的 16 kHz、单声道、小端 Int16 PCM，标准输出只写 UTF-8 识别文本，成功退出码为 0。适配器由用户提供，会收到录音，请确认其在本机处理。删除模型不删除外部程序。

## 数据与隐私

- 密钥存入 macOS 钥匙串。历史、词条、风格保存在 `~/Library/Application Support/Speakey/memory.sqlite`，数据库为本机明文。模型位于同目录的 `Models/SenseVoice/`。应用不保存录音文件，不收集遥测。
- 基础语境包含前台应用、标题和光标两侧各最多 150 字。聊天、代码、剪贴板深度来源默认关闭，可独立开启。密码框、密码管理器、排除的 App 禁止采集。语境快照仅保留在内存中，最长 90 秒。
- 云端识别会发送音频和适用的热词。启用润色后可能向所选主备模型发送文本和语境。敏感场景请配置排除列表，不要在密钥或密码输入场景使用听写。
- 写入后最多 12 秒检查原输入区间的手动修改。新候选可确认或撤销，同一映射第二次出现时自动确认。无法读取焦点或写入区间时不学习。

详见[架构说明](docs/ARCHITECTURE.md)及[本地验收](docs/M3-ACCEPTANCE.md)。
