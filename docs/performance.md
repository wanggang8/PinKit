# 本地性能记录 · Local performance notes

0.3.11 (15) · Apple M4 Pro · macOS 27.3 · 2026-12-24

在同一台 Mac 上用合成图片、独立剪贴板和临时历史库测试。下列数字是本机观测值，不是对其他设备的保证。MB 按十进制计算。

These are local measurements with synthetic data and isolated storage. Results vary by hardware and workload. MB is decimal.

## 首轮默认待机 · Initial idle test

Release 采用独立 Bundle ID，保留两个默认快捷键，关闭历史，跳过首次提示。预热 30 秒后每 20 秒记录一次，共 7 个采样点。使用 macOS 的 `footprint`、`ps` 和 `proc_pid_rusage`。

- 物理内存在 15.40–15.48 MB 之间，进程累计峰值 15.70 MB。
- 约 120 秒内，`ps` 的累计 CPU 用时显示值始终为 0.09 秒。进程的 `ri_pkg_idle_wkups` 增量为 0。计量精度有限，不能解释为永久零占用。
- 默认不注册剪贴板轮询定时器。主动开启外部复制记录后约每秒检查一次，暂停记录、睡眠或检测到权限受限时停止。

A Release build with an isolated bundle ID, both default shortcuts enabled, history off and the first-run hint dismissed was sampled seven times, 20 seconds apart, after 30 seconds of warm-up. Physical footprint ranged from 15.40 to 15.48 MB. The process peak was 15.70 MB. Reported cumulative CPU time did not advance at the resolution of `ps`. Package idle wakeups did not increase. These results do not imply zero resource use.

## 首轮交互与压力 · Initial interaction and load

| 合成场景 / Synthetic workload | 0.3.10 | 0.3.11 |
| --- | ---: | ---: |
| 4K PNG 编码并复制 / encode and copy, P95 of 30 | 41.73 ms | 35.69 ms |
| 4K TIFF 主线程等待 / main-actor delay | 40.51–41.22 ms | 0.05–0.60 ms |
| 4K TIFF 完整处理 / elapsed | 40.51–41.22 ms | 39.80–41.76 ms |
| JSON 1,054,001 B 完整处理 / elapsed | 23.80–24.56 ms | 8.10–8.80 ms |
| 含识字进程的采样峰值 / sampled peak including OCR | 350.2 MB | 319.9 MB |
| 关闭所有测试窗口 60 秒后 / 60 s after closing windows | 86.5 MB | 51.5 MB |

使用优化编译。TIFF 和 JSON 各测六次。旧版用同步方法调用耗时，新版用排在后面的主线程任务首次获得执行机会的延迟，另计完整处理时间。PNG 的时间从已有选区开始，包含编码和写入具名剪贴板，不含系统取帧、用户框选、历史写入或目标应用粘贴。不能由此推断整条交互链路的每一帧均达到 8 毫秒。

The TIFF and JSON probes use six iterations each. The old measurement timed blocking calls. The new main-actor measurement times the next scheduled turn separately from total elapsed time. The PNG probe starts with a prepared selection and ends after clipboard delivery. It excludes screen acquisition, history writes and pasting into another app.

压力场景依次记录 100 张 4K 图，保留 3 张贴图，浏览 100 条缩略图，再执行 3 次识字和 3 次取消。上表使用同一轮对照，每约 25 毫秒采集主进程与直接子进程的物理内存之和，短峰值可能未捕获。识字子进程完成后退出。另一次旧版压力测试在 60 秒后的读数为 108.5 MB，因此旧版存在波动。

The stress workload uses 100 synthetic 4K entries, three pins, thumbnail browsing, three OCR completions and three cancellations. The paired run sampled the host and its direct children approximately every 25 ms. Short peaks may be missed. A separate baseline run measured 108.5 MB after cooldown. The standalone stress probe reports the host peak only.

## 复测 · Reproduction

在项目根目录运行以下命令。测试程序会短暂展示合成内容，不使用日常剪贴板或历史。

