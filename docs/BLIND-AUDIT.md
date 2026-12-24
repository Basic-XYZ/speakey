# Speakey 热键与听写链路盲审

## P0 复查 · 录音开始后闪退

两份实机崩溃报告（210002、210016）及试说日志将这次闪退定位到 `capture started` 后的播放状态查询。录音入口共用这条路径。旧版 MediaRemote 将异步 PID 和播放状态回调声明为非逃逸 block，系统保留回调后触发 Swift 运行时 SIGTRAP。该证据解释已进入录音的闪退，不能判断另一次按键有没有送达。

- MediaPlaybackController.swift:146–191 的两个 C 查询均显式使用 `@escaping @convention(block)`。ReplyBox 以互斥锁串行处理完成和超时，只接受一次结果，迟到回调仍持有盒子。动态库句柄保持至进程退出。
- 扫描两个 Sources 目标的 C、block、dlsym、Unmanaged、withUnsafe 系列及音频回调。第三个 C 声明为同步命令，不接收 block。没有 withoutActuallyEscaping。热键 tap 在主循环移除并失效后释放上下文，改用弱引用指向监听器。音频 tap 持有转换器，显式延长 PCM 缓冲区寿命至采样复制完成。WAV、提示音和火山帧就地复制或同步解压，SQLite 绑定使用瞬时复制。未发现其他同类逃逸。
- MediaRemoteTests 在 macOS 27.2.1 的 Debug 与 Release 实跑异步双答、超时后双答、异步 Bool 和真实查询。直接调用 MediaRemote.current 与播放状态符号，并在 PlaybackQueue 经 begin 进入 SystemPlayer.current，使用 stillRecording 返回 false 阻止发送暂停命令。允许无播放器时返回 unknown。全套 114 项通过。
- 热键增加 AppKit 全局热备，与 Quartz、本地监听共用去重和按住判断。主控台出现时刷新，Dock 重开复用单窗口入口。三路重复事件测试通过。未启动可见应用，未实测窗口焦点、物理按键、麦克风及媒体暂停续播。

## 前次静默盲审记录（bb1c406）

现场已知辅助功能获准、当时安全输入关闭。旧版把全局事件观察者注册成功当成按键已送达，且首次麦克风授权期间松手会直接返回。这两处均能解释“已就绪却没气泡”。没有现场事件轨迹，无法断定是哪一步失效。输入监控没有独立 TCC 记录也不足以证明有效权限被拒绝。

以下行号指本次修复后的源码，文件按 Sources 下的文件名定位。

## P0 · 主入口失效

- **监听误报与断连**。HotkeyMonitor.swift:133–245、SpeakeyApp.swift:8–10、Session.swift:112–137。启动即安装只听的 session event tap，接入主循环 common modes。分别检查 AX、输入监控、安全输入和端口状态，每 1.2 秒复查，超时或系统禁用时释放按住状态并重启监听，唤醒后重建。仅收到匹配的全局按键才显示“已收到全局热键”。本地兜底与全局共用时间戳去重和 140 ms 门限。MainConsoleView.swift:115–141 提供缺项设置、移除重加指引与断线重连。
- **触发后静默退出**。Session.swift:241–335、FloatingHUDPanel.swift:23。区分忙碌、未就绪、隐私拦截、过早松手及麦克风首次授权。首次热键授权后提示回原目标重按，防止误写授权窗口。气泡优先定位鼠标所在屏幕，再回退主屏和首屏。
- **验证**。ListenerAuditTests 用 SDK 的 NX 掩码、Quartz 和 AppKit 通用位比对九键，右 ⌥ 设备位为 0x40。覆盖内存 CGEvent、重复边沿、组合键、延迟本地副本、权限状态与首次授权决策。CoreGraphics 的 CGEvent.h:272–280 说明系统可清除未授权的事件位，故端口存在只能作为连接信号。已收到状态代表本次连接曾收到按键，不能证明之后每次送达。

## P1 · 隐私、采集与结果可靠性

