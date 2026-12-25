# 快语 Speakey · 本地优先的 macOS 听写

在编辑器里按住右 Option，说完松手即可落字。主控台的麦克风试说存入历史但不写入光标。菜单栏模拟试说只演示动画。云端识别需要保存所选服务凭据，未配置且开启接管时使用本机识别。全局使用需要系统辅助功能和输入监控许可，首次录音需要麦克风许可。可从菜单栏重新打开主控台。

## M1–M3 运行链路

Apple Silicon，macOS 15 起，Swift 6。使用系统同步原语、CoreAudio、AVFoundation、Security、AppKit 与 SwiftUI。SwiftPM 的 SpeakeyCore 库提供数据、协议、适配器与策略，SpeakeyApp 可执行目标持有 UI 会话。采用全局按住说话和光标写入，无需注册系统输入源。测试从 Tests/SpeakeyCoreTests 直接调用核心模块。

1. 应用启动时安装 HotkeyMonitor，以主 RunLoop 的只读 CGSession event tap 监听全局，辅助功能获准且安全输入关闭时同时启用 AppKit 全局监听作为热备，本应用事件独立兜底，按事件时间戳和按下/松开状态去重，单修饰键按键码和事件左右设备位区分。缺少设备位时使用通用标志，Fn 兼用键态采样。Session 每 1.2 秒静默检查辅助功能、输入监控、安全输入与端口状态，唤醒重建连接。端口启用与实际收到目标键分开显示。仅点击设置入口才请求系统授权提示。按满 140 ms 才进入录音，松开取消或结束。组合键用键码及修饰掩码匹配，监视器不吞掉系统快捷键，应选择未占用组合。Session 在 MainActor 上串行接收开始和结束，拒绝重入，记录前台应用与目标焦点。默认代码应用走 CODE，聊天应用走 CHAT，其余走 DOCS。
2. AudioCaptureEngine 使用 CoreAudio 支撑的 AVAudioEngine 输入 tap，每次听写重建引擎，设备配置改变时结束本次流并提示重试。按设备采样率请求约 1/90 秒的缓冲。系统可能合并缓冲。AVAudioConverter 转为单声道 16 kHz 有符号小端 Int16。每块做 16 个 Goertzel 频点估计。AudioLevelBus 单写多读，逐带原子发布，上升系数 0.86，下降 0.085，允许跨帧读取相邻样本。仅电平总线无锁，转换和流缓冲不承诺硬实时。PCM 经有界 AsyncThrowingStream 传出，积压超过 300 块报错。录音约 90 秒自动停止。可选 SystemAudioDucker 仅处理支持主音量的设备，用户中途改音量时不覆盖。
3. ASRRouter 选择一个主引擎。WebSocket 建立和初始化限时 10 秒，单次发送也限时 10 秒，收发并行，每 3200 字节一帧，尾块独立发送，结束后等最终结果最多 12 秒。界面消费最终稿。测速以 200 ms 静音测整次请求，空文本也算连通，不代表首字时间或识别质量。断网启用接管时由独立录音读取方交付本地回放，跳过联网润色。
4. 已确认的全局和对应场景映射先在本地替换。按记录统计词条命中，候选不生效。润色默认关闭，首次保存可用配置且主用为空时自动开启。Seed 保留二遍识别，关闭自动去口语。开启润色时，只有未超阈值且无口癖、自我修正、列表线索、拼音歧义、疑似句首结巴或多分句线索的简单短句跳过润色，手动重润色强制请求。LLMCorrectionClient 经短超时请求主模型，失败才请求显式备选一次，取消不转发。双失败保留本机纠偏结果并提示。历史、词条和画像存于本机 SQLite。空库显示零值与引导，无内置词条和历史。
5. 说话期间（开麦 → 按停）支持自由跨多个窗口切换查阅资料，不锁定开麦窗口：按停瞬间（`t = stop`）才锁定当时前台聚焦的目标应用、输入框焦点与目标场景（如从浏览器切到微信按停，直接按 `CHAT` 轻标点润色并上屏微信，无需额外 `⌘V`）；同时将录音期间途经各窗口已缓存在内存的 `AXUIElement` 纯文本摘要（当前窗口 + 途经窗口文件名/符号/可见对话，去重硬控 ≤240 字，零截图）注入 `<screen_context>` 辅助同音专词消歧。仅当按停时停在无输入框的访达桌面/本应用空白页，或「按停后等待润色返回的 ~0.4 秒内」被突发弹窗抢走焦点时，才安全回退至剪贴板。TextInjector 要求辅助功能权限，拒绝排除应用和可识别的密码框；焦点仍相同时原生 Cocoa 控件优先设置 AXSelectedText，其余走剪贴板快照保存 + Command-V + 延迟还原。
6. 云端分段收尾默认最多等待 3 秒，超时不重复请求同一服务。短句润色（含等待预润色）另限 3 秒，长句按字数放宽。上述时间为分阶段预算，重放或已启用的本机接管另计。取消后丢弃迟到回调。保全提示不占用下一次听写，2 秒后自动隐藏，可点击或按 Esc 提前收起。历史重试不驱动桌面气泡。
7. 非激活 FloatingHUDPanel 不主动抢焦点。TimelineView 按最高 120 Hz 请求 Canvas 重绘，实际取决于系统显示调度。气泡依次呈现速度线与弹出、16 路声能柱和峰值、半调网点扫描、手绘对勾与收起，离线分支用 LOCAL 和引擎名称区分。自动学习提示停留 2.5 秒。主控台、进度条和面板共享 SpeakeyTheme。默认黑白漫画暗墨，另有五套纸面主题。外观切换位于左下热键卡上方，右上留白。词库内容宽度达到 560 pt 后呈双栏。

