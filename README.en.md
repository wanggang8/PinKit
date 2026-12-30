<p align="center"><a href="README.md">简体中文</a> &nbsp; / &nbsp; <strong>English</strong></p>

<h1 align="center">
  <img src="docs/icon.png" width="100" alt="" /><br />
  PinKit · 拾屏
</h1>

<p align="center">
  <strong>A minimal screenshot tool for Mac</strong><br />
  Mark up a screenshot. Press Return to copy or P to keep it in view.
</p>

<p align="center">
  <a href="https://github.com/wanggang8/PinKit/releases/latest"><img src="docs/download-en.svg" alt="Download for macOS" width="212" /></a>
</p>

<p align="center"><sub>macOS 14+ &nbsp; · &nbsp; Apple silicon &amp; Intel &nbsp; · &nbsp; Persistent signature · Not notarized by Apple</sub></p>

![PinKit’s annotation toolbar and a red arrow highlighting the peak of a sample chart](docs/capture-en.png)

## Why PinKit

- **Two shortcuts to remember.** Press <kbd>⇧⌘2</kbd> to capture or <kbd>⇧⌘1</kbd> to open History. Pin images, recognize text and pick colors with the mouse.
- **Native and lightweight.** Built with Swift, AppKit and SwiftUI, with no third-party runtime. PinKit used about **14 MB at idle** in [local tests](docs/performance.md). The text recognition helper starts on demand and exits when done.
- **Read text offline.** Copy text from a selection with Apple Vision. No account or image upload is required. PinKit covers pixelated areas with a solid fill before recognition.
- **History is opt-in.** Choose whether to keep screenshots and other copies separately. PinKit polls the system clipboard only when you also enable recording from other apps.
- **At home on macOS.** Switch between English and Simplified Chinese instantly. PinKit follows your appearance and Reduce Transparency settings. Floating controls use Liquid Glass on macOS 26 and later when display settings allow.

## One screenshot, three ways to use it

**Point out the peak.** Press <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>2</kbd>, select the chart and draw an arrow toward Friday’s run. Press Return to copy it, then paste it into a conversation. For quick captures, turn on copy on release.

**Keep a reference in sight.** Press <kbd>P</kbd> to float the chart beside your report. It stays visible as you switch windows. Scroll to zoom, hold ⌘ and scroll to change opacity, or double-click to restore its size.

![A training journal example beside a pinned chart with zoom and opacity controls](docs/pin-en.png)

**Take the number with you.** Select the distance and click the text recognition tool to copy “42.6km” into your notes. To reuse the blue line in a presentation, choose Pick Color in the menu bar and click the line to copy its HEX value.

Open History, Pick Color, Edit JSON or Settings from More Actions in the capture toolbar. Right-click or press H to restore a hidden toolbar. Reset Shortcuts keeps your language, copy and privacy preferences.

## Using PinKit

