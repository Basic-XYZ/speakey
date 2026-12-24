# 快语 Speakey · 本地优先的 macOS 听写

在编辑器里按住右 Option，说完松手即可落字。主控台的麦克风试说只显示结果，模拟试说完全在本机运行。打开设置选定语音服务并保存自己的凭据后才能真实识别。全局使用需要系统辅助功能许可，首次录音需要麦克风许可。可从菜单栏重新打开主控台。

## M1 运行边界

Apple Silicon，macOS 15 起，Swift 6。使用系统同步原语、CoreAudio、AVFoundation、Security、AppKit 与 SwiftUI。SwiftPM 的 SpeakeyCore 库提供数据、协议、适配器与策略，SpeakeyApp 可执行目标持有 UI 会话。采用全局按住说话和光标写入，无需注册系统输入源。测试从 Tests/SpeakeyCoreTests 直接调用核心模块。

1. HotkeyMonitor 同时监听本应用和全局事件，用硬件键码区分左右修饰键。按满 140 ms 才进入录音，松开取消或结束。组合键用键码及修饰掩码匹配，监视器不吞掉系统快捷键，应选择未占用组合。Session 在 MainActor 上串行接收开始和结束，拒绝重入，记录前台应用与目标焦点。默认代码应用走 CODE，聊天应用走 CHAT，其余走 DOCS。
2. AudioCaptureEngine 使用 CoreAudio 支撑的 AVAudioEngine 输入 tap，按设备采样率请求约 1/90 秒的缓冲。系统可能合并缓冲。AVAudioConverter 转为单声道 16 kHz 有符号小端 Int16。每块做 16 个 Goertzel 频点估计。AudioLevelBus 单写多读，逐带原子发布，上升系数 0.86，下降 0.085，允许跨帧读取相邻样本。仅电平总线无锁，转换和流缓冲不承诺硬实时。PCM 经有界 AsyncThrowingStream 传出，积压超过 300 块报错。录音约 90 秒自动停止。可选 SystemAudioDucker 仅处理支持主音量的设备，用户中途改音量时不覆盖。
3. ASRRouter 选择一个主引擎。WebSocket 建立和初始化限时 10 秒，收发并行，每 3200 字节一帧，尾块独立发送，结束后等最终结果最多 12 秒。界面消费最终稿。测速以 200 ms 静音测整次请求，空文本也算连通，不代表首字时间或识别质量。断网启用接管时转向 OfflineASRPlaceholder，M1 明示不可用，不产生伪造文本。
4. 已确认的全局和对应场景映射先在本地替换。按记录统计词条命中，候选不生效。润色默认关闭。开启时无口癖且字符数不超过阈值的句子跳过网络，手动重润色强制请求。LLMCorrectionClient 经短超时请求主模型，失败才请求显式备选一次，取消不转发。双失败保留本机纠偏结果并提示。历史和词条只驻留本次进程，退出即清空。空状态展示示例，模拟学习仅产生可撤销的候选。统计基于会话记录，按 5 字符折算 1 个标准词，节省时间按打字 40 WPM 估算，熟悉度按每个已确认词条 2% 封顶。
5. TextInjector 复核目标焦点，拒绝已识别的安全文本框。优先设置 AXSelectedText；不支持时复制所有可读剪贴板项目和类型，模拟 Command-V，350 ms 后仅在 changeCount 未变时还原。无法取得完整快照时拒绝覆盖。焦点变化时保留历史供复制。目标应用实际接收、异步粘贴和延迟数据提供者仍需逐应用验收。
6. 非激活 FloatingHUDPanel 不主动抢焦点。TimelineView 按最高 120 Hz 请求 Canvas 重绘，实际取决于系统显示调度。16×5 点阵依次呈现中心扩散、镜像声能、扫描波、像素对勾与收起，离线分支显示蓝色 LOCAL。模拟学习提示停留 2.5 秒。主控台与面板共享 SpeakeyTheme 和 Accent，所有背景限定为冷中性色。词库内容宽度达到 710 pt 后呈双栏。