| 位置 | 原因和修复 | 验证 |
| --- | --- | --- |
| TextInjector.swift:8,18,95,113 · ContextHarvester.swift:176–199 | AX 焦点缺失时仍可能进入粘贴，安全输入期间阻断上屏、被动学习、上下文采集和缓存读取，限制 AX 调用等待 | 安全输入与空焦点组合测试 |
| AudioCaptureEngine.swift:92–138 · Session.swift:230,335 | 设备切换可能沿用过期格式。每轮新建引擎，检查硬件、输出和转换格式，配置变化结束当前流。松手时结算时长，排除识别等待 | 非法采样率和零声道测试，未插拔实物 |
| ASRProvider.swift:39–101 | 发送阻塞时无法到达末包计时。握手发送、音频发送分别限时 10 秒，结束后等 12 秒，超时或取消关闭 socket | 阻塞任务超时并触发取消回调 |
| VolcSeedASRClient.swift:52–137 | 请求字段不全，响应偏移、长度、压缩及错误帧校验不足。补 Sequence 和 raw，按帧头解析，错误仅保留码 | 双鉴权、帧字节、切片、gzip、损坏包及错误码测试 |
| OfflineModelManager.swift:197 | 再次校验失败可能保留旧安装状态，恢复前撤销旧校验 | 移除或损坏后重新恢复测试 |
| LLMCorrectionClient.swift:59–79 · FaithfulnessGuard.swift:46 | 取消后迟到或严重截断的结果可能覆盖原文。响应后复查取消，原文至少 24 个非空白字符且输出不足一半时回退 | 取消后模拟成功、段落截断测试。长度阈值为保守策略，可能拒绝有效精简 |

## P2 · 状态与交互

- Preferences.swift:4、Session.swift:49–50、Engines.swift 的测速入口使用请求编号，忽略旧配置和乱序结果。Library.swift:276、SessionMemory.swift:150–153 按记录 ID 拦截重复重润色。以编号契约测试和调用点检查验证。
- 复核单实例文件锁与重开通知、菜单栏、媒体暂停与恢复、录音清理、阿里云 Fun/Qwen、路由回放、离线适配器、OpenAI/Anthropic 主备、Pass1、SQLite WAL 与迁移、成长统计、词库弹窗和打包脚本。未发现需要变更的数据库结构。六主题分别模拟一种热键状态，最小窗口侧栏未见按钮截断。未穷举所有弹窗、禁用态及主题组合。

## 火山协议证据与边界

按[火山官方流式识别文档](https://www.volcengine.com/docs/6561/1354869)核对 `wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async`、资源 `volc.seedasr.sauc.duration`、X-Api-Key 与旧 App-Key/Access-Key 二选一、Request/Connect UUID、Sequence -1。音频为 PCM S16LE 16 kHz 单声道，模型 bigmodel，corpus.context 为 JSON 字符串。请求不压缩，四字节大端长度前分别为配置 `11 10 10 00`、100 ms 音频 `11 20 00 00`（3200 字节）、无序号空末包 `11 22 00 00`。响应 9x 按低位识别序号和末包，支持原文与 gzip，Fx 读取错误码。

本机 TypeZero 二进制公开字符串仅佐证 URL、资源和 Connect/Request 字段。没有 DictaZero 线上抓包，无法证明具体账号的动态鉴权、空末包接受情况或计费。热词按词条数限制，未按服务端 tokenizer 精确计算。外部离线适配器若忽略终止信号或子进程持有管道，45 秒超时可能无法保证立即退出（LocalOfflineASRProvider.swift:85–110）。

## 静默验收与实机定位

- 109/109 测试通过，构建和 DMG 打包成功。Apple Development 签名，镜像校验后以 `-nobrowse -noverify -readonly` 挂载，严格验签、文件比对及 arm64 检查通过，已卸载。离屏证据在本机 `build/audit/hotkey-0.png` 至 `hotkey-5.png`，日志确认 .prohibited、窗口不可见、进程未激活。
- 未启动可见应用、触发授权、发送键盘事件、真实录音或请求云服务。macOS 15/26 实际事件分发、菜单栏模式、睡醒、多屏、AirPods、Music/Spotify 和浏览器等播放器续播仍需实机验证。MediaRemote 可用性依系统和播放器而异，无法可靠控制时回退降音量。没有 AX 安全角色且系统未开启安全输入的自绘密码框仍需用户排除应用。
- 实机可用下列命令定位。无 press 先核对权限、监听连接和键位。short press 表示未到门限。按 hold → begin → mic status → phase=唤醒 → capture started 定位中断点，再看 begin refused 或错误码。日志不采集文本、凭据和音频。

```sh
log stream --level info --predicate 'subsystem == "app.speakey.mac" AND (category == "Hotkey" OR category == "Dictation")'
```
