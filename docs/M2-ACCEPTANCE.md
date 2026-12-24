# Speakey M2 本地验收

代码提交 f8cd5c7、e21727c、3daa73f、7f5e276。仅本地 main，未推送。

- `./scripts/run-tests.sh` 实跑 **38/38 通过**，含 M1 的 19 项。日志 `build/m2t4`。新增用例如下。
- `./scripts/build-app.sh` Release 构建 11.39 秒，Info.plist 和 ad-hoc 签名验证通过。日志 `build/m2-release.log`。因 M1 进程 492 已存在，用 `open -n build/Speakey.app` 启动独立 M2 进程 3592。NSRunningApplication 确认启动完成，CGWindowList 确认 1100 × 790 可见窗口，超过 42 秒仍存活。
- 正式库只读核验 user_version=1，journal_mode=wal，integrity_check=ok，3 条默认画像，模拟结束后词条和记录均为 0。独立内存库中从会话层确认后有 2 条，撤销后剩 1 条，原词命中数为 1。
- 本机 Debug 预建索引后，1001 词、500 次循环，缓存、短句 Pass‑1、热词组装平均分别约 0.00094、0.080、0.026 ms。仅代表测试输入，未测冷启动、长文本和真机 AX 调用耗时。

| 范围 | 新增测试 |
|---|---|
| SQLite | migrateAndReopen、rollbackForeignKey、idempotentCommit、boundSearchAndPaging、termViewsAndUniqueness、sevenDayTotalsIgnorePaging |
| 拼音、热词、直出 | phoneticPairs、exactBoundaryAndPriority、ambiguousAndShort、hotwordAllocation、timeDecay、localPathSample |
| 上下文与润色 | privacyDenials、clipboardSafety、cacheTTLAndLRU、structuredReference、guardUnsafeOutputs |
| 自学习 | learningLimits、repeatedCandidateAndUndo |

## 渲染证据

用调试版 NSView.cacheDisplay 采集真实 SwiftUI 窗口，临时采集入口已移除。文件在本地 build 目录，未提交截图。m2-page2.png 为默认曜石黑双栏，m2-page4.png 为 880 pt 冷白双栏，m2-page5.png 为 760 pt 单栏。m2-page0.png、m2-page3.png 分别展示试说区和隐私面板。m2-history.png 与 m2-confirmed.png 展示隔离库。m2-hud0.png 至 m2-hud4.png 及 m2-offline.png 覆盖唤醒、聆听、扫描、完成、微提示和离线。仅关闭系统阴影仍有竖线，改用内缩 Canvas 路径后复查原图，左右杂边消失。

## 验证边界

未授权真麦和辅助功能，未接真实 BYOK 云端。未实测跨应用采集、写入、12 秒手改监听及深度遍历耗时。AX 预算为 40 ms、120 节点、深度 5，系统同步 IPC 可能延迟，超时结果丢弃。安全输入或权限不足时放弃采集。Seed 和 Fun-ASR 走动态词表，实时 Qwen 文档未列出对应字段，使用本机纠偏。记录明文保存在本机，语境快照不入库，启用润色可能将语境交给用户选择的模型。