Run from the repository root. The stress probe briefly shows synthetic windows and uses a separate pasteboard and history.

```bash
Checks/run-probe.sh
Checks/run-workload.sh
Checks/run-workload.sh stress
```

首次运行识字会加载系统模型。复测峰值时请同时采样主进程和 PinKitOCR。主进程单独的峰值不能代表识字期间的总占用。

Include PinKitOCR in peak measurements. The host process alone omits the cost of the system recognition model.

## 验证边界 · Verification scope

- 本轮本地全量测试共 134 项，另在干净副本运行 52 项核心测试。独立剪贴板的 30 次 PNG 往返均通过像素比较，10 条跨进程文本记录顺序正确。测试未读取日常剪贴板。
- 最终压力脚本另一次运行在冷却后为 51.76 MB，残留贴图和历史窗口均为 0。压力程序的一次 `leaks` 检查报告 0 字节泄漏，一次 `lsof` 检查未发现 IP 套接字。单次快照不能证明所有场景都没有泄漏或网络活动。
- 在开发副本使用临时测试签名检查通用 DMG、两种架构及主程序和识字程序的权限。没有使用发布私钥，也未做实际升级授权测试。

The local suite passed 134 tests. A clean copy passed 52 core tests. All 30 PNG round trips matched the original pixels and 10 cross-process text items arrived in order. A separate final stress run measured 51.76 MB after cooldown with no remaining pin or history windows. Single snapshots reported zero leaked bytes and no open IP sockets in the probe. These observations cannot guarantee behavior across all sessions. Packaging was checked with a disposable test identity. Production signing and the upgrade permission flow were outside this run.

## 第二轮优化 · Second pass

本轮以优化前的本地 0.3.11 为基线。两侧使用同一台 Mac、优化编译和相同输入，交错运行五轮。每轮独立启动进程。表中为各轮中位数的中位数和最小、最大值。P95 行先对每轮 30 次记录取第 29 个有序值。单位为毫秒。

The baseline is the local 0.3.11 source before the second pass. Both builds used the same Mac, optimized compilation and identical inputs. Five alternating runs per build used fresh processes. Values are the median of the five run statistics followed by their range in milliseconds.

| 任务 / Workload | 原版 / Before | 优化后 / After |
| --- | ---: | ---: |
| 4K PNG 编码和剪贴板写入 / PNG copy P95 | 34.38 (33.88–35.86) | 29.02 (28.64–31.63) |
| 再次复制并重新读取历史 / Recopy and reload | 24.81 (24.59–24.92) | 0.50 (0.45–0.52) |
| 首次写入历史 / First insert | 24.91 (24.72–25.16) | 23.89 (23.82–23.99) |
| 四次历史查询 / Four searches | 130.79 (130.20–131.33) | 68.61 (68.28–68.90) |

- PNG 使用 3840 × 2160 合成色块图，逐次解码并逐像素核对。五轮中有一轮超过 30 ms。改用 Up 行过滤后，文件大小取决于图像内容。一组界面拼图从 1,842,103 增至 1,989,131 字节，增加约 8%。另外两组含噪样本减小。
- 每轮历史测试写入 8 张不同的 4K 图，每张重复复制 3 次。这里是连续命中最近一张图的情况，其他条目或字节不同的文件仍需常规去重。计时含按 ID 读取、剪贴板写入、等待历史更新、重新读列表。核对字节、记录数、更新时间、ID 和收藏状态。记录过程异步，纯剪贴板反馈没有 98% 的提速。
- 搜索测试在独立窗口内容视图中加载 100 条约 3800 个字符的合成文本，依次切换两次命中与两次未命中。每轮预热一组后测五组，计时包含布局，结果核对在计时区外。没有测量实际按键至屏幕亮起的全部延迟。
- 关闭全局快捷键与历史、未展开菜单时，锁屏时启动 4 秒后的物理内存读数中位数为 14.65 MB 和 13.63 MB。图标移到首次打开菜单时加载，展开菜单后的差值未测。此短时读数不能替代默认待机测量。重复复制场景的峰值范围重叠，无法认定峰值降低。

