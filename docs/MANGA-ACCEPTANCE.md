# Ink Manga · 本地视觉验收

本轮升级限于视觉组件、图标、对应测试与文档。3125094 处理获批 SK 母版，2c7b0c6 接入暗墨、白纸和紧凑桌面气泡。语音、数据库、上下文、纠错、离线和热键实现未改。

## 结果

- 运行 `./scripts/generate-icon.swift`。Resources/icon-sk-source.png 与批准原件的 SHA-256 一致。ICNS 解码覆盖 16、32、64、128、256、512、1024 px，各尺寸四角 Alpha 均为 0。128 px 及以上另验内部中心区域 Alpha 为 255、黑白像素占比和主体宽度。分屏棋盘预览见 build/appicon-preview.png。母版未打入应用。
- `./scripts/run-tests.sh` 通过 56/56，日志 build/manga-tests.log。`./scripts/build-app.sh` 与 `./scripts/package-dmg.sh` 均通过。DMG 已只读、不浏览挂载，核验签名、arm64、应用二进制、两项图标及 Applications 链接后卸载。签名为本地 ad-hoc，未公证。
- 静默要求到达前已完成旧进程 16067 的替换及单实例验证，现有新版 PID 27780。此后未再启动可见应用。最终截图在禁止激活的独立进程中使用隔离偏好、内存库和 NSHostingView 离屏生成，每帧检查两容器始终不可见。日志 build/manga-offscreen.log。未用真实语音或用户凭据。
- 主窗口 1100 × 790 pt。四页深浅外观与 Toast 采样未见系统蓝框。提示出现时变化仅在第 50–149 像素行，消失后与原图像素一致。首轮发现的选中导航换行和词库底部裁切已修复。
- 桌面主气泡 168 × 30 pt，尾巴 6 pt，波形 64 × 16 pt，描边 1.9 pt，硬阴影偏移 2.75 pt。附气泡主体高 21 pt。桌面透明面板 220 × 80 pt，按 2× 输出 440 × 160 px。两种主题各 6 帧均核验四边透明留空，无裁切。首页预览同源放大至 304 × 62 pt。日志 build/manga-pixels.log。

## 交付文件

全部位于 build 目录。Speakey-Manga-QA.zip 含 24 张离屏原图、图标预览和微岛尺寸标注图。

- manga-dark-home.png、manga-light-home.png、manga-dark-lexicon.png、manga-light-engines.png、manga-light-toast.png
- manga-hud-dark-listening.png、manga-hud-light-listening.png、manga-hud-polishing.png、manga-hud-injected.png、manga-hud-dimensions.png
- Speakey.app、Speakey-macOS-arm64.dmg。DMG SHA-256 为 `33f1412d5d9ad0eeb62381d2752e328c1e8efd5fae76a05fc0384e204377ee3c`。
