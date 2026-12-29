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

## 0.4.0 开发构建 · 2026-12-25

本机 Apple M4 Pro，macOS 27.3。以下各场景各一轮，反映当次负载。它们使用开发过程中的隔离快照，不能当作最终 DMG 的性能保证或版本间提速结论。

- 默认待机。隔离 Release 进程保留两组默认快捷键，跳过首次提示，历史与智能粘贴关闭。预热 30 秒，每 20 秒一次，共 7 次。proc_pid_rusage 物理内存 13.29 至 13.45 MB，中位数 13.39 MB，包空闲唤醒增量 0。目标 15 MB 以内。
- 长文本搜索。在内存库写入 100 条正文超过 5000 字的合成文字，查询不同尾部标识 100 次，100 次得到唯一正确条目。模型收到查询到结果可用的中位数 27.50 ms，P95 为 28.13 ms，最大 29.17 ms。包含异步读取与匹配，不含窗口绘制。目标低于 100 ms。
- 跨进程复制。两个进程使用具名剪贴板，依靠实际定时器，不在每次写入后主动触发检查。每组 10 次，间隔 1500、650、100 ms 分别捕获 10、10、2 条。暂停项未补录。基线同样间隔记录 10、6、1 条。写入相位和系统调度影响结果。未测启用外部记录后的长期能耗。
- 图片。30 次 3840 × 2160 PNG 复制、读取与像素回比全部通过。上述两项与搜索使用 Checks/run-probe.sh。
- 压力。沿用 Checks/StressProbe.swift。100 张 4K 图、3 个贴图、100 次预览、3 次识字与 3 次取消。每约 10 ms 采样主进程与直接子进程，5711 个样本中 55 个包含子进程。合计采样峰值 319.38 MB，其中主进程 157.24 MB，识字进程 162.14 MB，超过 250 MB 挑战目标。关闭 60 秒后主进程 52.79 MB，窗口残留 0，低于 60 MB 目标。采样可能错过短峰值。另测贴图按需解码原型，采样峰值 417.66 MB，未纳入构建。

Development snapshots only, one run per scenario. Idle footprint was 13.29 to 13.45 MB. All 100 long-text lookups returned the correct result, with model latency of 28.13 ms at P95. At a 100 ms copy interval only two of ten external copies were recorded. Combined sampled peak memory reached 319.38 MB during OCR, above the 250 MB stretch goal. Host memory was 52.79 MB after 60 seconds. These runs do not establish a speedup.

## 0.4.0 构建 21 补测

开启其他应用记录后，普通模式每 0.5 秒检查一次。发现允许记录的外部变化后，在 0.8 秒内按约 65 ms 检查。可选的高速模式保持约 65 ms 间隔，默认关闭。暂停、睡眠或不允许观察时停表。此机制只能取得检查时仍在剪贴板里的内容。

- 运行 Checks/run-probe.sh。独立写进程每组写 10 条，间隔 100 ms，两种模式相间执行各 5 组。普通模式每组取得 6 条，高速模式每组按序取得 10 条。前一版试验中普通模式也出现过每组只取得 5 条。不同启动相位、系统调度和图片处理时间都会影响漏记率。1500 ms 及 650 ms 各一组，普通模式均为 10 条。100 次长文本检索全部命中，模型 P95 为 26.02 ms。
- 同一 4K 压力工作负载下，分别试了禁用图片缓存、灰度识字和直接绘制贴图。单轮峰值依次约 317、305、420 MB。均未达到 250 MB，未采用这些原型。灰度化还可能丢失彩色文字信息。
- 贴图和历史识字改为先检查图片类型、像素上限和帧数，普通单帧 PNG 直接交给本机识字进程。框选内容仍须裁剪并处理遮挡。运行 Checks/run-workload.sh stress-clip 复测前者。进程与子进程合计采样峰值为 318.72 MB，主进程 155.34 MB，识字进程 163.38 MB。关闭 60 秒后主进程 49.82 MB，无残留窗口。此轮锁屏，不作为解锁后的性能对比。此优化减少编码步骤，没有证据表明峰值显著降低。

Build 21 added opt-in rapid clipboard monitoring. Five alternating groups of ten copies, 100 ms apart, recorded six per group in normal mode and ten per group in rapid mode. Polling can still miss overwritten content. A single locked-screen run with original PNG input reached a combined sampled peak of 318.72 MB. Host footprint after 60 seconds was 49.82 MB.

