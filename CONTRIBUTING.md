# 参与开发 · Contributing

欢迎用中文或英文提交问题和改动。请注明 macOS、芯片、拾屏版本、复现步骤、预期和实际结果。截图请用模拟内容。安全问题请走[私密报告](SECURITY.md)。

Issues and pull requests are welcome in Chinese or English. Include macOS, chip, app version, steps, expected and actual results. Use synthetic content in screenshots. [Report security issues privately](SECURITY.md).

## 验证 · Verification

Use macOS with Xcode 26 or later. Open `PinKit.xcodeproj` and select the PinKit scheme. No package installation is necessary.

| Command | Scope |
| --- | --- |
| `scripts/test.sh core` | Continuous integration tests for selection, rendering, automatic scrolling, stitching, clipboard policy, history, permission logic, colors and JSON |
| `scripts/test.sh` | Full suite including global shortcuts, real windows, synthetic screenshots and Vision |
| `Checks/run-workload.sh` | Optimized 4K TIFF and JSON runs. Compare main-actor time until the next turn and end-to-end elapsed time separately |
| `Checks/run-workload.sh history` | Verify eight new 4K images and 24 recopy operations, including persisted bytes, order and favorites |
| `Checks/run-workload.sh navigation` | Verify search results and 4K previews. Report input handling and result latency separately, with first and repeat preview reads in milliseconds |
| `Checks/run-workload.sh reads` | Measure long-text tail previews, full searches and cancellation in separate processes with synthetic temporary SQLite libraries |
| `Checks/run-workload.sh writes` | Verify complete bytes after recording a 20 MiB note twice. Measure new writes, deduplication and peak footprint separately from final readback |
| `Checks/run-workload.sh burst` | Submit ten 20 MiB text entries to the recording service at 65 ms intervals. Measure peak physical memory and drain time, then check order and bytes. This bypasses system polling |
| `Checks/run-workload.sh scale` | Check long-text queries, then measure first-page loads, short Chinese queries and query refinement in libraries of 1,000 and 10,000 items |
| `Checks/run-workload.sh soak` | Exercise a temporary 10,000-entry library for 600 seconds with synthetic 4K captures. Set `PINKIT_SOAK_SECONDS` and `PINKIT_SOAK_INTERVAL_MS` to vary duration and delay |
| `Checks/run-workload.sh scroll` | Stitch 48 frames with a changing sidebar and compare all 1440 × 19488 output pixels against the source strips |
| `Checks/run-workload.sh stress` | 100 synthetic 4K entries, three pins and six OCR requests. Measure host footprint after 60 seconds and check for retained windows. Sample child processes separately for combined peaks |
| `Checks/run-probe.sh` | 4K PNG round trips and a second process writing to a dedicated test pasteboard |
| `xcrun swift-format lint --strict --recursive PinKit PinKitTests Checks` | Swift formatting |
| `scripts/package.sh --check` | Build in a temporary directory and verify architectures, signatures and entitlements. No DMG is created. |

全量测试需要保持桌面解锁，并会短暂打开测试窗口和注册全局快捷键。先保存草稿、关闭拾屏，测试时避免移动鼠标。检查跳过的用例，不能把跳过算作通过。界面改动请检查浅色、深色、降低透明度和增加对比度。

Save drafts and quit PinKit before the full suite. Keep the Mac unlocked and the pointer still. Tests briefly show windows and register shortcuts. Review skips separately. For visual changes, check light, dark, Reduce Transparency and Increase Contrast.

For standalone build 19 the main app uses Hardened Runtime without App Sandbox. PinKitOCR has its own sandbox with only the App Sandbox entitlement and an embedded Info.plist. Test both the helper on its own and the parent-to-helper pipe. Do not add the Inherit entitlement to this build. The build script signs the helper explicitly so Xcode does not inject test-only entitlements. Release packaging signs the helper before the enclosing app and checks both architectures and entitlements for each executable.

