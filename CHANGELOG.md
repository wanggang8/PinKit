# 更新记录 · Changelog

## [0.6.0](https://github.com/wanggang8/PinKit/releases/tag/v0.6.0) · 正式版 / Release

- **截图与识字**　选区工具栏保留常用操作，点「标注」展开绘图工具。点「复制文字」直接回到原应用，想改字可以点提示中的「编辑」。需要先校对或只选几行，从「更多操作」进入。
- **滚动截图**　框选后直接滚动，点「复制长图」即可。需要标注时再点铅笔。拼接中断后仍可复制已截内容。
- **编辑与恢复**　文字和 JSON 编辑器按 ⌘↩ 复制全文并关闭，⌘C 只复制选中内容。文字标注放不下时在输入框旁提示。可从菜单栏恢复最近一份带标注的截图或长图草稿，退出时清除。
- **历史**　单击复制，点眼睛或按 ↑↓ 切换预览。鼠标经过不会更换目标。识字期间改选另一条记录，迟到的结果不会覆盖新选择。编辑副本保留原记录。
- **贴图与设置**　贴图工具栏保留复制文字、复制图片、锁定和关闭。修复小屏幕预览大图时过早加载原图的问题。屏幕录制和高级选项可按需展开。

- **Capture and OCR**　Open Markup for drawing tools. Copy Text returns you to your app. Click Edit in the notification to revise the result. Use More Actions to review first or select individual lines.
- **Scrolling capture**　Select an area, scroll and click Copy. Use the pencil to annotate. If capture stops, you can still copy the portion already captured.
- **Editing and recovery**　Press ⌘↩ to copy the full text or JSON draft and close. ⌘C copies only the selection. Oversized annotations show an inline hint. Resume the most recent marked or scrolling capture from the menu bar until you quit.
- **History**　Click to copy or use the eye button and arrow keys to preview. Moving the pointer keeps the preview in place. Late OCR results no longer overwrite a newer choice. Editing a copy preserves the original.
- **Pins and settings**　Quick controls copy text or the image, lock the pin or close it. Large images now open as previews even on smaller displays. Expand advanced settings to manage screen recording and web paste.

## [0.5.1](https://github.com/wanggang8/PinKit/releases/tag/v0.5.1) · 正式版 / Release

- **升级前请退出拾屏。** 0.5.1 首次打开 0.5.0 的历史库会重建索引，保留记录和收藏。0.5.0 无法读取升级后的库。如需回退，请先备份整个 `~/Library/Application Support/PinKit/History/` 目录。更早版本的 `history.sqlite` 不会导入。
- 历史每次读取 100 条摘要，新增中文单字和双字索引。连续输入时复用已完成的搜索结果，修改关键词可以中断长文搜索。
- 长文分块写入和预览，复制保留全文。修复组合表情跨页重复、返回上一段位置偏移、截断处误报和跨块摘要缺字。
- 升级和查看图片时从原图重建缺失的预览。原始内容不可用的记录保留收藏和现有预览，其他记录仍可读写。永久移除失效记录前需要确认。
- 历史空间预算计入索引和缩略图。连续复制大内容时，拾屏可使用匿名临时文件暂存排队数据，队列满时提示未记录。自动跳过已识别的密码管理器，复制敏感内容前仍建议暂停记录。

- **Quit PinKit before upgrading.** Opening a 0.5.0 library rebuilds the indexes and preserves entries and favorites. Version 0.5.0 cannot read the upgraded library. To keep the option to downgrade, back up the entire `~/Library/Application Support/PinKit/History/` folder first. Earlier `history.sqlite` files are not imported.
- Load 100 summaries at a time, search one or two Chinese characters with a dedicated index, and narrow completed searches as you type. Changing the query cancels the previous search.
- Long text uses block writes and paged previews. Copy still includes the full text. Fixed repeated emoji, backward navigation, partial-character matches and clipped excerpts.
- PinKit rebuilds missing previews from available originals. Unavailable items keep their favorites and surviving previews without blocking other entries. Permanent removal requires confirmation.
- Storage budgets include indexes and previews. Large bursts can use anonymous temporary files. PinKit reports when the queue fills and skips recognized password managers. Pause recording before copying secrets.

