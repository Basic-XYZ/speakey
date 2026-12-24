# Speakey 单色视觉精修验收

代码提交 1477554、6557e0a。本地 build 目录的 Speakey-Visual-QA.zip 收录 18 张原生窗口截图和 512 px 图标预览。每张主窗口图均以 1100 × 810 pt、2 倍分辨率采集。以 polish-dark- 或 polish-light- 开头，后接下表中的文件名。

| 画面 | 验收点 |
|---|---|
| home.png、history.png、lexicon.png | 品牌键帽图标、单色选中导航、外观切换、主按钮、搜索、筛选、词条排行和多行输入 |
| engines.png、focus.png、secret.png | 原生焦点切换、1.5 pt 单色描边、开关、凭据输入前后的保存按钮 |
| toast.png、dismissed.png | 浮层出现和自行关闭后的位置 |
| models.png | 选中模型卡、Base URL、Model ID 和 API Key |

- 使用隔离偏好和内存库运行原生 SwiftUI 窗口，凭据框只输入测试字符，未保存。提示由测试会话触发，不写入真实用户设置。深浅各 8 个场景均未检测到饱和蓝色像素（蓝通道大于 140 且比红通道高 75 以上）。这项检查覆盖采样画面，不涵盖所有系统弹窗。
- 对比 engines 和 toast 图像，暗色变化限于第 81–190 像素行，亮色含阴影限于第 61–210 行。顶部 106 pt 以下变化像素数均为 0。dismissed 与 engines PNG 逐字节相同。重复提示计时和手动取消另有单测。
- 实际 Release 从首屏切到引擎页时，macOS 仍将首屏按钮标为键盘焦点，截图确认该按钮无系统蓝框，选中引擎页为曜石黑实底白字。点击排除列表输入框后无障碍树确认焦点转移。
- 执行 scripts/generate-icon.swift，独立目录重生成 AppIcon.icns 和 MenuTemplate.png 后 SHA-256 分别与原件一致。ImageIO 成功解码 16、32、64、128、256、512、1024 px。应用 CFBundleIconFile 为 AppIcon，侧栏使用同一 ICNS，菜单栏模板为 36 px 透明图。未单独检查 Finder 或 Dock 的系统缓存。
- ./scripts/run-tests.sh 通过 54/54。./scripts/build-app.sh 和 ./scripts/package-dmg.sh 通过，附带镜像校验、只读挂载、签名、架构、应用二进制、两项图标资源与 Applications 链接验证，已卸载。系统提示 hdiutil attach、detach 已弃用，本机仍正常执行。旧进程 7031 已退出，重复启动后仅保留 16067。当前为本地 ad-hoc 签名，未公证。
- build/Speakey-macOS-arm64.dmg 的 SHA-256 为 `0f3611da9b61642fea0cd7bf9cea29a7f122c84fc77259c3c346753cb835a3af`。日志见 build/polish-final-tests.log、polish-pixels.log、polish-build.log、polish-dmg.log 和 polish-launch.log。