The core suite runs on macOS 15 with Xcode 26.3 and on macOS 26. The macOS 15 runner also checks that the app launches. Release runs build the universal DMG on macOS 26. A separate macOS 15 runner verifies the checksum, the signing identities of the app and OCR helper, and the icons, then launches the packaged app. Publishing requires all three jobs to pass. See the [compatibility matrix](docs/compatibility.md#english) for the scope of testing.

The macOS 26.2 SDK in Xcode 26.3 uses `PinKit/AppIcon.icns` because its asset compiler crashes on the Icon Composer source on macOS 15. Other SDKs compile `PinKit/AppIcon.icon` and generate both icon formats. When changing the icon, refresh the checked-in file from `Contents/Resources/AppIcon.icns` of a fresh build with the newer SDK.

For the full suite on an isolated desktop, choose **Actions → Full macOS tests → Run workflow**. Select **history** for just the history and settings checks. This run keeps only the synthetic History and Privacy window images for one day.

For an isolated toolbar check, use **Actions → Scrolling capture UI → Run workflow**. The tests click controls on synthetic windows. Only the toolbar PNGs are retained for one day. This workflow has no installer or release step.

## 发布 · Releases

`main`、拉取请求和未指定标签的手动运行只做构建与验证，不生成或上传安装包。只有匹配应用版本的发布标签和该标签的发布重试可以生成 DMG。主程序和识字程序都必须通过固定证书校验。通过后自动发布并标为 Latest。不要提交密钥、历史数据库、个人截图、构建目录或安装包。

For a local signed DMG, set `PINKIT_SIGNING_IDENTITY` to the SHA-1 fingerprint of an existing code-signing certificate in the login keychain, then run `scripts/package.sh vX.Y.Z`. Use `PINKIT_KEYCHAIN` for a different keychain path. Only the dedicated GitHub signing identity may be used for project releases. For local checks, use `scripts/package.sh --check`.

For automated releases, keep one dedicated signing identity across versions. Configure the encrypted repository secrets `PINKIT_RELEASE_P12` (base64-encoded, password-protected PKCS#12) and `PINKIT_RELEASE_PASSWORD`, and the repository variable `PINKIT_SIGNING_IDENTITY` (certificate SHA-1 fingerprint). Protect tag creation and review workflow changes before release. Signing runs on a version tag push or an explicit retry from main. The hosted runner imports the identity into a temporary keychain and deletes it on exit. Self-signing provides continuity but does not confer Apple trust or notarization.

1. Update both build configurations in the Xcode project. Increment the build number and set the marketing version to `X.Y.Z`.
2. Run the full suite and `scripts/package.sh --check`. Check the main branch workflow before tagging the tested commit.
3. Push a tag named `vX.Y.Z` with a matching `## X.Y.Z` entry in the changelog. Only the release job has write access. It publishes the signed build and SHA-256 file with the bilingual release notes and marks the release as Latest.
4. Verify both downloads and the Latest release. Never replace an existing published version. Ship corrections under a new version.

## 界面翻译 · Localization

中文界面文字也是翻译键。添加文案时使用 `tr("中文")`，在 [Localizable.strings](PinKit/en.lproj/Localizable.strings) 补上英文，保持格式占位符的数量、类型和顺序。只翻译界面，不要把用户复制的内容、标注或草稿当成翻译键。检查已打开的窗口能否在切换后立即刷新，并验证焦点、选区和复制内容。

Use the Chinese UI string as the key for `tr()`. Add the English translation in [Localizable.strings](PinKit/en.lproj/Localizable.strings). Preserve the order and type of format placeholders. Never look up clipboard contents, annotations or drafts as translation keys. Switch languages with windows open and check focus, selection and clipboard contents.

## 文档维护 · Documentation

更改功能、快捷键、系统要求或权限时，同步更新[中文说明](README.md)、[英文说明](README.en.md)和[未发布记录](CHANGELOG.md)。界面变化后用测试窗口的模拟数据更新截图。发布时核对下载页和两种语言的说明，发布成功后再把未发布记录改为对应版本链接。

Update both READMEs and the unreleased changelog together for changes to features, shortcuts, requirements or permissions. Refresh screenshots with synthetic test data. The language switch test exports `LanguageChinese` and `LanguageEnglish` attachments in the Xcode test report. Review them for private content before updating the images in `docs/`. Link the changelog entry to the release only after verifying the published download.

Run `python3 Checks/check_docs.py` on macOS to verify local links, bilingual download and support links, and translation placeholders.

Push and pull request builds use `macos-26-intel` and `macos-15-intel`. Under **Actions → Build and release → Run workflow**, you can select Apple silicon or Intel independently for the build and compatibility jobs. Both build runners support universal releases. Leave the tag field blank for checks without a download. To recover a failed release after fixing only the workflow, keychain setup or this guide, run from main and enter the original unpublished tag. The workflow verifies the tagged source is unchanged and never moves the tag or replaces published assets.
