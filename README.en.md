<p align="center"><a href="README.md">简体中文</a> &nbsp; / &nbsp; <strong>English</strong></p>

<h1 align="center">
  <img src="docs/icon.png" width="100" alt="" /><br />
  PinKit · 拾屏
</h1>

<p align="center">
  <strong>A minimal screenshot tool for Mac</strong><br />
  Capture a detail and mark it up. Return copies it. P keeps it on top.
</p>

<p align="center">
  <a href="https://github.com/wanggang8/PinKit/releases"><img src="docs/download-en.svg" alt="Download for macOS" width="212" /></a>
</p>

<p align="center"><sub>macOS 14+ &nbsp; · &nbsp; Apple silicon &amp; Intel &nbsp; · &nbsp; Preview · Not notarized by Apple</sub></p>

![PinKit’s annotation toolbar and a red arrow highlighting the peak of a sample chart](docs/capture.png)

## One screenshot, three ways to use it

**Point out the peak.** Press <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>2</kbd>, select the chart and draw an arrow toward Friday’s run. Press Return to copy it, then paste it into a conversation. For quick captures, turn on copy on release.

**Keep a reference in sight.** Press <kbd>P</kbd> to float the chart beside your report. It stays visible as you switch windows. Scroll to zoom, hold ⌘ and scroll to change opacity, or double-click to restore its size.

**Take the number with you.** Click the text recognition tool to copy “42.6 km” from the chart. To reuse the blue line in a presentation, choose Pick Color in the menu bar and click the line to copy its HEX value.

## Find the thing you just copied

Press <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>1</kbd> to open History. Find your marked-up chart, the distance and the color you sampled. Click an item to copy it again or star it for later.

<p align="center">
  <img src="docs/history-en.png" width="650" alt="History in dark mode with a starred chart, distance and HEX value on the left and a preview on the right" />
</p>

**History is off by default.** Choose what to keep in Settings → History & Privacy. No account required. Screenshots, recognition and history stay on your Mac.

## Get started

Drag 拾屏 from the DMG to Applications. Launch it and look for the viewfinder in your menu bar. Grant Screen Recording permission and reopen PinKit before your first capture. Check the installation notes below before installing or updating.

<details>
<summary><strong>Install, verify and grant permissions</strong></summary>

1. Open [Releases](https://github.com/wanggang8/PinKit/releases). Download the matching `.dmg` and `.dmg.sha256` under **Assets**. In the download directory, run `shasum -a 256 -c PinKit-*.dmg.sha256` and look for `OK` next to the file. A checksum verifies file integrity. It cannot identify the publisher.
2. Open the DMG, drag **拾屏** to Applications and eject the disk image. Launch PinKit from Applications and look for the viewfinder in the menu bar.
3. At first capture, allow PinKit in System Settings → Privacy & Security → Screen & System Audio Recording (Screen Recording on some versions). Quit and reopen PinKit.

> **Apple has not notarized these previews.** They use ad hoc signing and have no Developer ID signature. If macOS blocks the first launch, follow [Apple’s instructions](https://support.apple.com/en-us/102445) for Open Anyway only if you trust the source. Stop if verification fails or macOS reports malware.

</details>

<details>
<summary><strong>Shortcuts and annotation tools</strong></summary>

Only two global shortcuts are set by default. Every tool is available in the menu bar. Change bindings in Settings → General & Shortcuts.

| Task | How |
| --- | --- |
| Capture | **⇧⌘2**, then drag. Annotate with rectangles, ellipses, arrows, pen strokes, text or pixelation |
| Copy or save | Return or ⌘C copies, ⌘S saves a PNG, Esc cancels. Enable “Copy on release after selecting an area” for faster captures |
| Edit | ⌘Z undoes, ⇧⌘Z redoes. Drag the toolbar by its handle or press H to hide and show it |
| Pin a reference | Press P after selecting, or copy an image and choose Pin Image. Scroll to zoom, ⌘-scroll to change opacity, double-click to restore size |
| Retrieve an item | **⇧⌘1** opens History. Search and click to copy, use ↑ ↓ to preview and Return to copy, or press ⌘1–9 for the first nine filtered results |
| Read text, sample a color or format JSON | Choose Recognize Text, Pick Color or Format JSON. OCR runs on-device with Vision. Colors are copied as HEX |

</details>

<details>
<summary><strong>Switch languages</strong></summary>

Starting with **0.3.9**, PinKit follows your system language preferences by default. Choose **语言 / Language** in the menu bar or open Settings → General & Shortcuts. Select System, 简体中文 or English. The change takes effect immediately and persists across launches. Version 0.3.8 has a Chinese-only interface.

<img src="docs/settings-en.png" width="440" alt="Language selector and keyboard shortcuts" />

Switching keeps your shortcuts, pins and drafts. It leaves copied content and OCR languages unchanged. macOS controls the language of system permission prompts and file dialogs.

</details>

<details>
<summary><strong>History and privacy</strong></summary>

- **History is off by default.** Opening the panel never enables recording. Opt into screenshots and other copies separately in Settings → History & Privacy. Copies from other apps require another opt-in.
- External monitoring checks for changes about once a second and can miss rapid copies. You can exclude apps by bundle ID. Sensitive-item markers and exclusions can miss secrets. Pause recording before copying passwords.
- History lives in the sandbox at `Application Support/PinKit/history.sqlite` without additional encryption. Limits are 100 entries and 200 MiB of payload. Turning off recording keeps existing entries. Clear All History permanently removes favorites too.
- Pins, recognized text and JSON drafts disappear on quit. Save important content before quitting or updating. Inspect images before sharing. Pixelation alone may leave sensitive information recoverable.

</details>

<details>
<summary><strong>Troubleshooting</strong></summary>

**Why is History empty?** Check that recording is enabled for the category and isn’t paused. Only new items are recorded. Clicking an entry copies it and closes History. Press ⌘V in the destination app to paste.

**Why doesn’t my shortcut work?** Try the same command in the menu bar. If the shortcut shows “Inactive,” choose a different combination. If capture starts but requests permission, check Screen Recording.

**Why did macOS request permission again after an update?** Preview updates can require a new grant. Save drafts and quit the previous version before replacing it in Applications. Grant permission, reopen PinKit and check that only one copy is running.

Preview testing is still limited for permission changes, the native save dialog and memory recovery after heavy OCR use.

</details>

<details>
<summary><strong>Build from source</strong></summary>

Open `PinKit.xcodeproj` in Xcode 26 or later, select PinKit and My Mac, and press ⌘R. Run `scripts/package.sh` to generate a universal DMG and checksum in `dist/`. No external dependencies or developer certificate required.

</details>

---

[Changelog](CHANGELOG.md) · [Report an issue](https://github.com/wanggang8/PinKit/issues/new/choose) · [Contributing, translation and tests](CONTRIBUTING.md) · [Report a vulnerability privately](SECURITY.md) · [MIT license](LICENSE)