## [0.5.0](https://github.com/wanggang8/PinKit/releases/tag/v0.5.0) · 正式版 / Release

- **升级前请另存需要的旧记录和收藏。** 0.5.0 使用全新的历史库。旧库保留在本机，不会迁移。已有记录开关继续生效。
- 历史默认保留 1,000 条、500 MiB 原始内容、30 天，可调整至 10,000 条、5 GiB 和不限天数。自动清理保留收藏。
- 搜索先显示摘要和索引命中，再查完整正文。长文分段预览，复制保留全文。历史图片使用独立原图和两档预览。
- 可按来源应用筛选，识别链接、色值、JSON 和常见代码。可单独开启文件路径记录和新截图文字搜索，默认关闭。

- **Save any history and favorites you need before upgrading.** Version 0.5.0 starts with an empty library and keeps recording preferences. The previous library stays on disk without migration.
- Default retention is 1,000 items, 500 MiB of originals and 30 days. Choose up to 10,000 items, 5 GiB and unlimited time. Automatic cleanup keeps favorites.
- Search shows early results while checking full text. Long entries use paged previews and copy in full. Images have separate originals and two preview sizes.
- Filter by source app and identify links, colors, JSON and common code. File path recording and local text search for new screenshots are separate opt-ins.

## [0.4.5](https://github.com/wanggang8/PinKit/releases/tag/v0.4.5) · 正式版 / Release

- 长截图可自动向上或向下滚动。画面轻微回弹时继续拼接，明显回退时保留进度并暂停，可沿原方向继续。
- 工具栏显示新增高度，标记当前截取位置。刚授权后仍无法自动滚动时，提示重开拾屏。
- Scroll up through chat history or down a page. Minor rebounds no longer end automatic capture. Larger reversals pause the capture so you can resume in the original direction.
- The toolbar shows the added height, and the preview marks the current viewport. If a new grant has not taken effect, PinKit suggests reopening the app.

## [0.4.4](https://github.com/wanggang8/PinKit/releases/tag/v0.4.4) · 正式版 / Release

- 安装和更新请从 GitHub 的 Latest 下载。主程序和识字程序沿用固定发布证书，常规构建不再提供临时签名安装包。
- 统一由历史库管理数据库事务，保留现有记录、收藏和存储格式。
- 使用 Xcode 26.3 构建时采用传统应用图标。发布构建保留 Liquid Glass 图标，并在 macOS 15 上检查同一份通用安装包能否启动。

- Install and update from the Latest GitHub release. The app and OCR helper keep the same release certificate. Routine builds no longer distribute ad hoc installers.
- History now manages each transaction on one connection. Existing entries, favorites and the database format are unchanged.
- Builds with Xcode 26.3 use the classic app icon. Release builds retain the Liquid Glass icon, and CI checks that the app in the universal DMG launches on macOS 15.

## [0.4.3](https://github.com/wanggang8/PinKit/releases/tag/v0.4.3) · 预览版 / Preview

- 滚动截图新增**自动滚动**。点击后向下滚动，随时可以暂停。页面没有新增内容时自动停下，保留预览。
- 修复微信、钉钉长截图因局部刷新或单侧浮标而断拼的问题，减少将重复图案误判为反向滚动的情况。
- 改进侧栏刷新的页面拼接。接缝无法确定时，点**手动补帧**，对齐预览后再接上。
- 修复框选层还在退出时长截图偶尔启动失败的问题。改进文字边缘和颜色抖动的匹配，减少原生页面漏拼。
- 长图编辑器支持 Page Up、Page Down、Home 和 End。滚动时工具栏保持原位。
- 搜索历史时可直接按方向键、回车或 ⌘1–9。切换关键词或分类会取消上一次等待中的复制。面板打开时会复用近期图片预览，关闭后释放。
- 切换快速连续复制时保留尚未处理的剪贴板记录。
- 智能粘贴新增**网页兼容粘贴**，默认关闭。开启后可在已验证的网页输入框中插入文字或替换选区。

