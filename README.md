<p align="center"><strong>简体中文</strong> &nbsp; / &nbsp; <a href="README.en.md">English</a></p>

<h1 align="center">
  <img src="docs/icon.png" width="100" alt="" /><br />
  拾屏 · PinKit
</h1>

<p align="center">
  <strong>Mac 上的极简截图工具</strong><br />
  截一块屏幕，标出重点。回车复制，按 P 贴在手边。
</p>

<p align="center">
  <a href="https://github.com/wanggang8/PinKit/releases"><img src="docs/download-zh.svg" alt="下载 macOS 预览版" width="212" /></a>
</p>

<p align="center"><sub>macOS 14+ &nbsp; · &nbsp; Apple 芯片与 Intel &nbsp; · &nbsp; 预览版未经 Apple 公证</sub></p>

![在示例图表上框选区域，用箭头标出峰值，下方为拾屏的标注工具栏](docs/capture.png)

## 一张截图，几种用法

**把重点指给别人看。** 按 <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>2</kbd> 框住图表，画个箭头指向周五的峰值，按回车复制，再粘到聊天里。只想复制原图，可以打开「框选后松手即复制」。

**对着图写报告。** 按 <kbd>P</kbd> 把图表贴在文档旁边。切到别的窗口，图表依然可见。滚轮缩放，按住 ⌘ 滚动调透明度，双击恢复大小。

**把图里的数字变成文字。** 点工具栏的识字按钮，直接复制「42.6 km」。要沿用折线的蓝色，从菜单栏选「屏幕取色」，点击折线即可复制 HEX 色值。

## 找回刚才复制的那一条

按 <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>1</kbd> 打开历史。刚才标过的图、识别的文字和复制的色值都能在这里找到。单击一条就能再次复制，常用的可以点星收藏。

<p align="center">
  <img src="docs/history-zh.png" width="650" alt="深色历史面板，左侧是收藏的截图、里程和色值，右侧预览本周跑量" />
</p>

**历史默认关闭。** 在「设置 → 历史与隐私」选择要保存的内容。拾屏无需账号，截图、识字和历史都在本机处理。

## 开始使用

把 DMG 中的「拾屏」拖进「应用程序」，打开后在菜单栏找取景框图标。首次截图需要允许录屏并重启拾屏。安装和升级前，请先看下方说明。

<details>
<summary><strong>安装、校验与录屏授权</strong></summary>

1. 打开 [Releases](https://github.com/wanggang8/PinKit/releases)，在同一版本的 **Assets** 下下载 `.dmg` 和 `.dmg.sha256`。在下载目录运行 `shasum -a 256 -c PinKit-*.dmg.sha256`，确认对应文件显示 `OK`。校验和能检查文件完整性，不能认证发布者。
2. 双击 DMG，把「拾屏」拖入「应用程序」。推出磁盘映像，从「应用程序」启动拾屏，在屏幕顶部的菜单栏找取景框图标。
3. 第一次截图时，在「系统设置 → 隐私与安全性 → 屏幕与系统录音」中允许拾屏录制屏幕。部分系统称为「屏幕录制」。退出并重新打开拾屏。

> **预览版未经 Apple 公证。** 安装包使用 ad hoc 签名，没有 Developer ID 签名。若 macOS 拦截启动，仅在确认来源可信时按 [Apple 的说明](https://support.apple.com/zh-cn/102445) 选择「仍要打开」。如果校验失败或系统报告恶意软件，请停止安装。

</details>

<details>
<summary><strong>快捷键与标注工具</strong></summary>

只预设两个全局快捷键。所有工具都能从菜单栏打开，在「设置 → 通用与快捷键」里可以改键。

| 场景 | 操作 |
| --- | --- |
| 截图 | **⇧⌘2** 框选。矩形、椭圆、箭头、画笔、文字和马赛克都在工具栏里 |
| 复制或保存 | 回车或 ⌘C 复制，⌘S 保存 PNG，Esc 取消。想省一步可开启「框选后松手即复制」 |
| 修改标注 | ⌘Z 撤销，⇧⌘Z 重做。工具栏挡住内容时可以拖动把手，或按 H 隐藏和显示 |
| 贴图对照 | 框选后按 P，或先复制图片再点菜单栏「贴图」。滚轮缩放，⌘ 加滚轮调透明度，双击还原大小 |
| 找回截图或文字 | **⇧⌘1** 打开历史。搜索后单击复制，↑ ↓ 预览，回车复制，⌘1–9 复制当前列表前九项 |
| 提取文字、取色、整理 JSON | 选择「识别文字」「屏幕取色」或「格式化 JSON」。识字使用本机 Vision，取色复制 HEX 值 |

</details>

<details>
<summary><strong>切换语言</strong></summary>

从 **0.3.9** 起，默认跟随系统语言偏好。点击菜单栏「语言 / Language」，或在「设置 → 通用与快捷键」里点选「跟随系统」「简体中文」或「English」。立即生效，重启后记住选择。0.3.8 只有中文界面。

<img src="docs/settings-zh.png" width="440" alt="语言选择器与默认快捷键" />

切换语言会保留快捷键、贴图和草稿，也不会翻译复制的内容或改变识字语言。macOS 自己的权限提示和文件对话框由系统控制。

</details>

<details>
<summary><strong>历史与隐私</strong></summary>

- **默认不记录。** 打开历史面板不会自动开启记录。在「设置 → 历史与隐私」里分别控制截图和其他复制内容。记录其他应用的剪贴板还需单独开启。
- 开启外部记录后，拾屏约每秒检查一次变化，快速连续复制可能漏项。可按应用的 Bundle ID 排除来源。敏感标记和排除列表无法识别所有秘密，复制密码前请暂停记录。
- 历史保存在应用沙盒内的 `Application Support/PinKit/history.sqlite`，没有额外加密。最多 100 条，内容总量上限 200 MiB。关闭记录会保留已有内容。「清空全部历史」会一起删除收藏，且不可撤销。
- 贴图、识字结果和 JSON 草稿随退出清除。退出和更新前请先另存。分享图片前请检查遮挡效果，避免仅靠马赛克保护敏感信息。

</details>

<details>
<summary><strong>常见问题</strong></summary>

**点了历史，为什么没有记录？** 检查对应类别是否开启、记录是否暂停。只有开启之后的新内容会被记录。点击历史条目会复制并关闭面板，回到目标应用按 ⌘V 粘贴。

**快捷键没反应？** 先从菜单栏试试同一功能。若设置显示「未生效」，请换一组未被占用的键。截图能触发却提示权限时，请检查录屏授权。

**升级后又要求录屏权限？** 预览版更新后可能需要重新授权。请先保存草稿、退出旧版，替换「应用程序」中的副本，重新授权后再启动。检查是否同时运行了多个副本。

预览版还需要在更多系统上验证权限变更、系统保存面板和高负载识字后的内存回落。

</details>

<details>
<summary><strong>从源码构建</strong></summary>

用 Xcode 26 或更新版本打开 `PinKit.xcodeproj`，选择 PinKit 和 My Mac，按 ⌘R。运行 `scripts/package.sh` 可在 `dist/` 生成通用 DMG 和校验文件。无需第三方依赖或开发者证书。

</details>

---

[更新记录](CHANGELOG.md) · [反馈问题](https://github.com/wanggang8/PinKit/issues/new/choose) · [贡献、翻译与测试](CONTRIBUTING.md) · [私密报告安全问题](SECURITY.md) · [MIT 许可证](LICENSE)
