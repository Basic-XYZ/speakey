# 快语 Speakey

原生 Apple Silicon，macOS 15+，Swift 6，SwiftPM 零外部包。架构及后续数据契约见 docs/ARCHITECTURE.md。

- SpeakeyCore 负责可测试契约、系统适配、音频与供应商协议，不依赖 SwiftUI。SpeakeyApp 在 MainActor 持有会话、面板与四页视图。音频线程不得写界面状态，声能只经 AudioLevelBus 传递。
- 凭据仅走 KeychainStore。禁止记录密钥、录音、用户原话，禁止提交模型权重、个人配置、构建产物。非回环服务只允许加密连接，未经选择不得转发给备选模型。
- 背景仅取 SpeakeyTheme 冷中性令牌，默认曜石黑，浅色冷灰白。禁止彩色点缀。主控台、点阵、进度条与离线态统一使用主题固定主色，暗色冷银白，亮色曜石黑。外观切换只放在左下热键卡上方，右上留白。词库保持紧凑响应式双栏。
- 变更先加契约测试。执行 ./scripts/run-tests.sh、./scripts/build-app.sh，使用 open build/Speakey.app 检查主窗口、菜单栏、深浅外观与微岛。分开记录模拟、实机权限、云端实测。提交前 git diff --cached --check，只做本地原子提交。