## 服务与隐私

- 火山 Seed-ASR 2.0 的听写和测速共用 bigmodel_async WebSocket。火山专用临时 URLSession 设置 `connectionProxyDictionary = [:]` 请求直连，其他服务沿用原网络设置。
  - 优先读取本机凭据文件中的 `seed.apikey`，仅发送 `X-Api-Key` 作为凭据。缺失或全空白时才读取 `seed.id` 和 `seed.token`，分别发送 `X-Api-App-Key` 和 `X-Api-Access-Key`。双字段不全报凭据错误，凭据文件读取错误直接上抛，服务拒绝后不自动换凭据重试。
  - 两种模式均发送 `X-Api-Sequence: -1`、`X-Api-Resource-Id: volc.seedasr.sauc.duration` 和每次请求新生成的 `X-Api-Connect-Id`、`X-Api-Request-Id`。首包请求携带 corpus.context 热词 JSON 字符串，接收支持 gzip 与非压缩帧。实际资源权限和服务端行为需用对应账户联调。
- 阿里云通义共用 API Key，支持经典域名或北京工作空间。Fun-ASR 通过 run-task、二进制 PCM、finish-task 传输，预编译词表由用户提供 vocabulary_id，动态词表走 input.context 的 user/input_text，最长 400 字。Qwen-ASR 使用 session.update、Base64 append、commit 和 session.finish，错词映射在本机生效。参考 [Fun 客户端事件](https://help.aliyun.com/zh/model-studio/fun-asr-client-events) 和 [Qwen 客户端事件](https://help.aliyun.com/zh/model-studio/qwen-asr-realtime-client-events)。
- 预设只是可编辑起点，模型和接入点可用性取决于供应商。Base URL 需包含版本路径，不含查询参数或身份信息。按协议追加 chat/completions 或 messages；仅回环地址允许 HTTP，禁跟随重定向。探测发送固定短句，可能产生供应商费用。
- `KeychainStore` 保留原有接口，按 account 在 `~/Library/Application Support/Speakey/credentials.json` 存储明文凭据。目录 `0700`，文件 `0600`，同一用户进程仍可读取。拒绝目录或文件软链，进程内串行读改写，同目录独占创建临时文件，写入排序 JSON 后执行 fsync 和原子替换。自定义 service 使用隔离的临时目录。凭据不进入日志、SQLite、UserDefaults 或 Git。不访问旧钥匙串，升级后需要重新填写。中转站更换地址需重新保存。UserDefaults 存非密钥偏好。麦克风数据和动态词表交给所选 ASR，听写文本和内存语境仅在需要润色时交给已选主备模型，未接入遥测。不要在地址或模型名中嵌入秘密。更换签名身份后可能需要重新授权辅助功能。

## M2 四层上下文与本地记忆

ContextHarvester 每约 650 ms 在后台读取前台应用。主线程只调度、管理内存和访问系统剪贴板，AX 查询放在后台任务。密码管理器、排除列表、无法验证角色的控件和安全输入框均拒绝采集。焦点变化时放弃本轮结果。快照仅在内存存活 90 秒，最多 5 份，按最近访问淘汰。输入框默认开启。屏幕与最近复制文字默认关闭，可分别开关。旧版已授权的场景维持原范围，直至用户明确修改屏幕开关。关闭输入框时，屏幕遍历跳过聚焦控件。

| 层 | 来源与限制 |
|---|---|
| 光标 | 用 AX 字符范围读取选区两侧各最多 150 字，无法取得则留空 |
| 应用 | Bundle ID 和名称匹配 CODE、CHAT、DOCS 场景，屏幕开关控制标题采集 |
| 即时语境 | 可选聊天或文档可见短句最多 5 条，或文件、工作区和技术标识符。遍历最多 120 节点、深度 5、预算 40 ms，超时丢弃。可选剪贴板只读启用后观察到的变更，60 秒内纯文本最多 400 字，过滤疑似凭据 |
| 个人 | 仅召回相应场景和全局已确认词条。候选在确认前不参与纠偏或热词 |

### 纠错与自学习

0. 异步刷新词库时预建前缀树、拼音索引和热词排序，按命中数加一、30 日半衰期衰减。开麦时从语境、场景、全局按 20/20/10 去重，不足时用其他来源回填，最多 50。测速不发送词库。实时 Qwen 缺少已公开的动态词表字段，仅在本机使用映射。
1. Pass1 一次扫描，场景优先，全局次之，保护英文边界，不递归替换。拼音只尝试 2–12 字完整汉字片段，多个目标冲突时保留原文并禁止直出。
2. CorrectionRequest 将待修文本、只读语境、画像和最多 12 条提示放入 JSON 用户消息。FaithfulnessGuard 核对套话、数字、版本、URL、反引号代码和非列表膨胀比例，异常时回退本地稿。保留代码模式允许纯大小写规范化，合并英文分词须与原拼写按序一致且目标在词表或语境中存在，不能插入或删除已有标识符。手动重润色只读记录中的本地稿，不携带当前界面语境。
3. 上屏后用 AX 核对写入范围，最多 12 秒，每 300 ms 检查同一应用、焦点与区间，约 900 ms 稳定后取一次局部差异。NLTokenizer 限制为 1–3 词，拒绝纯追加、删除和疑似凭据。首个 auto_diff 候选可在 2.5 秒内确认或撤销；同场景同源同目标再次出现时自动转正。用户规则优先。缺少 AX 范围支持时放弃学习。

### 持久化

MemoryStore 是 SQLite3 单写 actor，默认应用调用 open() 使用 ~/Library/Application Support/Speakey/memory.sqlite。测试传路径或使用 :memory:。启用 WAL 和外键，通过 user_version 在事务中顺序迁移 v0 → v1 → v2 → v3。v2 新增 app_name TEXT NOT NULL DEFAULT '' 并回填 bundle_id 末段或「其他应用」，建立应用名和时间联合索引；v3 新增 pending_audio INTEGER NOT NULL DEFAULT 0，用于标识断网或异常退出后保全在本地 WAV 保险箱的待转写记录（统计与成长进度自动排除未转写占位项，重转成功后转正计入）。所有输入绑定参数，UUID 用 TEXT，时间为 UTC 毫秒。上下文快照、录音和密钥不写数据库，听写记录按本地明文保存。

## 长口述防丢与极速双通道升级

- **硬件采集、气声增益与防弹录音保险箱 (`AudioCaptureEngine` + `WhisperSpeechConditioner` + `StreamingAudioVault`)**：采用输入独占 CoreAudio AUHAL 512 帧切片（~10.6ms），前置 160ms `-90dBFS` 冷启动热底噪防吞首字、过滤苹果芯片冷启 DC 瞬态并实时追踪尾静默；内置 `WhisperSpeechConditioner`（85 Hz 一阶低切消除空调/桌面低频轰鸣 + 高频辅音能量比气声检测 + 220 ms 尾音保持 + 最高 14× 动态平滑增益与软限幅），正常音量保持 `1.0×` 零失真、静默期零底噪放大；从第 1 帧起在独立串行队列边录边增量落盘 `Recordings/<uuid>.part.wav`（最长支持 600 秒 / 10 分钟），停录原子封口为 `.wav`，启动时自动扫描修复异常退出残留 `.part.wav`。
- **极速流式 ASR、二遍气声救援与断线无缝接力 (`VolcSeedASRClient` + `ResilientASRSession`)**：火山 Seed-ASR 2.0 直连免代理并做 TLS 预热，开启 `enable_nonstream: true` 二遍精修、Gzip 上行压缩、60ms×3 首包快启与同应用 120s `dialog_ctx` 续接，解压改用动态流式分块消除每帧 2MB 内存分配；若工位极轻气声在流式一遍未触发云端 VAD，停录后自动对保险箱音频做二遍峰值归一化重算救援（纯静默空按则直接清理并按静音退出，绝不误报网络异常）；长口述超过 140 秒自动无缝旋转新连接，中途弱网断连锁定已定稿文本并最多 3 次自动重连，彻底断网则继续无损录盘并在停录后依次执行云端尾段补传 → 45 秒分片本地离线接管 → `pending_audio` 保险箱保全与一键「重新转写」。
- **非破坏性双槽投机润色、聊天去标点味与人机共驾直学 (`DualSlotSpeculativePolisher` + `ChatPunctuationNormalizer` + `PassiveLearner`)**：停录 `t=0ms` 瞬间拿实时流式草稿启动 Slot 1 润色，尾音变化并发开 Slot 2 对冲不杀 Slot 1，配合 4 白名单 0ms 守卫补丁复用；流式识别期间文字仅在手绘胶囊内部以单行 ~18ms/字丝滑推进、超宽时紧贴右侧四柱微型声浪并在左侧柔和渐隐（绝不提前污染或误写入外部输入框）；在 `CHAT` 场景（微信、企微、飞书、钉钉、QQ、iMessage、Telegram、Discord、Slack 等）全路径（含短句直通、投机润色与离线接管）自动启用轻标点净化（去掉行末与句末正式句号 `。`、软化死板分号 `；`、短应答起手词改为空格自然停顿，保留问号/感叹号/版本号与 URL）；上屏后同时兼容原生 AX 区间与 Electron/微信 `kAXValueAttribute` 异步粘贴追踪，用户亲手纠正错词一次即自动转正写入个人词库（胶囊提供 3.6 秒一键撤销）；自定义润色风格仅替换 `<polish_style>` 文风排版效果层，绝不改变短句直通阈值、单句/多段路由或 `FaithfulnessGuard` 安全忠实度策略。

| 表 | 写入与查询 |
|---|---|
| terms | scope 与 lower(coalesce(source,word)) 唯一，包含标准和模糊拼音、来源、状态、命中及时间。热度和最新视图排除待确认项 |
| records | 原话、本地稿、最终稿、场景、应用标识及本地化名称、耗时、纠偏 JSON 与时间。按软件名、是否纠偏、字面子串过滤并倒序分页 |
| record_hits | 记录与词条联合主键。commitRecord 在一个事务内写入记录、命中关系和计数，记录 UUID 重放直接返回，失败整体回滚 |
| styles | 三种场景画像及用户修改，聊天和代码深度开关独立保存。剪贴板与排除列表在本机偏好中 |

## M3 离线接管

- ASRRouter 在开启接管或录音缓存时独占麦克风流读取权，给云端单独的实时流，并保留本轮前 2,880,000 字节 PCM。主服务超时、连接失败或途中断开时标记接管，继续收集到松键或上限，再创建独立回放流。成功且允许缓存时将同一缓冲交给录音存档，其余情况随任务释放。取消、鉴权和无效响应不触发网络重试。无凭据且开启自动接管则直接使用本地引擎。
- OfflineModelManager actor 管理 absent、downloading、verifying、ready 和 failed。每个 OfflineModelID 使用独立实例、目录、适配器和固定版本来源，镜像只能更改 HTTPS 目录。先检查磁盘，下载至 Models 下独立临时目录，逐文件分块校验长度和 SHA-256。首次移动目录，更新用 RENAME_SWAP 同卷原子交换，失败保留旧版。启动重新校验，取消清理暂存，用户可单独删除模型。
- LocalOfflineASRProvider 优先选择已就绪模型和可信可执行程序，经 Process 直接启动，不执行 shell 命令串。目录为唯一参数，stdin 传 PCM，stdout 只接收至多 64 KiB 文本。适配器异常、缺失或未安装模型时尝试 zh-CN 的 SFSpeechRecognizer，必须支持且设置 requiresOnDeviceRecognition。系统许可与本地语言资产决定实际可用性。模型、推理程序均不嵌入包。
- TactileSoundPlayer 后台生成三种瞬态单声道 48 kHz WAV，NSSound 异步播放。唤醒、落字、离线或错误分别为 25、45、35 ms。偏好默认开启，禁用时停止现有提示音。

## 实例与制品

AppLaunchGuard 在创建 Session 前获取用户级文件锁并核对包标识。重复启动时分布式通知要求原实例打开 console，激活后新进程退出。关闭窗口后菜单栏仍保留入口。

scripts/build-app.sh 组装 arm64 原生应用和三项权限说明，读取 `SPEAKEY_VERSION`、`SPEAKEY_BUILD`、`SPEAKEY_UPDATE_REPO` 与 `SPEAKEY_SIGN_IDENTITY`，未指定签名身份时选择首个有效的 Apple Development 或 Developer ID Application 身份，没有匹配证书时才使用临时签名。证书签名失败会终止构建。scripts/package-dmg.sh 构建后暂存应用与 /Applications 链接，使用 hdiutil 制作压缩只读 DMG，验证校验和、挂载签名、架构、链接和二进制一致性，成功卸载后交付镜像并同步生成 `Speakey-macOS-arm64.dmg.sha256`。脚本不执行公证。

## 原生软件更新（GitHub Releases）

- `UpdateService`（零外部包，位于 `Sources/SpeakeyCore/System/UpdateManager.swift`）请求 `https://api.github.com/repos/<owner>/<repo>/releases/latest`，解析 `SemanticVersion`、HTTPS DMG 链接及 SHA-256 摘要（支持 GitHub Release 资产自带 `digest`、同版本 `.sha256` 附件或说明正文）。
- `Preferences.effectiveAutoUpdate` 默认开启，非 `.prohibited` 正常运行时启动 4 秒后及每 12 小时静默检查一次；发现新版本且携带有效 SHA-256 时后台下载至 `~/Library/Application Support/Speakey/Updates/<version>/`（`0700` 目录，拒绝软链），完成 SHA-256、`hdiutil verify`、静默挂载校验 `CFBundleIdentifier`、`codesign --verify --strict --deep` 与 `arm64` 架构后进入就绪态。
- 用户可在菜单栏、首屏顶部横幅或「引擎与模型 → 软件更新」手动检查、开关自动更新、配置发布源仓库或点击「立即重启更新」（在空闲时由独立短脚本等待进程退出、原子替换应用包并重新启动，绝不打断听写）。

## 七套外观主题（六套手绘 + 原生极简）

Preferences.themeID 是唯一选择状态。ThemeID.palette(light:) 提供同一组背景、文字、反转色、印戳、波峰与进度条令牌。偏好整体编码到 UserDefaults 的 preferences。旧记录缺少主题或主题无效时只回退 inkManga，保留原有语音服务和其他配置。黑白墨水漫画（暗墨/白纸）与原生极简（深色/浅色）支持明暗切换，切到其他五套彩纸主题时按浅色控件渲染，切回时恢复原 light 值。

| ID | 外观 | 绘制方式 |
|---|---|---|
| inkManga | 黑白墨水漫画 | 暗墨或白纸、微网点、2 pt 墨框、硬切阴影 |
| minimal | 原生极简 | 浅色或深色、无纸纹无倾斜、1 pt 极细边、柔和浮影与纯胶囊微岛 |
| risograph | 现代 Risograph | 象牙纸纤维、普鲁士蓝轮廓、珊瑚红错位套印及波峰 |
| warmInk | 暖纸墨线 | 暖白纸、黑色斜线影、芥末黄印戳与进度、浅珊瑚峰值 |
| coloredPencil | 彩铅涂鸦 | 横格、石墨复线、天蓝声浪、珊瑚速度线与薄荷波峰 |
| gouache | 聚光水粉 | 奶油纸、粉蓝聚光、哑光干刷边缘和暖橙高亮 |
| softVinyl | 软偶潮玩 | 蜜桃棚拍底、18 pt 卡片圆角、软接触影和短速度线 |

侧栏第 5 页「外观主题」提供独立的 ThemeGalleryPage，上方展示当前主题信息、明暗切换与实时微岛预览，下方分区展示简约风格宽卡与 3 × 2 六套手绘主题网格。MainConsoleView 首次出现及主题变化时使用 ThemeImages.icon 同步 NSApplication.shared.applicationIconImage，品牌与主题页共用同一份 NSImage 缓存。Finder 静态应用图标与菜单栏模板保持黑白。运行时改变图标不修改应用签名。

Ink.swift 和 ThemeMaterials.swift 提供主控台与气泡共用的纸张、描边和阴影，静态肌理不依赖实时音量；原生极简跳过所有纸纹、网点、倾斜印戳、速度线与气泡尖尾。SpeechBubble 在首页、主题页与微岛复用，桌面主体 168 × 30 pt（流式字幕态 204 × 30 pt）、手绘尾巴 6 pt、声浪 64 × 16 pt，容器 220 × 80 pt。仅 Canvas 的 TimelineView 读取 AudioLevelBus。输入框用 FocusState，主控台提示保留 2.6 秒 overlay 并禁止系统蓝色焦点光环。

手绘母版位于 Resources/icon-sk-source.png 和 Resources/themes/，原生极简图标由 ./scripts/generate-icon.swift 通过 CoreGraphics / CoreText 矢量生成。脚本对外部手绘稿从外缘连通域移除白底并处理轮廓白色混合，保留内部不透明笔画。构建只复制 AppIcon.icns、MenuTemplate.png 与 ThemeIcons 下七张 512 px PNG。DMG 挂载后核验应用二进制及所有图标资源。详见 [THEMES-ACCEPTANCE.md](THEMES-ACCEPTANCE.md)。

## Wave A · 引擎、录音与隐私

- 预设列表决定可用模型，Preferences 解码时按 ID 保留用户字段，淘汰旧预设和失效主备引用。编辑草稿与主备选择独立，总开关关闭时保留选择。本机凭据状态检查无需系统交互，只返回是否有非空凭据。Ollama 查询本机 /api/tags，禁止跟随重定向。卡片状态不证明供应商已接受密钥。
- CorrectionRequest.systemPrompt 同时用于首次与历史润色，固定防注入和忠实度指令后只追加一套风格。自定义内容非空时覆盖 PolishStyle.defaultPrompt。长度检查不计排版空白与行首项目符号，另设总长度上限，数字、版本、网址和反引号代码仍按原文逐一核对。
- OfflineModelID 固定每份文件的来源提交、字节数和 SHA-256。按完整文件清单计算十进制 MB，SenseVoice-Small INT8 约 240、Qwen3-ASR MLX 8-bit 约 1011、Paraformer-zh INT8 约 243、Whisper Turbo Q8 约 874。默认不下载，安装与启动复核均校验文件，模型和本机适配器都就绪才选择该模型。
- PlaybackQueue 在串行后台队列中按 PID 查询已运行的 Music、Spotify，仅使用已有自动化许可。动态加载 MediaRemote 作为补充，PID 和播放状态使用可逃逸的 Objective-C 回调，堆上结果盒只接受首次答复，120 毫秒超时后忽略迟到回调。私有接口的可用性取决于系统版本。显式暂停成功且确认暂停才记录所有权，结束、超时、错误或退出时仅向仍暂停的同一 PID 发一次播放命令。状态未知或暂停失败时尝试降音量。
- AudioArchiveStore 仅在记录提交成功且录音开始与提交时都允许保留时写入 `~/Library/Application Support/Speakey/Recordings/<UUID>.wav`。默认开启，16 kHz 单声道 Int16 PCM，文件头 44 字节。清理按文件修改时间早于 168 小时或全部筛选，只处理 UUID 命名的普通 WAV 文件，拒绝符号链接。存档失败不回滚 SQLite，清理器没有数据库依赖。

## 成长、记录与词库

- 开麦时固定前台应用的 localizedName 和 bundleIdentifier，独立试说记为 Speakey。筛选条按全库应用名聚合，先按次数、再按最后使用时间降序，同分按应用名排序。场景仍用于纠偏和热词，界面筛选不依赖场景。
- MemoryStore.progression 按本地日汇总全库最终稿的 SQLite length、录音秒数和原话与最终稿不同的条数。VoiceProgression.ranks 定义 12 级，按当前级区间计算进度，满千万字后保持 100%。当日字数大于零即打卡，从今天或昨天开始向前逐日计算，连胜不受七日图限制。今日语速对比与累计省时以每分钟打字 200 字估算。
- 首次加载、成功听写、重润色后刷新成长值，首页监听跨日与时区变化。分页、模拟动画、WAV 清理和删除词条均不改变成长数据。重润色修改最终稿会重算字数。
- 双字段表单预览和提交共用 Term.manualEntries，默认写入 ALL，按中英文逗号、顿号和换行拆分错词，忽略大小写去重并排除正词本身。没有错词时保存纯专词。MemoryStore.saveManual 在单事务中仅跳过 term_key 冲突，其他错误整批回滚。成功后刷新三个场景的索引，切到最新添加并显示新增、跳过数量。
- 删除按 UUID 移除 terms 行及关联的 record_hits，不改历史最终稿与纠偏快照。录音处理中禁用删除，删除后重新构建各场景的 Pass1 与热词索引再提示成功。
