# PinKit · 拾屏

A minimal screenshot tool for the macOS menu bar. Press **⇧⌘2**, drag to select an area, draw an arrow, and press **Return** to copy. Press **P** to keep the selection floating above other windows for reference.

[Download a preview DMG](https://github.com/wanggang8/PinKit/releases) · [简体中文](README.md) · [Contribute](CONTRIBUTING.md) · [MIT](LICENSE)

![PinKit selection and annotation toolbar with an arrow pointing to the peak of a sample chart](docs/capture.png)

## Install

Requires macOS 14 or later. One universal download covers Apple silicon and Intel. The app interface is in Simplified Chinese.

1. Download the matching `.dmg` and `.dmg.sha256` files from [Releases](https://github.com/wanggang8/PinKit/releases). In the download directory, run `shasum -a 256 -c PinKit-*.dmg.sha256` and check for `OK` beside the file. The checksum verifies file integrity, not publisher identity.
2. Open the DMG, drag **拾屏** to Applications, then eject the disk image. Launch 拾屏 from Applications and look for the viewfinder in the menu bar.
3. At first capture, allow 拾屏 in System Settings → Privacy & Security → Screen & System Audio Recording (Screen Recording on some versions). Quit and reopen the app. Updates may require renewed permission.

**Preview builds use ad hoc signing and have no Developer ID signature or Apple notarization.** macOS may block the first launch. Only if you trust the source, follow [Apple’s instructions](https://support.apple.com/en-us/102445) for Open Anyway under Privacy & Security. Stop if the checksum fails or macOS reports malware.

## Shortcuts

| Task | How |
| --- | --- |
| Capture and annotate | ⇧⌘2 to select. Add shapes, arrows, pen strokes, text or pixelation. ⌘Z to undo, ⇧⌘Z to redo |
| Copy or save | Return or ⌘C copies, ⌘S saves a PNG, Esc cancels. Enable 框选后松手即复制 to copy on release |
| Pin a reference | Press P after selecting. Scroll to zoom, ⌘-scroll to change opacity, double-click to restore original size |
| Retrieve an item | ⇧⌘1 opens history. Search and click to copy, use ↑ ↓ and Return, or press ⌘1–9 for the first nine filtered results |
| Extract text, pick a color or format JSON | Choose 识别文字, 屏幕取色 or 格式化 JSON from the menu bar. OCR uses Apple Vision on device. Colors are copied as HEX |

Only capture and history have global shortcuts by default. Use the menu bar or change conflicting shortcuts in 设置 → 通用与快捷键. PinKit follows the system appearance and respects Reduce Transparency.

## Privacy and limitations

- History is off by default. Opening the panel does not start recording. Under 历史与隐私, opt into screenshot and copy history separately. Monitoring copies from other apps requires another opt-in.
- External clipboard monitoring checks for changes about once a second and can miss rapid copies. Sensitive-item markers and app exclusions cannot catch every secret. Pause recording before copying sensitive content.
- History is stored locally in the sandbox at `Application Support/PinKit/history.sqlite` without additional encryption. Limits are 100 entries and 200 MiB of payload. Turning off recording does not clear existing data.
- No account or uploads. Save important pins, OCR results and JSON drafts before quitting. These are temporary.
- Preview testing is still limited for system permission changes, the native save dialog and memory recovery after heavy OCR use. Check images before sharing. Pixelation alone may leave sensitive information recoverable.

## Build

Open `PinKit.xcodeproj` in Xcode 26 or newer, select PinKit and My Mac, and press ⌘R. Alternatively, run `scripts/package.sh` to build a universal DMG and checksum in `dist/`. No external dependencies or developer certificate are required.

[Testing and releases](CONTRIBUTING.md) · [Report a vulnerability](SECURITY.md) · [MIT license](LICENSE)
