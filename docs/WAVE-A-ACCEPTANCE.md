# Wave A 静默验收

- `./scripts/run-tests.sh` 通过 74/74，原有 62 项及新增 12 项。覆盖两种协议的风格与安全指令、旧模型迁移与激活、偏好、四个默认空模型目录、播放与异常恢复、快速松键、PCM 回放复用、WAV 限时和全量清理、链接保护，以及清理前后 SQLite 文本、命中次数、字数、纠偏数和 WPM 一致性。
- `./scripts/build-app.sh` 与 `./scripts/package-dmg.sh` 通过。arm64 Release 使用本地临时签名，未公证。DMG 校验后以 `-nobrowse -noverify -readonly` 挂载，核对签名、可执行文件、图标及 Applications 链接后静默卸载。
- `build/Speakey-macOS-arm64.dmg` SHA-256 为 `52048298bd2cfd0da7c11443d7e0618c166f7ded2b9499fcb4a73167d187e68a`。
- `build/wave-a-engines.png`、`build/wave-a-engines-light.png`、`build/wave-a-narrow.png` 为暗墨、白纸与 760 pt 窄窗长图。独立进程设置并断言 `.prohibited`，不可见 NSHostingView 绘制，三帧均未激活。使用隔离偏好、内存库与模拟凭据状态，画面中正在编辑 DeepSeek，主用为通义 Qwen，备选为 Kimi。
- 未启动新版桌面进程，未操作用户播放器、录音或真实凭据。仅核对上游清单与小文件，未下载权重。真实播放控制、云端鉴权、模型下载及本机推理仍需对应系统权限、账号和适配器。