The PNG test checks every pixel on a 4K color grid. One new run exceeded 30 ms. The Up filter produced an 8% larger file on one UI collage. The history test checks eight new images and 24 copies per run, including persistence and list reload. It does not measure clipboard latency alone. Search uses 100 synthetic text items and four queries per group. Startup measurements with shortcuts and history disabled are not steady-state idle results. Peak memory ranges overlapped in the history test.

锁屏下补测了贴图窗口释放。每轮打开三张 4K 贴图，关闭后约一秒采集物理内存。五轮中位数为 121.59 MB 和 22.27 MB。完整压力场景单次对照中，关闭后 60 秒读数为 150.83 MB 和 50.33 MB。包含 OCR 子进程的采样峰值约为 316 MB，仍高于 250 MB 挑战目标。

锁屏下反复开关历史并快速切换选中行，`leaks` 在优化前后均报告少量 `_NSDisplayLink` 对象。20 次之后分别为 4608 和 4224 字节。该现象与大图内存释放分开记录，仍需在解锁桌面复测。

In five alternating runs with the screen locked, three closed 4K pins left a median process footprint of 121.59 MB before and 22.27 MB after detaching their views. A single full cooldown check reached 50.33 MB. The sampled combined peak was about 316 MB. Rapid selection changes during repeated History panel tests still produced small display-link leak reports in both builds on the locked desktop.

Run `Checks/run-workload.sh history` to collect the timings for a new history run. It uses a temporary SQLite file and a private pasteboard.

## 第三轮优化 · Canvas and History

以第二轮结束时的本地代码为基线。屏幕锁定，使用优化编译、合成数据和独立进程。两版交错各跑五轮。下表为每轮总耗时的中位数和范围，单位为毫秒。

The baseline is the previous local build. Five alternating runs per version used optimized binaries, synthetic inputs and fresh processes with the display asleep. Values are medians and ranges of elapsed time per run in milliseconds.

| 场景 / Workload | 优化前 / Before | 优化后 / After |
| --- | ---: | ---: |
| 4K 画布取色 100 次 / 100 color samples | 1112.58 (1105.46–1150.36) | 142.47 (139.00–146.09) |
| 25 个标注，移动选区 / Move with 25 marks | 2.51 (2.47–2.56) | 0.20 (0.19–0.29) |
| 500 个标注，移动选区 / Move with 500 marks | 37.88 (37.57–38.80) | 0.18 (0.18–0.19) |

- 取色使用 1920 × 1080 点的双倍倍率画布。预热后，指针每次横移 19 点、纵移 10 点，逐次要求 AppKit 绘制并刷新 Core Animation。每轮确认绘制 100 次。另在 6 个位置核对局部重绘和完整重绘的像素。跳到远处时，重绘区域可能更大。此处未测量显示器呈现延迟。
- 移动测试预置箭头，每轮左右交替拖动 200 次，每次生成 60 个预览并提交一次，检查位置累计值和全部撤销的结果。计时只包含选区数据更新和提交，未计绘图、预置和撤销。500 个标注时，进程峰值 RSS 中位数从 11.83 MB 降到 6.01 MB。
- 每轮开关历史面板 20 次，每次依次选中 10 条文本记录。筛选控件拆分前，关闭后 `leaks` 报告的残留中位数为 5376 字节（4928–6144）。拆分后五轮均为 0。该结果只覆盖这组操作和采样时点。

The color probe forces 100 AppKit draws and Core Animation flushes on a 2× canvas. Six partial redraws were checked against full bitmap renders. Display latency was outside the test. The move probe performs 200 drags of 60 previews each, excluding drawing and undo. With 500 arrows, median process peak RSS fell from 11.83 to 6.01 MB. After 20 History panel cycles with 10 text selections each, the median leak report fell from 5376 bytes to zero in this scenario.