- Choose **Auto Scroll** to scroll down during a scrolling capture. Pause at any time. When the page stops growing, PinKit stops scrolling and keeps the preview.
- Fixed stitching interruptions caused by small redraws and floating badges in WeChat and DingTalk. Repeated patterns are less likely to trigger a false reversal.
- Scrolling Capture now handles changing side margins. Choose **Align** to adjust the overlap before adding a frame.
- Fixed an intermittent startup failure while the selection overlay closes. Stitching now tolerates small color changes when macOS redraws text and backgrounds.
- Use Page Up, Page Down, Home and End in the long image editor. The toolbar stays put while scrolling.
- History accepts arrow keys, Return and ⌘1–9 while a search runs. Changing the query or category cancels a pending copy. Image previews are reused until you close History.
- Changing rapid copy detection preserves pending history entries.
- **Web paste compatibility** is opt-in. Insert history text or replace the selection in a verified web field.

## [0.4.1](https://github.com/wanggang8/PinKit/releases/tag/v0.4.1) · 预览版 / Preview

- 修复从截图工具栏或菜单栏启动滚动截图时，拾屏可能误选自己的框选层并提示切回应用的问题。选区超出窗口时保留框选，方便调整。
- 减少原生列表中文字边缘的细微色差造成的拼接失败。
- 历史与隐私改为分组设置。在剪贴板选项中管理排除应用和连续复制检测。清理历史默认保留收藏。
- Scrolling capture now identifies the window beneath the selection before dismissing the overlay. If the selection crosses a window edge, you can adjust it in place.
- Scrolling capture tolerates small variations in how text edges are rendered in native lists.
- History & Privacy groups recording and permission settings. Manage excluded apps and rapid monitoring under Clipboard Options. Clearing history keeps favorites by default.

## [0.4.0](https://github.com/wanggang8/PinKit/releases/tag/v0.4.0) · 预览版 / Preview

- 大图贴出时按预览尺寸解码，放大后读取原图。Chrome 智能粘贴只写入已验证的空文本框。修复历史搜索框关闭时触发的自动文字检查。
- 新增键盘选窗和工具栏焦点提示。外部复制记录支持可选高速检测。贴图和历史中的单帧 PNG 可直接交给识字进程。
- 手动滚动将焦点交还原应用，控件可以拖动，固定栏参与拼接检查。窗口点选、重复选区、标注编辑、实色遮挡、精确取色和快速保存可直接从截图流程使用。
- 历史支持全文检索、命中定位和保留收藏清理。贴图支持穿透与拖出。识字可以整理和恢复，JSON 支持压缩和语法错误定位。
- Large pins open as previews and load the original on zoom. Smart Paste supports verified empty Chrome fields. Closing History no longer schedules text checks for a query.
- Use the keyboard to select a window or focus the toolbar. Enable faster monitoring for rapid copies. Pinned and saved single-frame PNGs go directly to the OCR helper.
- Manual scrolling returns focus to the original app. Move the controls, select a window, repeat an area, edit individual marks, redact, sample pixels and save directly to a folder.
- Search full history text and clear unstarred items. Lock pins for click-through or drag them into another app. Clean up OCR results, minify JSON and find syntax errors.

## [0.3.13](https://github.com/wanggang8/PinKit/releases/tag/v0.3.13) · 预览版 / Preview

- 主程序使用强化运行时，不启用 App Sandbox。识字进程独立沙盒。新建偏好与历史，不迁移旧版数据。修正文本编辑中可写文本域缺少 AXEnabled 时的误判。
- Hardened Runtime stays enabled. The main app runs outside App Sandbox, and OCR uses a dedicated sandbox. Fresh preferences and history are kept separate. Writable text areas can omit AXEnabled.

