# Speakey M1 本地验收

在 Apple Silicon、Swift 6.4.2 上执行，最低部署目标 macOS 15。代码提交 f1066de、6613342、af3b939，均在本地 main。无远端推送。

## 自动化验证

执行 ./scripts/run-tests.sh，Swift Testing 19/19 通过，耗时 0.068 秒。钥匙串用独立随机 service 的测试值，完成后清理。网络协议断言使用内存夹具。

| 覆盖范围 | 通过用例 |
|---|---|
| 冷色和点缀 | coolNeutrals、accents |
| 词条解析、三种视图 | quickAdd、lexiconOrder |
| 防误触、左右键码、声能 | holdThreshold、modifierSides、phosphorDecay |
| 语音协议、断网 | seedHandshake、seedResponse、funVocabulary、qwenSession、offlineRouting |
| 双协议、地址隔离、路由 | relayProtocols、accountIsolation、primarySuccess、fallbackAfterTimeout、noRetryOnCancel、bypassWithoutCredentials |
| 钥匙串 | keychainLifecycle |

## 构建与运行

执行 ./scripts/build-app.sh，Release 构建完成，plutil -lint 和 codesign --verify --strict 均通过。codesign -dv 报告 app.speakey.mac、arm64、adhoc。执行 open build/Speakey.app，进程 492 在 12 秒时由 NSRunningApplication 确认完成启动且未退出，CGWindowList 返回 1100 × 790 可见窗口，26 秒时进程仍存活。应用清单如下。

- build/Speakey.app/Contents/MacOS/Speakey
- build/Speakey.app/Contents/Info.plist
- build/Speakey.app/Contents/_CodeSignature/CodeResources

本地日志在 build/test-final.log 和 build/release.log。调试版通过 NSView.cacheDisplay 抽查真实窗口渲染，build/page0.png 至 page5.png 覆盖四页和窄窗冷白词库、概览。build/hud0.png 至 hud4.png 覆盖模拟唤醒、聆听、润色、完成、撤销提示，build/offline1.png 为离线分支。截图取自开发过程，引擎页在截图后将两种通义模型归并为一个服务卡。浅色进度条已改为主题绘制并重新检查。截图、日志和构建目录不纳入版本库。

## 边界

未提供真实供应商凭据，未请求麦克风或辅助功能授权。未验证付费端点、真麦转写、跨应用热键与写入、剪贴板恢复、音量恢复、实际帧率与延迟。额外的系统自动化工具能看到运行中的应用，但取窗口返回 cgWindowNotFound，未完成 Release 交互回放。Fun-ASR 使用预编译词表，Qwen-ASR 实时客户端文档未列出热词字段，该路径采用识别后本机映射。M2 再接 SQLite 与四层上下文，M3 再接离线下载及推理。
