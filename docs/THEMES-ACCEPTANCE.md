# 六套手绘主题验收

本地实现分三次提交，分别为透明 SK 资源与打包检查 `1dc9885`、偏好与色板契约 `c8ece18`、主题画廊及界面联动 `6f22b29`。默认黑白墨水漫画，保留暗墨与白纸。另五套主题使用各自纸纹、阴影和声浪配色。

## 测试与构建

- 实跑 `./scripts/generate-icon.swift` 与 `./scripts/run-tests.sh`，59/59 通过。新增三项覆盖主题文字对比度、偏好持久化与异常值回退、六张 512 × 512 PNG 四角完全透明且中心非空。
- 实跑 `./scripts/build-app.sh` 与 `./scripts/package-dmg.sh`。Release arm64 应用通过严格验签，包内六张主题 PNG 与源码资源逐一一致，另有黑白 AppIcon.icns 与 MenuTemplate.png。DMG 经校验后以 `-nobrowse -noverify -readonly` 静默挂载，核验签名、二进制、资源及 Applications 链接后卸载。使用本地临时签名，未公证。
- `build/Speakey-macOS-arm64.dmg` SHA-256 为 `512b9a506ce6f4df0333bf4375708787b7c0f7fe777f7acc1b8b7ac8b3145fa1`。

## 静默离屏核验

独立进程先设置并确认 `.prohibited`，使用隔离偏好、内存库及不可见 NSHostingView。44 帧均记录窗口不可见、进程未激活。六组 Toast 消失后与初始页面逐像素一致，168 × 30 pt 气泡及附提示保留透明边距。六次 AppKit applicationIconImage 回读转为统一尺寸和色域后，均与对应主题最接近。画廊图使用真实 ThemeGallery 组件离屏叠加。未打开系统 Popover、观察桌面 Dock 或重启已有实例。

本地 `build/Speakey-Themes-QA.zip` 已校验，共 47 张 PNG。以下路径均相对 `build/`。

- `themes-6-home-grid.png`、`themes-6-hud-grid.png`、`themes-6-icons-grid.png` 为首页、气泡与透明图标拼图。
- `theme-switcher-popover.png` 与 `theme-inkManga-white.png` 展示画廊和白纸模式。
- `theme-<id>-home.png` 为六张首页原图，另有 hud、scan、lexicon、engines、toast、dismissed 同名后缀图。
- `themes-offscreen-final.log`、`themes-pixels.log`、`dockcheck.log` 分别记录窗口状态、像素检查和图标匹配。