- 实验性智能粘贴默认关闭。确认历史文字时检查原始焦点和选区。按住 ⌥ 单击或按 ⌥ 回车仅复制。图片仍只复制。
- Experimental Smart Paste is opt-in. PinKit checks the original field and selection before inserting text from History. Option-click or Option-Return copies only. Images retain copy-only behavior.

## [0.3.12](https://github.com/wanggang8/PinKit/releases/tag/v0.3.12) · 预览版 / Preview

- 新增手动滚动截图。选区内向上或向下滚动，实时预览，完成后可滚动查看并标注长图。
- 可在「通用与快捷键」开启登录时自动启动。保留原来的两个默认快捷键。
- 历史搜索框的叉号只清空搜索。Esc 依次取消输入法候选、清空搜索、关闭面板。

- Capture scrolling content in either vertical direction with a live preview. Review and annotate the stitched image before copying or saving.
- Enable Launch at login in General & Shortcuts. The two default keyboard shortcuts are unchanged.
- The History search button clears the query. Esc cancels input composition, clears the query, then closes the panel.

## [0.3.11](https://github.com/wanggang8/PinKit/releases/tag/v0.3.11) · 预览版 / Preview

- 识字前实色遮盖马赛克区域。截图来源随剪贴板条目保留，历史去重使用新截图的图像数据。
- 修复重截、复制和保存时的操作冲突。优化历史搜索、失效记录处理、贴图显隐与键位重置。截图工具栏新增「更多操作」。
- 识字按需启动并退出。TIFF 转换和 JSON 格式化移出主线程，大图增加解码上限。
- 取色时局部重绘，移动选区时共享已有标注。减少历史面板反复开关后的内存残留。

- Mask pixelated regions before OCR, preserve screenshot provenance on the clipboard and replace old image metadata when promoting a screenshot.
- Protect edits, clipboard updates and pending saves. Improve history selection, pin visibility and shortcut resets. Add More Actions to the capture toolbar.
- Run OCR in a short-lived helper. Move TIFF conversion and JSON formatting off the main thread and bound image decoding.
- Redraw only the affected area when sampling colors, share annotations across selection moves and reduce memory retained after closing History.

## [0.3.10](https://github.com/wanggang8/PinKit/releases/tag/v0.3.10) · 预览版 / Preview

- 菜单栏图标补上箭头。截图、框选识字和取色窗口覆盖菜单栏，贴图和保存对话框仍位于选区之上。
- 发布构建要求固定的签名证书，避免不同版本使用临时签名造成录屏授权失效。首次切换签名身份可能需要再次授权。

- Added the pointer to the menu bar icon. Capture, OCR and color sampling now cover the menu bar while pins and dialogs stay above the selection.
- Release packages require a persistent signing identity. Switching from an ad hoc build may require a fresh Screen Recording grant.

## [0.3.9](https://github.com/wanggang8/PinKit/releases/tag/v0.3.9) · 预览版 / Preview

- 默认跟随系统语言，可以在菜单栏或设置中即时切换简体中文和英文。保留贴图、草稿、历史和快捷键。
- 新增英文历史搜索词，优化英文快捷键宽度和深色工具栏的图标对比度。
- 收紧历史面板和设置页底部间距。图片尺寸紧跟预览，识字完成提示优先靠近工具栏。

- PinKit follows the system language by default. Switch between Simplified Chinese and English in the menu bar or Settings without losing pins, drafts, history or shortcuts.
- Search history by English item type. Expanded shortcut labels and improved dark toolbar contrast.
- Trimmed excess space in History and Settings. Image dimensions stay with the preview, and OCR feedback appears near the toolbar when space allows.

## [0.3.8](https://github.com/wanggang8/PinKit/releases/tag/v0.3.8) · 首个公开预览版 / First public preview

- 支持截图标注、贴图、文字识别、取色、JSON 格式化和可选的本地历史。界面为简体中文。
- Capture and annotate screenshots, pin references, recognize text, pick colors, format JSON and optionally keep local history. The interface is in Simplified Chinese.