## 服务与隐私

- 火山 Seed-ASR 2.0 使用 bigmodel_async、App ID 和 Token，资源标识 volc.seedasr.sauc.duration，首包请求携带 corpus.context 热词 JSON 字符串，接收支持 gzip 与非压缩帧。实际资源权限和服务端行为需用对应账户联调。
- 阿里云通义共用 API Key，支持经典域名或北京工作空间。Fun-ASR 通过 run-task、二进制 PCM、finish-task 传输，预编译词表由用户提供 vocabulary_id。Qwen-ASR 使用 session.update、Base64 append、commit 和 session.finish，错词映射在本机生效。参考 [Fun 客户端事件](https://help.aliyun.com/zh/model-studio/fun-asr-client-events) 和 [Qwen 客户端事件](https://help.aliyun.com/zh/model-studio/qwen-asr-realtime-client-events)。
- 预设只是可编辑起点，模型和接入点可用性取决于供应商。Base URL 需包含版本路径，不含查询参数或身份信息。按协议追加 chat/completions 或 messages；仅回环地址允许 HTTP，禁跟随重定向。探测发送固定短句，可能产生供应商费用。
- KeychainStore 用 SecItem 的 service 与 account 隔离凭据，中转站更换地址需重新保存。UserDefaults 存非密钥偏好。麦克风数据只交给所选 ASR，文本只交给已选主备润色服务，未接入遥测。不要在地址或模型名中嵌入秘密。ad-hoc 签名用于本地开发，重新构建后系统可能要求重新授权。

## M2 四层上下文与 SQLite 契约（计划）

按一次听写的 UUID 固定不可变快照。优先级从高到低如下。

| 层 | 来源和有效期 | 用途 |
|---|---|---|
| 光标 | 经许可的选区和邻近短文本，本次有效 | 保持人名、标识符和断句，禁止安全输入和无关窗口 |
| 应用 | 前台 bundle ID 映射 Scope 与 StyleProfile | 调整口语、英文大小写和文档标点 |
| 会话 | 同一应用短期最近确认片段，切换或过期清空 | 消解省略和临时术语，不跨应用复用 |
| 个人 | 本地已确认 Term 与统计 | 召回领域词，场景优先于 ALL，命中数和时间打破平局 |

先过滤权限和候选，再按优先级去重、截断到预算。外部文本仅当作数据，不能改变系统指令。默认不上传光标内容与历史。手动编辑后由局部差异产生待确认映射，撤销按候选 UUID 操作，确认后才参与下一轮。

MemoryStore 以异步 throws 暴露按场景取词、保存词条、提交记录和命中集合、搜索历史。SQLite actor 单写，存放于应用支持目录，WAL、外键、user_version 顺序迁移。UUID 存 TEXT，日期为 UTC 毫秒，展示使用系统日历。

| 表 | 约束、索引和写入 |
|---|---|
| terms | id 主键，source 可空，word、scope、pending、created、hits 非空，hits 非负。按 scope、归一化源词或单词唯一，索引 pending/hits/created 与 pending/created |
| records | id 主键，raw、result、scope、date、seconds，索引 scope/date。搜索使用绑定参数，按日期倒排 |
| record_hits | record_id 与 term_id 联合主键，只在首次写入时递增 hits |
| styles | scope 主键，应用映射和 instruction，提供默认画像与用户覆盖 |

commit 在同一事务插入记录、去重命中并更新计数，失败整体回滚。重复提交同一记录不得重复计数。统计从记录聚合，示例不迁移。上线前验证空库升级、回滚、重复提交、跨日、搜索和候选撤销。

## M3 离线语音

ModelManager 管理 absent、requested、downloading、ready 和 failed。M1 只保存按需意愿。M3 由安装器校验容量、版本、完整性并原子切换模型目录，推理适配器复用 ASRProvider。中途断网需显式设计有界 PCM 回放，不能将已消费的流直接重读。模型文件在应用支持目录按需管理，不进 Git 和安装包。
