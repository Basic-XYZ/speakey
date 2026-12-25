# 快语 Speakey

原生 Apple Silicon，macOS 15+，Swift 6，SwiftPM 零外部包。架构及后续数据契约见 docs/ARCHITECTURE.md。

- SpeakeyCore 负责可测试契约、系统适配、音频与供应商协议，不依赖 SwiftUI。SpeakeyApp 在 MainActor 持有会话、面板与四页视图。音频线程不得写界面状态，声能只经 AudioLevelBus 传递。
- 凭据仅走 `KeychainStore`（写入本机 `~/Library/Application Support/Speakey/credentials.json`，目录 `0700`、文件 `0600`、防软链原子写，不碰旧版系统钥匙串以免升级/分发弹密码框）。禁止向日志写入密钥、录音、用户原话。录音缓存只按用户偏好保存在本机 Recordings 目录，清理不得改动 SQLite，禁止提交模型权重、个人配置、构建产物。非回环服务只允许加密连接，未经选择不得转发给备选模型。
- 视觉只用 ThemeID 定义的七套主题（六套手绘 + 原生极简）。黑白墨水漫画默认暗墨，支持白纸，保持冷中性；原生极简支持浅色与深色，去除纸纹、硬影、倾斜印戳与漫画气泡尖尾，使用 1 pt 极细边框和纯胶囊微岛；现代 Risograph 使用红蓝套印，暖纸墨线用排线和芥末黄，彩铅涂鸦用横格与彩铅，聚光水粉用哑光笔触，软偶潮玩用圆润接触影。不得将彩色规则混入黑白或极简版。
- 侧栏独立「外观主题」页联动主控台、168 × 30 pt 气泡、侧栏与运行时 Dock 图标。保留右上留白、紧凑双栏词库、零系统蓝焦点环和零位移提示。模板和静态 ICNS 保持黑白，手绘主题 PNG 使用获批 SK 源图、原生极简 PNG 使用矢量绘制，均通过 ./scripts/generate-icon.swift 生成并核验透明度。
- 修改先加契约测试。运行 ./scripts/run-tests.sh、./scripts/build-app.sh 和 ./scripts/package-dmg.sh。分开记录模拟、实机权限、云端实测。提交前 git diff --cached --check，仅本地原子提交。

## 永久静默验收门禁

- 开发、测试和验收均禁止 open、open -n、直接启动或重启可见应用、展示桌面微岛、唤起 Finder 或抢焦点。现有进程保持原状。
- 所有原生截图只允许独立后台进程先设置 NSApplication.shared.setActivationPolicy(.prohibited)，确认策略生效后用不可见 NSHostingView 或 ImageRenderer 离屏绘制。验收入口禁止调用 orderFront、makeKeyAndOrderFront、activate 或弹出系统面板。
- DMG 先校验，再以 -nobrowse -noverify -readonly 静默挂载。成功或失败均立即静默卸载。
