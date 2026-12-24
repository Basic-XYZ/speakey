# Speakey M3 本地验收

代码提交 30dbd86、49661e4、0d3522a、83ab12f。Apple Silicon，Swift 6，macOS 15+ 部署目标。本地 main，未推送。

## 测试和实机结果

- `./scripts/run-tests.sh` 通过 52/52，日志 `build/m3-final-tests.log`。CODE 模式放行有依据的 SwiftUI、Keychain 合词和大小写修正，拒绝凭空增删英文、改动数字、版本、URL 和反引号代码。
- 断网测试先令云端消费前缀，再断开并追加尾段，本地回放逐字节相等。覆盖建连失败、超时、关闭接管、取消、鉴权、2,880,000 字节上限和会话隔离。模拟适配器通过真实子进程接收 32,000 字节；提前退出时完整上限缓冲转交注入的 Apple 分支。
- 模型管理测试用临时文件覆盖空间不足、地址限制、进度、取消、校验失败保留旧版、原子替换、重开、删除。另以真实 HTTPS 下载器单独拉取固定版本 tokens.txt，315,894 字节通过 SHA-256 核验，测试临时目录已清理。未下载 ONNX 权重。
- 25/45/35 ms 提示音验证了 WAV 头、长度、非静音样本及归零末帧。未实听扬声器效果。
- `./scripts/build-app.sh` Release 通过，日志 `build/m3-final-release.log`。清退旧测试进程 492、3592 和中间验证进程 6130。最终 `open -n` 两次及直接启动二进制后仅 PID 7031 留存，二进制次进程 7047 正常退出，系统回读 1100 × 790 主窗口。日志 `build/m3-final-launch.log`。中间 Release 另实测关闭主窗口后再次启动，原 PID 6130 从无可见窗口恢复为一个主窗口。
- `./scripts/package-dmg.sh` 通过。hdiutil 校验并只读挂载，确认 /Applications 链接、arm64、挂载内外二进制一致、codesign 深度严格验证通过，随后卸载。系统提示 hdiutil attach 和 detach 已弃用，本次仍可执行。应用只含二进制、Info.plist 和签名资源，无模型或音频文件。日志 `build/m3-final-dmg.log`。

`build/Speakey-macOS-arm64.dmg` 的 SHA-256 为 `0d30a97e55ec8ebb19e989e5e981051403e19c4aff7868f7878be27505bce465`。镜像重建时校验值可变。仅本地 ad-hoc 签名，无 Apple 公证。

## 外观与证据边界

原生 SwiftUI 调试窗口实渲染，见本地 `build/m3-dark0.png`、`build/m3-light0.png`、`build/m3-dark2.png`、`build/m3-light2.png`、`build/m3-dark3.png`、`build/m3-light3.png`、`build/m3-dark-offline.png`、`build/m3-light-offline.png`。实查右上留白、左下外观切换、单色高对比点阵及进度条，离线态也无彩色。另在 Release 实际点击左下暗色按钮并确认选中状态。

未用真实麦克风、云端凭据、Apple 语音授权、SenseVoice 权重及真实推理程序做端到端识别。断网测试证明缓存完整，不保证任意模型识别零错漏。Apple 路径依赖系统支持和本机中文语音资源。SenseVoice 路径依赖用户选择可信适配器。
