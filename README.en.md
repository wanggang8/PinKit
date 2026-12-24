# PinKit · 拾屏

[简体中文](README.md) · **English**　｜　[Download DMG](https://github.com/wanggang8/PinKit/releases) · [Changelog](CHANGELOG.md) · [Report an issue](https://github.com/wanggang8/PinKit/issues/new/choose)

A minimal screenshot tool for the macOS menu bar. Press **⇧⌘2**, drag to select an area, draw an arrow, and press **Return** to copy. Need a reference while you write? Press **P** to float the selection above other windows.

![PinKit’s annotation toolbar and a red arrow highlighting the peak of a sample chart](docs/capture.png)

Requires macOS 14 or later. One universal DMG covers Apple silicon and Intel. No account required. Screenshots, text recognition and history stay on your Mac.

## Install

1. Open [Releases](https://github.com/wanggang8/PinKit/releases). Download the matching `.dmg` and `.dmg.sha256` under **Assets**. In the download directory, run `shasum -a 256 -c PinKit-*.dmg.sha256` and look for `OK` next to the file. A checksum verifies file integrity. It cannot identify the publisher.
2. Open the DMG, drag **拾屏** to Applications and eject the disk image. Launch PinKit from Applications and look for the viewfinder in the menu bar.
3. At first capture, allow PinKit in System Settings → Privacy & Security → Screen & System Audio Recording (Screen Recording on some versions). Quit and reopen PinKit.

> **Apple has not notarized these previews.** They use ad hoc signing and have no Developer ID signature. If macOS blocks the first launch, follow [Apple’s instructions](https://support.apple.com/en-us/102445) for Open Anyway only if you trust the source. Stop if verification fails or macOS reports malware.

## Everyday shortcuts

Only two global shortcuts are set by default. Every tool is available in the menu bar. Change bindings in Settings → General & Shortcuts.

| Task | How |
| --- | --- |
| Capture | **⇧⌘2**, then drag. Annotate with rectangles, ellipses, arrows, pen strokes, text or pixelation |
| Copy or save | Return or ⌘C copies, ⌘S saves a PNG, Esc cancels. Enable “Copy on release after selecting an area” for faster captures |
| Edit | ⌘Z undoes, ⇧⌘Z redoes. Drag the toolbar by its handle or press H to hide and show it |
| Pin a reference | Press P after selecting, or copy an image and choose Pin Image. Scroll to zoom, ⌘-scroll to change opacity, double-click to restore size |
| Retrieve an item | **⇧⌘1** opens History. Search and click to copy, use ↑ ↓ to preview and Return to copy, or press ⌘1–9 for the first nine filtered results |
| Read text, sample a color or format JSON | Choose Recognize Text, Pick Color or Format JSON. OCR runs on-device with Vision. Colors are copied as HEX |

## Switch languages

Starting with **0.3.9**, PinKit follows your system language preferences by default. Choose **语言 / Language** in the menu bar or open Settings → General & Shortcuts. Select System, 简体中文 or English. The change takes effect immediately and persists across launches. Version 0.3.8 has a Chinese-only interface.

![PinKit Settings showing the language selector and default shortcuts](docs/settings-en.png)

Switching keeps your shortcuts, pins and drafts. It leaves copied content and OCR languages unchanged. macOS controls the language of system permission prompts and file dialogs.

## History and privacy

- **History is off by default.** Opening the panel never enables recording. Opt into screenshots and other copies separately in Settings → History & Privacy. Copies from other apps require another opt-in.
- External monitoring checks for changes about once a second and can miss rapid copies. You can exclude apps by bundle ID. Sensitive-item markers and exclusions can miss secrets. Pause recording before copying passwords.
- History lives in the sandbox at `Application Support/PinKit/history.sqlite` without additional encryption. Limits are 100 entries and 200 MiB of payload. Turning off recording keeps existing entries. Clear All History permanently removes favorites too.
- Pins, recognized text and JSON drafts disappear on quit. Save important content before quitting or updating. Inspect images before sharing. Pixelation alone may leave sensitive information recoverable.

## FAQ

**Why is History empty?** Check that recording is enabled for the category and isn’t paused. Only new items are recorded. Clicking an entry copies it and closes History. Press ⌘V in the destination app to paste.

**Why doesn’t my shortcut work?** Try the same command in the menu bar. If the shortcut shows “Inactive,” choose a different combination. If capture starts but requests permission, check Screen Recording.

**Why did macOS request permission again after an update?** Preview updates can require a new grant. Save drafts and quit the previous version before replacing it in Applications. Grant permission, reopen PinKit and check that only one copy is running.

Preview testing is still limited for permission changes, the native save dialog and memory recovery after heavy OCR use.

## Development

Open `PinKit.xcodeproj` in Xcode 26 or later, select PinKit and My Mac, and press ⌘R. Run `scripts/package.sh` to generate a universal DMG and checksum in `dist/`. No external dependencies or developer certificate required.

[Contributing, translation and tests](CONTRIBUTING.md) · [Report a vulnerability privately](SECURITY.md) · [MIT license](LICENSE)
