# Wave B 静默验收

## 实跑结果

- `./scripts/run-tests.sh` 通过 80/80。覆盖 12 级各阈值及前一字、1,500 万字溢出、跨午夜聚合、待续与断签、跨夏令时 12 天连胜、SQLite v1 记录迁移、空库、104 条记录的应用排序与分页、删除确认词与候选后重开、清理 WAV 后成长不变。
- `./scripts/build-app.sh` 生成 `build/Speakey.app`，Release 本地签名校验通过。
- `./scripts/package-dmg.sh` 生成 `build/Speakey-macOS-arm64.dmg`。镜像校验后以 `-nobrowse -noverify -readonly` 挂载，核验签名、arm64、应用程序链接、可执行文件及图标一致性，静默卸载后复查无该挂载点。
- DMG SHA-256 为 `f5c15c39d117b60638bfa006e4fee76dc4cd51ed46b0a3151c756954d1dc0ad9`。运行日志在 `build/wave-b/{tests,app,package,qa}.log`。

## 离屏核验

后台进程先设置并断言激活策略为 `.prohibited`，再用不可见的 NSHostingView 缓存绘制。每帧均确认窗口不可见、进程未激活。沿用实际视图，替换启动入口，隔离偏好和录音路径，关闭语境与模型恢复，仅向内存 SQLite 写入验收数据。以下图片位于本地 `build/`，不随代码提交。

| 文件 | 核验内容 |
| --- | --- |
| wave-b-home-empty.png | 0 字、Lv.1、待开麦、七日空章 |
| wave-b-home-lv5.png / wave-b-home-riso.png | 89,114 字、Lv.5、连续 4 天、七日打卡 6 天，暗墨及双色套印 |
| wave-b-home-{warmInk,coloredPencil,gouache,softVinyl}.png | 其余四套主题的等级、印章与试说区 |
| wave-b-history-empty.png / wave-b-history-dynamic.png | 空库引导、五个软件名与时间、真实查询生成的筛选条 |
| wave-b-lexicon-empty.png / wave-b-lexicon-delete.png | 空词库、双栏 16 条与删除按钮 |
| wave-b-removed.png / wave-b-narrow.png | 调用 Session 删除后剩 15 条，提示悬浮，断言原映射不再命中。白纸 760 pt 宽度抽检 |

未启动可见应用，未访问个人数据库，未实测麦克风、跨应用热键、前台应用取名、真实光标写入或云端识别。离屏验证不包含鼠标点击或系统权限交互。
