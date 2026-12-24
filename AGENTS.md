# 快语 Speakey

原生 Apple Silicon，macOS 15+，Swift 6，SwiftPM 零外部包。架构及后续数据契约见 docs/ARCHITECTURE.md。

- SpeakeyCore 负责可测试契约、系统适配、音频与供应商协议，不依赖 SwiftUI。SpeakeyApp 在 MainActor 持有会话、面板与四页视图。音频线程不得写界面状态，声能只经 AudioLevelBus 传递。
- 凭据仅走 KeychainStore。禁止记录密钥、录音、用户原话，禁止提交模型权重、个人配置、构建产物。非回环服务只允许加密连接，未经选择不得转发给备选模型。
- 视觉统一黑白墨水漫画风（Ink Manga），默认暗墨，白纸模式保持冷白。禁止暖色、彩色点缀与系统蓝色焦点环。主控台使用微网点、粗墨框、硬切偏移阴影、反转选中态与零位移提示。左下热键卡上方切换外观，右上留白，词库保持紧凑响应式双栏。
- 首页预览与非激活微岛共用 ComicBubbleShape 和 SpeechBubble。品牌只使用获批 SK 漫画母版 Resources/icon-sk-source.png，运行 ./scripts/generate-icon.swift 生成 ICNS 与菜单栏模板，核验外角透明、内部白字不透明。
- 变更先加契约测试。执行 ./scripts/run-tests.sh、./scripts/build-app.sh，原生视觉验收只允许禁止激活的后台进程离屏渲染，禁止唤起应用、展示窗口、弹出微岛或抢焦点。DMG 静默挂载并及时卸载。分开记录模拟、实机权限、云端实测。提交前 git diff --cached --check，只做本地原子提交。
