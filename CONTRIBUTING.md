# 参与开发 · Contributing

欢迎用中文或英文提交问题和改动。请注明 macOS、芯片、拾屏版本、复现步骤、预期和实际结果。截图请用模拟内容。安全问题请走[私密报告](SECURITY.md)。

Issues and pull requests are welcome in Chinese or English. Include macOS, chip, app version, steps, expected and actual results. Use synthetic content in screenshots. [Report security issues privately](SECURITY.md).

## 验证 · Verification

Use macOS with Xcode 26 or later. Open `PinKit.xcodeproj` and select the PinKit scheme. No package installation is necessary.

| Command | Scope |
| --- | --- |
| `scripts/test.sh core` | Continuous integration tests for selection, rendering, clipboard policy, history, permission logic, colors and JSON |
| `scripts/test.sh` | Full suite including global shortcuts, real windows, synthetic screenshots and Vision |
| `Checks/run-probe.sh` | 4K PNG round trips and a second process writing to a dedicated test pasteboard |
| `xcrun swift-format lint --strict --recursive PinKit PinKitTests Checks` | Swift formatting |
| `scripts/package.sh` | Build the Release app, verify both architectures, ad hoc signing and entitlements, then mount, copy and check the DMG |

全量测试需要保持桌面解锁，并会短暂打开测试窗口和注册全局快捷键。先保存草稿、关闭拾屏，测试时避免移动鼠标。检查跳过的用例，不能把跳过算作通过。界面改动请检查浅色、深色、降低透明度和增加对比度。

Save drafts and quit PinKit before the full suite. Keep the Mac unlocked and the pointer still. Tests briefly show windows and register shortcuts. Review skips separately. For visual changes, check light, dark, Reduce Transparency and Increase Contrast.

## 发布 · Releases

`main`、拉取请求和手动运行都会测试并打包。只有推送与应用版本匹配的版本标签才会自动创建公开预览版。签名使用 ad hoc，不导入个人证书。不要提交密钥、历史数据库、个人截图、构建目录或安装包。

1. Update both build configurations in the Xcode project. Increment the build number and set the marketing version to `X.Y.Z`.
2. Run the full suite and verify the DMG locally. Check the main branch workflow before tagging the tested commit.
3. Push a tag named `vX.Y.Z`. The workflow checks the tag against the built app version. Only the release job has write access. It verifies the checksum and publishes a GitHub pre-release with the DMG and its SHA-256 file.
4. Verify both downloaded assets and the marked pre-release. Never replace an existing published version. Ship corrections under a new version.