高速模式的开销另用隔离进程和具名剪贴板测量。每次切换后写一条，等 1.7 秒再采集 10 秒的进程 CPU 时间。普通模式两次为 3.91 和 3.89 ms，高速模式为 19.22 和 19.17 ms。关闭与暂停各一次，分别为 0.42 和 0.44 ms，未增加记录。只用于说明轮询有代价，不代表实际整机续航或长时间平均用量。

## 0.4.0 构建 22 大图贴图

同一台 Mac 交替跑五轮旧版与新版开发快照。每轮均使用优化编译，写入 100 张合成 4K 图，保持 3 张贴图，浏览 100 条历史，执行 3 次识字和 3 次取消，检查结果和窗口释放。每约 10 ms 采集主进程与直接子进程的物理内存之和，报告每轮合计峰值，单位为十进制 MB。采样可能错过短峰。

| 显示方式 | 五轮合计峰值（MB） | 中位数（MB） |
| --- | --- | --- |
| 原尺寸打开 | 320.98、320.75、322.64、319.70、321.18 | 320.98 |
| 按预览尺寸打开 | 244.17、241.70、241.88、240.26、248.10 | 241.88 |

只缩小窗口仍测到约 319 MB。改为按预览尺寸解码，4K 图初始显示 1280 × 720 像素。五轮均低于 250 MB，识字模型与输入图像没有降采样。缩放超过预览尺寸时加载原始像素。此结果不适用于把三张图全部放大后的场景。原始数据留在 Clip 中，单测核对复制与拖放字节、还原后 3840 × 2160 的尺寸和分界像素。

交替实验仅比较工作负载峰值，将结束等待缩短为 1 秒。另跑完整 60 秒冷却，合计峰值 241.96 MB，关闭 60 秒后主进程 49.91 MB，贴图和历史窗口残留 0。运行 Checks/run-workload.sh stress 可复测，Checks/Footprint.c 只在压力测试期间运行。原始日志位于本地 build/closeout/paired.log 及 candidate 目录。

Five alternating pairs on the same Mac measured median combined peaks of 320.98 MB with full-size pins and 241.88 MB with initial previews. OCR still receives the original selection. Zooming in loads the original pixels. The figures apply only to this workload at the default display size.

最后用构建 22 源码执行 Checks/run-workload.sh stress，采样 6218 次，55 次含识字进程。最高一次主进程 77.19 MB，识字进程 161.73 MB，按字节相加为 238.91 MB。结束 60 秒后主进程 47.60 MB，残留窗口为零。此轮为单独回验，不计入前述五对数据。日志保存在本机 build/closeout/final-stress.log。

## 0.4.2 开发构建 · 历史与长图 · 2026-12-26

对比本轮修改前后的 0.4.2 开发代码。设备为 Apple M4 Pro，macOS 27.3。两份优化构建交错运行各五次，每次使用新进程。数值为五轮中位数和范围，单位为毫秒。

| 操作 / Workload | 修改前 / Before | 修改后 / After |
| --- | ---: | ---: |
| 搜索输入占用主线程 / Search input handler | 19.02（18.77–20.60） | 0.012（0.011–0.017） |
| 搜索结果可用 / Model results ready | 19.02（18.77–20.60） | 18.88（18.76–19.82） |
| 首次读取 4K 图片预览 / First preview | 17.92（17.35–18.24） | 18.00（17.75–18.95） |
| 再次读取同组预览 / Revisited preview | 17.81（17.55–18.68） | 0.011（0.010–0.012） |
| 100 次长图滚动 / 100 long-image scroll events | 153.75（142.75–168.11） | 107.26（97.38–112.51） |

