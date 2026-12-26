# 拾屏兼容性实测

[English](#english)

## 0.4.5 正式版 · 构建 27

- [发布检查](https://github.com/wanggang8/PinKit/actions/runs/51940225480)在 macOS 15 和 26 的 Intel 运行器上各通过 109 项核心测试。[macOS 15 启动检查](https://github.com/wanggang8/PinKit/actions/runs/51940225480/job/160591181171)验证了通用 DMG 的校验和、主程序和识字程序的签名及图标资源，确认应用成功启动。
- [macOS 15](https://github.com/wanggang8/PinKit/actions/runs/51937389045) 和 [macOS 26](https://github.com/wanggang8/PinKit/actions/runs/51937370302) 各通过 3 项滚动截图专项测试，覆盖双向点按、暂停与继续、手动补帧和页面回弹。测试使用合成窗口和模拟滚动指令，未在这些运行器上向真实聊天应用发送滚轮事件。

## 0.4.4 正式版 · 构建 26

[发布流水线](https://github.com/wanggang8/PinKit/actions/runs/51928256394)在 Intel 运行器上完成以下检查。

- [macOS 15.8.3 · Xcode 26.3](https://github.com/wanggang8/PinKit/actions/runs/51928256394/job/160551151679) 和 [macOS 26 · Xcode 26.6](https://github.com/wanggang8/PinKit/actions/runs/51928256394/job/160551151954) 各通过 104 项核心测试，覆盖历史事务回滚、图标、语言切换和权限设置链接。
- [macOS 15 启动检查](https://github.com/wanggang8/PinKit/actions/runs/51928256394/job/160554119655)下载由 macOS 26 打包的同一份 DMG，验证校验和、主程序与识字程序的签名、两种图标资源，并确认拾屏作为菜单栏应用完成启动。
- 发布包包含 arm64 和 x86_64。此次云端检查未在 Apple 芯片或 macOS 14 上运行。下方真实聊天和网页记录来自 0.4.3。

## 0.4.3 应用实测

0.4.3 构建 25，2026-12-26，Apple M4 Pro，macOS 27.3，单块 2 倍屏。验收使用隔离测试包和已有权限。网页用自建页面测试。聊天窗口只在获准的现有会话中验证滚动截图。

| 环境 | 滚动截图 | 智能粘贴 |
| --- | --- | --- |
| Safari 27.3 | 菜单入口自动滚到底，导出 2896 × 4534 | 4 种填入通过，2 种保护通过 |
| Chrome 159.0.8154.108 | 工具栏入口，侧栏刷新和手动补帧，导出 1672 × 4494 | 4 种填入通过，2 种保护通过 |
| Electron 45.8.2 | 自建 Electron 窗口自动滚到底，导出 1672 × 4494 | 4 种填入通过，2 种保护通过 |
| AppKit | 受控窗口、双向滚动、丢失焦点和中断处理 | 原生插入、替换、密码与只读保护 |
| 微信 4.2.1 | 消息区双向各 7 步，1120 × 3242。扩大选区后为 1120 × 4220 | 未验证，未写入 |
| 钉钉 9.0.18 | 消息区双向各 7 步，1988 × 4160。选区靠近输入框时为 1988 × 4462 | 未验证，未写入 |

- **聊天长图**。每个方向单独开始截图。向上使用程序发送的滚轮事件，向下使用拾屏的自动滚动，回到底部后自动停止。测试在内存中核对位移，并将新增图像与成图按灰度逐像素比对。两款应用的四种选区均回到原位。未保存聊天截图或文字，未发送消息。
- **选区范围**。建议只框选消息正文。扩大选区后，固定控件和局部刷新会让相邻画面出现差异。这次没有覆盖所有会话布局或加载更早消息时的跳动。遇到反向移动或无法确认重叠时，拾屏仍会暂停拼接。
- **网页长图**。对比首帧、每段新增内容和页面到底时报告的偏移。侧栏变化时验证正文。故意让页面一次移动 480 点，使用 150 像素重叠补帧，整图与参考结果逐像素一致。程序触发入口和按钮，补帧数值由测试程序指定。手动补帧依赖用户判断，不会推断缺失内容。
- **网页粘贴**。分别检查空框、有文字时在光标处插入、选区替换和多行输入。使用历史窗口的确认逻辑，测试页自行判断最终内容。密码和只读场景核对目标被拒绝。只有在用户开启对应开关、应用开放可识别的网页控件且权限满足时，才可能走快捷键路径。其他 Electron 应用可能自定义控件或拦截快捷键。
- **系统与硬件**。工程最低部署版本为 macOS 14。[macOS 26 发布构建](https://github.com/wanggang8/PinKit/actions/runs/51901746260/job/160466574756)通过了核心测试、签名和打包。[macOS 15 上的 Xcode 26.3](https://github.com/wanggang8/PinKit/actions/runs/51902030322/job/160467491101) 在编译 HistoryStore.swift 时报告并发隔离错误，未能运行测试。macOS 15 的运行兼容性尚未验证。混合倍率、负坐标、跨屏坐标和截图期间显示器变化采用模拟测试。没有旧版系统、不同倍率的实体双屏、热插拔、跨空间全屏切换或单应用权限的本轮实机结论。不把测试程序的事件当作实体触控板测试。

## English

### PinKit 0.4.5 · Build 27

- The [release workflow](https://github.com/wanggang8/PinKit/actions/runs/51940225480) passed 109 core tests on each of two Intel hosts running macOS 15 and 26. The [macOS 15 launch check](https://github.com/wanggang8/PinKit/actions/runs/51940225480/job/160591181171) verified the universal DMG checksum, both executable signatures and icon resources, then launched the packaged app.
- Three scrolling capture tests passed on both [macOS 15](https://github.com/wanggang8/PinKit/actions/runs/51937389045) and [macOS 26](https://github.com/wanggang8/PinKit/actions/runs/51937370302). They covered direction controls, pause and resume, manual alignment, and recovery from a rebound. The tests used synthetic windows and simulated scroll commands. They did not send scroll events to real chat apps.

### PinKit 0.4.4 · Build 26

The [release workflow](https://github.com/wanggang8/PinKit/actions/runs/51928256394) ran on Intel hosts.

- All 104 core tests passed on both [macOS 15.8.3 with Xcode 26.3](https://github.com/wanggang8/PinKit/actions/runs/51928256394/job/160551151679) and [macOS 26 with Xcode 26.6](https://github.com/wanggang8/PinKit/actions/runs/51928256394/job/160551151954). Coverage included transaction rollback, icon resources, language switching and permission links.
- The [macOS 15 launch check](https://github.com/wanggang8/PinKit/actions/runs/51928256394/job/160554119655) downloaded the same DMG built on macOS 26, verified its checksum, both executable signatures and both icon formats, and confirmed that PinKit finished launching as a menu bar app.
- The release contains arm64 and x86_64 binaries. This run did not execute on Apple silicon or macOS 14. The chat and browser results below are from 0.4.3.

### PinKit 0.4.3 app coverage

Build 25 of PinKit 0.4.3 ran on an Apple M4 Pro Mac with macOS 27.3 and one 2× display. An isolated test app used existing permissions. Web tests used local fixtures. Live chat tests were limited to scrolling capture in approved conversations.

| Environment | Scrolling capture | Smart Paste |
| --- | --- | --- |
| Safari 27.3 | Menu entry, 2896 × 4534 | Four edits and two protected fields passed |
| Chrome 159.0.8154.108 | Toolbar, changing sidebar and manual alignment, 1672 × 4494 | Four edits and two protected fields passed |
| Electron 45.8.2 | Test window, 1672 × 4494 | Four edits and two protected fields passed |
| AppKit | Controlled windows and interruption handling | Native fields and protected inputs |
| WeChat 4.2.1 | Seven steps each way, 1120 × 3242 in the message area and 1120 × 4220 with a taller selection | Untested. No text entered |
| DingTalk 9.0.18 | Seven steps each way, 1988 × 4160 in the message area and 1988 × 4462 closer to the input field | Untested. No text entered |

Each direction used a separate capture. The test sent upward wheel events, then used Auto Scroll to return to the bottom. All four selections returned to their starting position. The test checked movement and compared the added strips with the assembled image pixel by pixel in grayscale. No chat images or text were saved and no messages were sent.

For best results, select just the messages. Fixed controls and local redraws can cause differences between frames. Results depend on the layout and how older messages load. PinKit still pauses when motion reverses or the overlap cannot be confirmed.

The test page checked the final text for an empty field, insertion at a caret, selection replacement, and a multiline field. Password and read-only fields were rejected. The fixture verified added image strips against the sources. The manual overlap value was supplied by the test. Other apps can expose different controls, handle shortcuts differently, or restrict capture.

The deployment target is macOS 14. The [macOS 26 build](https://github.com/wanggang8/PinKit/actions/runs/51901746260/job/160466574756) passed the core suite, signing and packaging checks. [Xcode 26.3 on macOS 15](https://github.com/wanggang8/PinKit/actions/runs/51902030322/job/160467491101) reported concurrency isolation errors while compiling HistoryStore.swift. The tests could not run, so runtime compatibility on macOS 15 remains unverified. Mixed-scale coordinates and display changes were simulated. No physical trackpad, display hot-plug, full-screen Space switch, or per-app-only permission claim is made.