[What changed](CHANGELOG.md) · [0.4.0 features and limitations](docs/0.4.0.md#english)

> These controls are in development. Release 0.5.1 still uses the previous toolbar. See the [design rules](DESIGN.md), [interactive prototype](docs/interaction-prototype.html) and [acceptance checklist](docs/interaction-acceptance.md).

- **Copy text.** Use Copy Text or press O after selecting. A successful copy closes the capture. For standalone text recognition, release to copy or hold ⌥ when releasing to edit first.
- **Resume editing.** Copying text or a color, or canceling a marked or scrolling capture, keeps one editable draft in memory. Choose Resume Editing in the menu bar. The draft includes the original selection, including pixels under redactions, and its local annotation history. You can discard it. Clearing History, sleeping or quitting removes it too.
- **Pick lines.** Select Text in Image lets you click or drag across lines. Start with ↑ or ↓ on a visible line, hold Shift to extend, press ⌘C to copy and stay, Return to copy and close or Esc to go back. To copy part of a line, open Edit Text, select the substring and press ⌘C.
- **Review first.** Click Edit Text or press ⇧O. In both the text and JSON editors, ⌘↩ copies the current text and returns. Esc goes back without copying. Formatting and minifying JSON change only the draft. Use the context menu to edit text from a pin without closing it.
- **Capture an area.** Click to select the visible rectangle of a highlighted window, or drag for a custom area. Use Tab or Shift-Tab to cycle windows and Return to select one. Tab then focuses the toolbar. Tab or Shift-Tab moves between buttons. Return activates the focused button and Esc returns to the canvas. Hold ⌥ as you release to edit even when quick copying is on. Choose **Capture Last Area** to take a fresh screenshot with the previous bounds.
- **Edit a mark.** Open Markup to see the tools. The arrow stays visible. Press ⌘↩ while entering a text annotation to commit it and copy the image. Choose the pointer, then drag a mark or its handles. Double-click text to edit it. Right-click to change its style. Delete removes the selected mark. Find solid redaction, numbering and highlighting under **More Actions**.
- **Save to a folder.** Use **Quick Save** in More Actions to choose a folder on first use. Later saves there use a unique filename. Press ⇧⌘S or Option-click Save for Quick Save. ⌘S opens the save dialog.
- **Use a reference.** Drag a pin to move it. Option-drag to copy its image into another app. Lock it to click through to the app below. Use the padlock to unlock it, or manage all pins from the menu bar. Large images open as smaller previews. Zoom in to load the original or double-click to restore its size within the screen. Copying, saving and dragging use the original image.
- **Sample a pixel.** Move the pointer, use the arrow keys for one-pixel steps and press Return. Right-click to choose HEX, RGB or HSL. Esc cancels.
- **Edit text.** Join lines, clean up spaces or restore the original OCR result. Format or minify JSON and locate syntax errors by line and column.

## Capture a scrolling page

<p align="center">
  <img src="docs/scroll-en.png" width="536" alt="Scrolling Capture toolbar with manual scrolling, Scroll Up and Scroll Down" />
</p>

1. Bring the window to the front. Press **⇧⌘2**, select content inside that window, and click **Scrolling Capture** in the toolbar. You can also choose **Scrolling Capture** from the menu bar before selecting the area.
2. Choose **Scroll Up** to capture older messages or **Scroll Down** to continue down a page. PinKit waits for movement to settle before joining each step. The toolbar shows the image size and how many pixels have been added.
3. You can also scroll manually in the selection. The first successful join locks the direction. **Pause** keeps the current image. If the page moves back, return to the overlap and resume in the same direction. If the page stops growing, you can wait for new content or choose **Copy**.
4. If the preview stops growing, scroll back until the two frames overlap. If they still do not match, click **Align**. Move the slider until the edges match across the dashed line. Use the stepper to adjust one pixel at a time. You can switch direction before the first join. Choose **Join** to add the frame or **Back** to discard the adjustment. Missing content cannot be reconstructed.
5. Choose **Copy** to copy the whole image or **Edit** to review and annotate it. Scroll or use Page Up and Page Down. Home and End jump to the top and bottom.

Click **Cancel** to discard the capture. During capture, Return and Esc may act on the original window while it has focus.

Auto Scroll needs permission to send scroll events. If you just granted access, save temporary work, quit PinKit and reopen it. If you see **Settings…**, you can keep scrolling manually with only Screen Recording access. Opening Settings interrupts capture. Save any content you want to keep first.

Select vertical content on one display. Avoid fixed headers, animations, and repeating patterns. Switching apps interrupts capture. At 32,768 pixels in height or 35,389,440 total pixels, PinKit stops adding content and keeps the current image.

## Find the thing you just copied

Choose what to keep in Settings → History & Privacy. Once recording is on, press <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>1</kbd> to find the chart you marked up, the distance you recognized or the color you sampled. Click an item to copy it again or star it for later. Click the eye or use the arrow keys to lock the preview. Pointer movement never changes the selection. Earlier copies are not imported.

**Find a line in a long document.** History fetches 100 summaries per page. One- and two-character Chinese queries use a dedicated index. PinKit shows early matches while checking the rest of each document. It also finds nonconsecutive characters. Jump to the match, page through longer entries and copy the complete text.

**Filter by source app.** Use the filter next to the categories. PinKit uses the clipboard source marker when available. Otherwise it estimates the source from the frontmost app at detection time. Icons identify links, HEX colors, JSON and common code snippets.

**Recover image previews.** PinKit regenerates missing previews from available originals during an upgrade or on demand. If the original is missing or damaged, History marks it unavailable and keeps its favorite and surviving previews. Permanent removal requires confirmation.

**Copy large items in bursts.** PinKit can stage queued copies in anonymous local temporary files until processing finishes or is canceled. If the queue fills, PinKit reports the missed entry and leaves the clipboard unchanged. [See measurements and limits](docs/history-reads.md)

**Search text in screenshots.** With screenshot recording enabled, turn on **Search text in screenshots** under History & Privacy. Local recognition runs in the background for new captures only. It skips screenshots with mosaic or solid masks. Reopen History to see new results. Switching it off stops indexing. Existing results stay with their screenshots until you delete them.

**Copy files again.** Under Copies from other apps → Options, enable **Record file paths**. Multiple files stay together as one entry. PinKit stores only local paths and references the files currently at those paths. If a file is missing or unavailable, the clipboard stays unchanged.

In the preview, choose Edit a Copy or Edit Text, or press ⌘E. Back keeps the list in place. Copying leaves the original entry intact. Images also offer Copy Text. If recognition fails, retry in the same list. Right-click an image to annotate or save it. Pause recording from the menu bar. Choose **Clear History**. Favorites are kept by default.

The × in the search field clears your query and keeps the current category. Esc cancels any input composition first, then clears the query. With an empty query, Esc closes History.

**Smart Paste for text (experimental)** is off by default. Enable it under Settings → History & Privacy. Focus the destination before opening History. When the footer says “paste”, click, press Return or use ⌘1–9 to copy the text and attempt insertion at the original selection. Option-click or Option-Return always copies only. By default, PinKit fills only verified empty web fields in Chrome.

**Web paste compatibility** is off by default. Enable it in the same settings pane after granting access for Smart Paste. When you confirm a history item, PinKit checks the original window, field, and selection again. It sends ⌘V once to the target app. If access is missing or the field cannot be verified, PinKit only copies the text. Password and read-only fields are excluded. Apps can intercept paste shortcuts. PinKit never repeats them. [See tested configurations](docs/compatibility.md#english).

On macOS 27.3 or later, go to System Settings → Privacy & Security → System & App Protection Override. Click +, select PinKit from Applications and choose only the apps you need. On earlier releases, use Accessibility. [Apple’s permission guide](https://support.apple.com/en-us/149699).

Images, secure fields, recognized terminals and unverified targets get a copy only. System permissions and the destination app can restrict this feature. When the footer says “copy”, use ⌘V yourself. If prompted to check the original field, verify the result before pasting again. See the [design and verification notes](docs/smart-paste.md).

<p align="center">
  <img src="docs/history-en.png" width="650" alt="History in dark mode with a starred chart, distance and HEX value on the left and a preview on the right" />
</p>

<details>
<summary>How was idle usage measured?</summary>

A locally signed Release build of 0.3.13 (19) ran on an Apple M4 Pro Mac with macOS 27.3, both default shortcuts enabled and history and Smart Paste off. After a 30-second warm-up, we sampled every 20 seconds. In the latest two-minute run, seven readings showed **13.98–14.14 MB** of physical memory. Reported CPU time increased by about **0.01 seconds**.

In five local 0.4.0 stress runs, PinKit kept three 4K pins at their initial preview size, displayed 100 history previews and recognized text. The app and helper reached a combined sampled peak of **240.26 to 248.10 MB**. Expanding pins to their original size uses more memory. [See workloads, limitations and reproduction steps](docs/performance.md).

</details>

## Get started

Drag 拾屏 from the DMG to Applications. Launch it and look for the viewfinder in your menu bar. Grant Screen Recording permission and reopen PinKit before your first capture. Check the installation notes below before installing or updating.

To open PinKit automatically, enable **Launch at login** in Settings → General & Shortcuts. This is off by default. If macOS needs approval, choose Open System Settings to review Login Items.

> **Quit PinKit before upgrading to 0.5.1.** PinKit rebuilds the indexes and keeps your 0.5.0 entries and favorites. Back up the entire `~/Library/Application Support/PinKit/History/` folder first if you may need to downgrade. Version 0.5.0 cannot read the upgraded format. From 0.4.5 or earlier, save the items you need before upgrading. The old `history.sqlite` stays on your Mac without being imported.
>
> To support Smart Paste across apps, the main app runs without App Sandbox and has broader local file access. Hardened Runtime remains enabled and the OCR helper runs in a separate sandbox. Turning off Smart Paste does not restore the main app’s sandbox.

<details>
<summary><strong>Install, verify and grant permissions</strong></summary>

1. Open [Releases](https://github.com/wanggang8/PinKit/releases/latest). Download the matching `.dmg` and `.dmg.sha256` under **Assets**. In the download directory, run `shasum -a 256 -c PinKit-*.dmg.sha256` and look for `OK` next to the file. A checksum verifies file integrity. It cannot identify the publisher.
2. Open the DMG, drag **拾屏** to Applications and eject the disk image. Launch PinKit from Applications and look for the viewfinder in the menu bar.
3. At first capture, allow PinKit in System Settings → Privacy & Security → Screen & System Audio Recording (Screen Recording on some versions). Quit and reopen PinKit.

> **PinKit uses a persistent self-signed certificate and has no Apple notarization.** The certificate is independent of Apple Developer ID. If macOS blocks the first launch, follow [Apple’s instructions](https://support.apple.com/en-us/102445) for Open Anyway only if you trust the source. Stop if verification fails or macOS reports malware.

</details>

<details>
<summary><strong>Shortcuts and annotation tools</strong></summary>

Only two global shortcuts are set by default. Every tool is available in the menu bar. Change bindings in Settings → General & Shortcuts.

| Task | How |
| --- | --- |
| Capture | **⇧⌘2**, then drag. Annotate with rectangles, ellipses, arrows, pen strokes, text or pixelation |
| Copy or save | Return or ⌘C copies, ⌘S saves a PNG, Esc cancels. Enable “Copy on mouse release” for faster captures |
| Edit | ⌘Z undoes, ⇧⌘Z redoes. Drag the toolbar by its handle or press H to hide and show it |
| Pin a reference | Press P after selecting, or copy an image and choose Pin Image. Scroll to zoom, ⌘-scroll to change opacity, double-click to restore size |
| Retrieve an item | **⇧⌘1** opens History. Search and click to copy, use ↑ ↓ to preview and Return to copy, or press ⌘1–9 for the first nine filtered results |
| Read text, sample a color or format JSON | Choose Recognize Text, Pick Color or Edit JSON. OCR runs on-device with Vision. Colors default to HEX |

</details>

<details>
<summary><strong>Switch languages</strong></summary>

Starting with **0.3.9**, PinKit follows your system language preferences by default. Choose **语言 / Language** in the menu bar or open Settings → General & Shortcuts. Select System, 简体中文 or English. The change takes effect immediately and persists across launches. Version 0.3.8 has a Chinese-only interface.

<img src="docs/settings-en.png" width="440" alt="Language, launch at login, copy on mouse release and keyboard shortcuts" />

Switching keeps your shortcuts, pins and drafts. It leaves copied content and OCR languages unchanged. macOS controls the language of system permission prompts and file dialogs.

</details>

<details>
<summary><strong>History and privacy</strong></summary>

- An on-demand OCR helper receives only the selection through a memory pipe and exits after recognition. Pixelated and solidly redacted areas are covered before recognition. Other annotations are ignored. The exported image still uses pixelation.
- A clipboard marker preserves the screenshot category across restarts, including when you pin and copy the image again. Other apps may remove the marker when rewriting an image. History and pins limit full image decoding to 35,389,440 pixels (8192 × 4320) to bound memory usage.
- **History is off by default.** Opening the panel never enables recording. Opt into screenshots and other copies separately in Settings → History & Privacy. Copies from other apps require another opt-in.
- External monitoring normally checks twice a second and speeds up briefly after a copy. For frequent copies, open **Options** next to **Copies from other apps** in History & Privacy and enable **Detect rapid copies**. It uses more energy and is off by default. Copies overwritten between checks can still be missed. Use **Add Apps** in the same window to exclude apps. PinKit skips recognized Apple Passwords, 1Password, Bitwarden and KeePassXC apps. App switches and browser extensions can affect detection. Pause recording before copying secrets.
- History uses `library.sqlite` and `library.sqlite.images/` under `~/Library/Application Support/PinKit/History/` without additional encryption. The defaults are 1,000 items, a 500 MiB storage budget and 30 days. Under **Retention**, choose 100 to 10,000 items, 200 MiB to 5 GiB and 7 days through unlimited. Entries expire based on the last copy time when History opens or records an item. Favorites count toward limits and stay saved. The budget covers indexes and previews and reserves room for journals. Writes may temporarily exceed it. Retention still applies with recording off. To delete favorites too, select **Also delete favorites** and confirm **Clear All History**.
- Pins, recognized text and JSON drafts disappear on quit. Save important content before quitting or updating. Inspect images before sharing. Pixelation alone may leave sensitive information recoverable.

</details>

<details>
<summary><strong>Troubleshooting</strong></summary>

**Why is History empty?** Check that recording is enabled for the category and isn’t paused. Only new items are recorded. Clicking an entry copies it and closes History. Press ⌘V in the destination app to paste.

**Why doesn’t my shortcut work?** Try the same command in the menu bar. If the shortcut shows “Inactive,” choose a different combination. If capture starts but requests permission, check Screen Recording.

**Why did macOS request permission again after an update?** Public builds 0.3.8 and 0.3.9 used ad hoc signing. macOS checks [code identity](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements/), so even a different build of the same version can require permission again. Moving to a persistent signing identity can also cause a one-time prompt.

Save drafts, quit the old version, replace it in Applications and launch the new copy. Local and GitHub signing identities differ. Switching between them can require a new grant even when the version is unchanged. Check the running copy’s screen recording status under Settings → History & Privacy. Leave existing grants in place. If capture still fails after a restart despite the switch being on, make sure only one copy is running. Only if the grant remains stale, remove PinKit from the Screen Recording list, add the current copy and relaunch it.

Testing is still limited for permission changes, the native save dialog and memory recovery after heavy OCR use.

</details>

<details>
<summary><strong>Build from source</strong></summary>

Open `PinKit.xcodeproj` in Xcode 26 or later, select PinKit and My Mac, and press ⌘R. Run `scripts/package.sh --check` to verify the universal build without external dependencies or a developer certificate. For everyday use and updates, download the signed DMG from Releases.

</details>

---

[Changelog](CHANGELOG.md) · [Report an issue](https://github.com/wanggang8/PinKit/issues/new/choose) · [Contributing, translation and tests](CONTRIBUTING.md) · [Report a vulnerability privately](SECURITY.md) · [MIT license](LICENSE)