本轮锁屏回归通过 121 项，另有 19 项待桌面交互和默认快捷键验证。独立剪贴板验证通过 30 次 4K PNG 往返及 10 条跨进程记录。此次单轮 PNG P95 为 30.24 ms，略高于 30 ms。压力测试约每 10 ms 同步采样父进程和直接子进程，合计峰值为 324.04 MB，超过 250 MB 目标。关闭后 60 秒为 54.97 MB，贴图和历史窗口残留数为 0。冷却期间的一次泄漏检查报告 0 字节。以上单轮压力读数不能用于判定性能变化趋势。

With the display asleep, 121 tests passed. Another 19 require desktop interaction or exclusive access to the default shortcuts. The private pasteboard passed 30 PNG round trips and 10 cross-process records. A single run measured 30.24 ms PNG P95. The combined host and OCR footprint sampled every 10 ms peaked at 324.04 MB, above the 250 MB target. After 60 seconds the host used 54.97 MB with no pin or History windows remaining. One leak check during cooldown reported zero bytes.

## 2026-12-25 解锁桌面复验 · Unlocked desktop

在同一台 Mac 上重新运行 0.3.11 构建 15 的完整测试。XCTest 共 140 项通过，零失败、零跳过。按测试名称与锁屏记录比对，新增覆盖 7 项面板交互、5 项导航、4 项窗口渲染、2 项快捷键和 1 项菜单栏顶部命中测试。

- 检查了 33 张测试截图，覆盖中英文、深浅外观、录入与冲突提示、历史预览、截图工具栏、贴图和 JSON。离屏位图未呈现的玻璃按钮背景在实际窗口中正常显示。另用合成窗口测试取色，4 个指针位置的局部刷新与强制全量刷新逐像素一致。
- 历史面板复测 3 轮。每轮开启并关闭 20 次，每次依次选中 10 条文本记录。每轮结束后的 `leaks` 检查均报告 0 字节。
- 从 `Checks/NativeProbe.swift` 单独运行 4K 图像复制测试，5 个独立进程各做 30 次。150 次往返像素校验全部通过。各轮 P95 中位数为 29.92 ms，范围 29.13–38.79 ms，2 轮超过 30 ms。

All 140 tests passed with no skips, including the 19 deferred in the locked session. Review covered 33 synthetic window images. Partial and full color-picker updates matched pixel for pixel at four positions. Three more runs of 20 History cycles each reported zero leaked bytes at the sampling points. All 150 private pasteboard PNG round trips matched the source pixels. The median P95 across five runs was 29.92 ms (29.13–38.79 ms). Two runs exceeded 30 ms.

独立 Release 构建保留默认快捷键，关闭历史，略过首次提示。预热 30 秒，每 20 秒采一次，共 7 次。两分钟内 `proc_pid_rusage` 的物理内存读数为 14.70–14.78 MB，`ps` 累计 CPU 用时从 0.08 秒变为 0.09 秒，`ri_pkg_idle_wkups` 增量为 0。其他测试使用独立进程，未计入待机数值。

按首轮压力场景复测一次，约每 10 ms 采样一次主进程和直接子进程的物理内存之和。合计峰值 315.46 MB，仍超过 250 MB 挑战目标。结束 60 秒后主进程为 50.15 MB，贴图和历史窗口残留数为 0，识字子进程均已退出。冷却期间的一次 `leaks` 检查报告 0 字节。测试使用独立剪贴板和合成数据，未覆盖已安装版本的升级授权流程。

Seven readings over two minutes after a 30-second warm-up measured 14.70–14.78 MB for the isolated Release app with default shortcuts, history off and the first-run hint suppressed. Reported CPU time advanced from 0.08 to 0.09 seconds with no increase in package idle wakeups. A separate stress run sampled the host and OCR helpers every 10 ms. Their combined peak was 315.46 MB, above the 250 MB stretch goal. After 60 seconds the host used 50.15 MB with no pin or History windows and no OCR helpers remaining. A single leak check during cooldown reported zero bytes. Upgrade permissions were outside this test.