- 用 `Checks/run-workload.sh navigation` 复测历史。上表查询使用 100 条含 3900 字中文前缀和不同尾部编号的记录，每轮 24 个查询，逐个核对条目及命中摘录。采样定位到主线程的字符串匹配。后台匹配缩短了输入处理时间，结果可用时间没有明显变化。
- 每轮交替预览三张 4K 合成图片共 24 次，前三次和后 21 次分开统计。核对宽度与颜色。重复访问命中面板内的缩略图缓存，避开 ImageIO 重复解码。初次读取耗时未明显变化。关闭历史面板清空缓存。
- 长图编辑器试验使用 2250 × 13000 像素合成图。每次滚动要求更新 AppKit 画布并刷新 Core Animation。工具栏所在画布的布局次数从 100 次降至 0 次，绘制仍为 100 次。取色局部重绘试验未显示收益，未采用。以上均不包含显示器实际呈现延迟。
- 单轮复核。隔离 Release 测试包开启两个默认快捷键，关闭历史和智能粘贴，预热 30 秒后每隔 20 秒取样，共 7 次，物理内存为 13.24 至 13.35 MB。运行 `Checks/run-workload.sh stress-clip`，主程序与识字进程合计采样峰值 245.38 MB，60 秒后主程序为 50.02 MB，无贴图或历史窗口残留。运行 `Checks/run-probe.sh`，30 次 4K PNG 往返逐像素通过，100 次长文本查询全部命中，模型结果 P95 为 27.68 ms。

The comparison uses five alternating runs per optimized build. Each search run checked 24 distinct matches in 100 entries. Each preview run cycled through three 4K images 24 times. Background search freed the main thread earlier. Reusing thumbnails avoided decoding the same images again while the panel stayed open. The measurements show no clear improvement in total search time or first preview latency. Scroll timing covers AppKit updates and Core Animation submission, excluding display latency. Idle and OCR stress figures come from one run each.

<a id="history-050"></a>

## 0.5.0 · 历史搜索 / History Search

Apple M4 Pro、macOS 27.3。运行 `Checks/run-workload.sh scale`，使用优化编译、临时磁盘库和生成的 ASCII 单行文本。每组 100 条，短条目约 1 KiB，长条目约 20 MiB。每项 5 次取中位数，单位为毫秒。测试校验最后一条的完整字节、首尾搜索与末尾预览。时间不含剪贴板、开窗和绘制。

| 长条目 / Long items | 读取列表 / List | 头部首次命中 / First head hit | 头部完整搜索 / All head results | 命中末尾 / Tail | 无匹配 / Miss |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 0 | 0.08 | 2.35 | 2.35 | 2.31 | 2.24 |
| 1 | 0.16 | 0.16 | 2.36 | 20.65 | 21.18 |
| 5 | 0.16 | 0.16 | 75.27 | 93.69 | 85.23 |

另一次短文本查询包含中文、英文和数字，1,000 条记录完整搜索用时 11.10 毫秒，10,000 条用时 83.25 毫秒。各测一次，未计入界面渲染。面板按每批 100 条显示，列表快照包含所有记录的摘要。

同一台 Mac 上，0.4.5 在 5 条长文场景的列表、末尾命中和无匹配中位数分别为 15.37、593.97 和 669.42 毫秒。新版本对长 ASCII 文本按字节查找。中文、表情和混合文本使用 Unicode 匹配，不能套用上表耗时。索引只覆盖前 65,536 个 Unicode 标量，完整搜索会继续读取更长的正文。

On the same Mac, version 0.4.5 took 15.37 ms to list, 593.97 ms to match the tail and 669.42 ms for a miss with five long items. Run `Checks/run-workload.sh scale` for the optimized 0.5.0 probe with a temporary disk library. These are medians of five queries over 100 synthetic single-line ASCII entries, excluding clipboard access and UI rendering. Long ASCII entries support byte searches. Mixed and non-ASCII text uses Unicode matching. The index covers the first 65,536 Unicode scalars and the full search also checks the remainder.

运行 `Checks/run-workload.sh history`，使用独立测试剪贴板和 8 张合成 4K 图片，核对原始字节、去重、顺序和收藏。8 次新记录从复制完成到历史保存完成的中位耗时为 64.66 毫秒。24 次重复复制并重读列表的中位耗时为 0.69 毫秒。运行 `Checks/run-workload.sh navigation`，100 条含 5,000 字中文前缀的记录中，24 次查询到结果可用的中位耗时为 29.91 毫秒。

The `history` workload verifies eight synthetic 4K images using a dedicated pasteboard. Median persistence time after copy was 64.66 ms. Recopy and list refresh took a median of 0.69 ms over 24 operations. The `navigation` workload returned model results in a median of 29.91 ms for 24 queries over 100 entries with a 5,000-character Chinese prefix.
