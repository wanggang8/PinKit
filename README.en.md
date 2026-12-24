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
  <a href="https://github.com/wanggang8/PinKit/releases"><img src="docs/download-en.svg" alt="Download for macOS" width="212" /></a>
</p>

<p align="center"><sub>macOS 14+ &nbsp; · &nbsp; Apple silicon &amp; Intel &nbsp; · &nbsp; Preview · Not notarized by Apple</sub></p>

![PinKit’s annotation toolbar and a red arrow highlighting the peak of a sample chart](docs/capture-en.png)

## Why PinKit

- **Native and lightweight.** Built with Swift, AppKit and SwiftUI, with no third-party runtime. One local idle test measured about **15.7–24.2 MB** of physical memory.
- **Offline text recognition.** Select text in an image and copy it with Apple Vision on your Mac. No accounts or image uploads.
- **History is opt-in.** Choose whether to keep screenshots and other copies separately. PinKit polls the system clipboard only when you also enable recording from other apps.
- **At home on macOS.** Light and dark appearances, Reduce Transparency and instant English and Chinese switching. Floating controls use Liquid Glass on macOS 26 and later when display settings allow.

## One screenshot, three ways to use it

**Point out the peak.** Press <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>2</kbd>, select the chart and draw an arrow toward Friday’s run. Press Return to copy it, then paste it into a conversation. For quick captures, turn on copy on release.

**Keep a reference in sight.** Press <kbd>P</kbd> to float the chart beside your report. It stays visible as you switch windows. Scroll to zoom, hold ⌘ and scroll to change opacity, or double-click to restore its size.

![A training journal example beside a pinned chart with zoom and opacity controls](docs/pin-en.png)

**Take the number with you.** Select the distance and click the text recognition tool to copy “42.6km” into your notes. To reuse the blue line in a presentation, choose Pick Color in the menu bar and click the line to copy its HEX value.

## Find the thing you just copied

Press <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>1</kbd> to open History. Find your marked-up chart, the distance and the color you sampled. Click an item to copy it again or star it for later.

<p align="center">
  <img src="docs/history-en.png" width="650" alt="History in dark mode with a starred chart, distance and HEX value on the left and a preview on the right" />
</p>

Choose what to keep in Settings → History & Privacy. Recording starts when you opt in. Earlier copies are not imported.

<details>
<summary>How was idle usage measured?</summary>

One Apple M4 Pro Mac running macOS 27.3, using a Release build from the 0.3.9 build 13 source with an isolated bundle ID, global shortcuts disabled and history off. After a 60-second warm-up, we sampled physical memory with macOS `footprint` at one-minute intervals over three minutes (four readings). The readings were 15.73, 15.71, 24.18 and 24.22 MB. Cumulative CPU time from `ps` increased by 0.29 seconds over about 180 seconds, averaging 0.16% of one core.

This is one idle observation. Captures, pins, OCR and large history collections use more resources.

</details>

## Get started

Drag 拾屏 from the DMG to Applications. Launch it and look for the viewfinder in your menu bar. Grant Screen Recording permission and reopen PinKit before your first capture. Check the installation notes below before installing or updating.

<details>
<summary><strong>Install, verify and grant permissions</strong></summary>

1. Open [Releases](https://github.com/wanggang8/PinKit/releases). Download the matching `.dmg` and `.dmg.sha256` under **Assets**. In the download directory, run `shasum -a 256 -c PinKit-*.dmg.sha256` and look for `OK` next to the file. A checksum verifies file integrity. It cannot identify the publisher.
2. Open the DMG, drag **拾屏** to Applications and eject the disk image. Launch PinKit from Applications and look for the viewfinder in the menu bar.
3. At first capture, allow PinKit in System Settings → Privacy & Security → Screen & System Audio Recording (Screen Recording on some versions). Quit and reopen PinKit.

> **Apple has not notarized these previews.** Preview builds have no Developer ID signature. If macOS blocks the first launch, follow [Apple’s instructions](https://support.apple.com/en-us/102445) for Open Anyway only if you trust the source. Stop if verification fails or macOS reports malware.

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

**Why did macOS request permission again after an update?** Public builds 0.3.8 and 0.3.9 used ad hoc signing. macOS checks [code identity](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements/), so even a different build of the same version can require permission again. Moving to a persistent signing identity can also cause a one-time prompt.

Save drafts, quit the old version, replace it in Applications and launch the new copy. Leave existing grants in place. If capture still fails after a restart despite the switch being on, make sure only one copy is running. Only if the grant remains stale, remove PinKit from the Screen Recording list, add the current copy and relaunch it.

Preview testing is still limited for permission changes, the native save dialog and memory recovery after heavy OCR use.

</details>

<details>
<summary><strong>Build from source</strong></summary>

Open `PinKit.xcodeproj` in Xcode 26 or later, select PinKit and My Mac, and press ⌘R. Run `scripts/package.sh` to generate a universal DMG and checksum in `dist/`. No external dependencies or developer certificate required.

</details>

---

[Changelog](CHANGELOG.md) · [Report an issue](https://github.com/wanggang8/PinKit/issues/new/choose) · [Contributing, translation and tests](CONTRIBUTING.md) · [Report a vulnerability privately](SECURITY.md) · [MIT license](LICENSE)