## 0.3.12 (16) · 2026-12-25

在同一台 Mac 上，完整回归中 151 项通过，1 项因指针靠近屏幕边缘而跳过。将历史悬停测试的窗口定位移到显示窗口之后，单独复测通过。合计覆盖 152 项。干净副本的 65 项核心测试全部通过。单独复测和核心测试中，Xcode 各报告一次线程优先级等待警告，完整回归未报告该警告。

- 使用 ScreenCaptureKit 采集测试进程自己的窗口，验证预览更新、中断保留、编辑、保存和复制。另测取消时剪贴板不变。未采集用户桌面，未实测第三方应用的滚动兼容性。
- 上下滚动分别对合成帧逐像素检查，另测重复帧、反向、无法匹配、回滚和像素上限。独立优化构建的拼接压力测试用 48 个 1440 × 1440 的中英文文本窗口，每次下移 384 像素。结果为 1440 × 19488，全部 48 段回比一致。一次运行中，单帧追加 P95 为 2.15 ms，进程物理内存峰值约 136.59 MB。计时只包含拼接和缩略图生成，峰值包含合成输入与结果核对。
- 登录项启用、关闭、待批准、外部状态变化和失败只做模拟验证，未实际注册登录项或注销。通用 DMG 在本机用临时签名验证，未测试覆盖安装或升级授权。

The full suite passed 151 tests and skipped one pointer-dependent case. The hover test passed separately after the test panel was positioned after opening, covering 152 distinct cases in total. All 65 core tests passed in a clean copy. Xcode reported a priority inversion warning in the separate hover and core runs. ScreenCaptureKit tests used only a window owned by the test process. Login item changes were simulated. No third-party window capture, login session, or upgrade was tested.

One optimized stitching probe used 48 overlapping 1440 × 1440 text frames, moving 384 pixels each time. All source regions matched the 1440 × 19488 output pixel for pixel. Appending a frame and updating the preview took 2.15 ms at P95. The process peaked at 136.59 MB including input generation and output checks.

独立 Release 应用保持默认快捷键和关闭历史的状态。预热 30 秒，之后 120 秒内采样 7 次。物理内存 13.96–14.19 MB，进程累计 CPU 用时显示值从 0.09 秒变为 0.10 秒，包空闲唤醒计数增量为 0。其他测试进程未计入。

An isolated Release app with default shortcuts and history off used 13.96–14.19 MB across seven samples over two minutes after a 30-second warm-up. Reported CPU time advanced by 0.01 seconds and package idle wakeups did not increase.

## 0.3.13 (19) · 2026-12-25

Apple M4 Pro、macOS 27.3。本机签名 Release 构建保留两个默认快捷键，关闭历史和智能粘贴。预热 30 秒后每 20 秒采样一次。两分钟的 7 个物理内存读数为 13.98–14.14 MB，进程累计 CPU 用时从 0.08 秒增加到 0.09 秒，包空闲唤醒增量为 0。主动截图、识字和展开历史面板时的占用不在此次采样范围内。

完整回归 162 项通过，零失败、零跳过。核心测试单独执行 70 项通过，期间出现一次线程优先级等待警告。主程序与识字程序均启用强化运行时，仅识字程序启用 App Sandbox。智能粘贴的真实快捷键测试使用「文本编辑」，详见[验收记录](smart-paste.md)。

On an Apple M4 Pro running macOS 27.3, the locally signed Release build used both default shortcuts with history and Smart Paste off. After 30 seconds of warm-up, seven samples over two minutes measured 13.98–14.14 MB of physical memory. Reported CPU time increased by 0.01 seconds. Package idle wakeups did not increase. This run did not measure active use. All 162 tests passed without skips. The separate 70-test core suite passed with a priority inversion warning. Cross-app Smart Paste was verified in TextEdit only.
