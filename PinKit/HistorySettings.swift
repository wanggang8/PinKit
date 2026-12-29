import SwiftUI
import UniformTypeIdentifiers

struct HistorySettings: View {
  @ObservedObject private var language = LanguageSettings.shared
  @ObservedObject var history: HistoryService
  let close: () -> Void
  @State private var options = false
  @State private var cleanup = false
  @State private var retention = false

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          VStack(alignment: .leading, spacing: 7) {
            HStack {
              Text(tr("记录范围")).fontWeight(.semibold)
              Spacer()
              if history.policy.enabled || history.policy.paused {
                Button(history.policy.paused ? tr("恢复记录") : tr("暂停记录")) {
                  history.policy.paused.toggle()
                }.buttonStyle(.link)
              }
            }
            GroupBox {
              VStack(spacing: 0) {
                SettingsRow("viewfinder", tr("截图"), tr("复制、保存或贴出的截图")) {
                  settingSwitch(tr("记录截图"), $history.policy.captures)
                }
                Divider().padding(.leading, 32)
                SettingsRow("doc.on.clipboard", tr("拾屏内复制的内容"), tr("文字、识字结果和普通图片")) {
                  settingSwitch(tr("记录拾屏内复制的内容"), $history.policy.copies)
                }
                Divider().padding(.leading, 32)
                SettingsRow(
                  "square.stack", tr("其他应用的剪贴板"), history.policy.copies ? nil : tr("先开启拾屏内复制记录")
                ) {
                  if history.policy.copies && history.policy.external {
                    Button(tr("选项…")) { options = true }.controlSize(.small)
                      .accessibilityLabel(tr("剪贴板选项"))
                  }
                  settingSwitch(tr("记录其他应用的剪贴板"), $history.policy.external)
                    .disabled(!history.policy.copies)
                }
                if history.restricted {
                  HStack {
                    Text(tr("请在系统设置中允许粘贴，再重新检查。")).foregroundStyle(Color.issueText)
                    Spacer()
                    Button(tr("重新检查")) { history.configureObservation() }.controlSize(.small)
                  }.font(.callout).padding(.leading, 32).padding(.bottom, 8)
                }
              }.padding(.horizontal, 6)
            }
            HStack {
              Text(history.policy.paused ? tr("记录已暂停，已有内容仍可使用。") : history.limits.label)
                .font(.callout).foregroundStyle(Color.supportingText).fixedSize(
                  horizontal: false, vertical: true)
              Spacer()
              Button(tr("保留规则…")) { retention = true }.controlSize(.small)
            }
            if history.policy.captures {
              SettingsRow("text.viewfinder", tr("搜索截图文字"), tr("仅在本机识别新截图。跳过带马赛克或遮挡的截图，关闭后保留已有索引。"))
              {
                settingSwitch(
                  tr("搜索截图文字"),
                  Binding(
                    get: { history.policy.screenshotSearch == true },
                    set: { history.policy.screenshotSearch = $0 }))
              }
            }
          }
          PermissionSettings(paste: history.smartPaste)
          if let issue = history.issue { Text(issue).foregroundStyle(Color.issueText) }
        }.padding(.horizontal, 20).padding(.vertical, 14)
      }
      Divider()
      HStack {
        Button(tr("清理历史…")) { cleanup = true }
        Spacer()
        Button(tr("完成"), action: close).keyboardShortcut(.defaultAction).primaryAction()
      }.padding(.horizontal, 20).padding(.vertical, 14)
    }
    .sheet(isPresented: $options) { ClipboardOptions(history: history) }
    .sheet(isPresented: $retention) { RetentionSheet(history: history, limits: history.limits) }
    .sheet(isPresented: $cleanup) { ClearHistorySheet(history: history) }
  }
}

private struct SettingsRow<Actions: View>: View {
  let icon: String
  let title: String
  let detail: String?
  let actions: Actions

  init(
    _ icon: String, _ title: String, _ detail: String? = nil, @ViewBuilder actions: () -> Actions
  ) {
    self.icon = icon
    self.title = title
    self.detail = detail
    self.actions = actions()
  }

  var body: some View {
    HStack(spacing: 10) {
      Image(systemName: icon).foregroundStyle(.secondary).font(.system(size: 15)).frame(width: 22)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(title)
        if let detail { Text(detail).font(.callout).foregroundStyle(Color.supportingText) }
      }.fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 2)
      actions
    }.frame(minHeight: 30).padding(.vertical, 9)
  }
}

private func settingSwitch(_ label: String, _ value: Binding<Bool>) -> some View {
  Toggle(label, isOn: value).labelsHidden().toggleStyle(.switch).controlSize(.small)
    .accessibilityLabel(label)
}

private struct PermissionSettings: View {
  @ObservedObject var paste: SmartPaste
  @ObservedObject private var language = LanguageSettings.shared
  @State private var trusted = false
  @State private var screen = false
  @State private var failed: PrivacyPane?

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      Text(tr("智能粘贴与权限")).fontWeight(.semibold)
      GroupBox {
        VStack(alignment: .leading, spacing: 0) {
          SettingsRow(
            "text.cursor", tr("智能粘贴"), paste.enabled && !trusted ? nil : tr("将历史文字填回原输入框。按住 ⌥ 仅复制。")
          ) {
            if paste.enabled { link(.appControl, allowed: trusted) }
            settingSwitch(tr("智能粘贴历史文字"), $paste.enabled)
          }
          if paste.enabled && trusted {
            HStack {
              Text(tr("网页兼容粘贴"))
              Text(verbatim: "⌘V").font(.callout).foregroundStyle(Color.supportingText)
              Spacer()
              settingSwitch(tr("网页兼容粘贴"), $paste.webPaste)
                .accessibilityHint(tr("核对输入框后，向原应用发送 ⌘V。"))
            }
            .padding(.leading, 32).padding(.bottom, 10)
            .help(tr("核对输入框后，向原应用发送 ⌘V。"))
          }
          if paste.enabled && !trusted {
            Text(PrivacyPane.granular ? tr("当前仅复制。请在系统设置中按应用授权。") : tr("需要辅助功能权限，当前仅复制。"))
              .font(.callout).foregroundStyle(Color.issueText).padding(.leading, 32).padding(
                .bottom, 8)
          }
          Divider().padding(.leading, 32)
          SettingsRow("display", tr("屏幕录制"), screen ? nil : tr("允许录屏后，退出并重新打开拾屏。")) {
            if screen {
              Label(tr("已允许"), systemImage: "checkmark.circle.fill")
                .labelStyle(.titleAndIcon).foregroundStyle(Color.supportingText).font(.callout)
            }
            link(.screen, allowed: screen)
          }
          if let failed {
            Text(tr("请在系统设置的隐私与安全中打开「%@」。", failed.name))
              .font(.callout).foregroundStyle(Color.issueText).padding(.leading, 32)
          }
        }.padding(.horizontal, 6)
      }
    }.fixedSize(horizontal: false, vertical: true)
      .onAppear { refresh() }
      .onChange(of: paste.enabled) { _, _ in refresh() }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in refresh() }
  }

  private func link(_ pane: PrivacyPane, allowed: Bool) -> some View {
    Button(allowed ? tr("管理…") : tr("去授权…")) { failed = pane.open() ? nil : pane }
      .controlSize(.small).help(pane.name).accessibilityLabel(pane.name)
  }

  private func refresh() {
    trusted = paste.enabled && paste.trusted()
    screen = CGPreflightScreenCaptureAccess()
  }
}

extension View {
  @MainActor fileprivate func clipboardControl(_ name: String, in history: HistoryService)
    -> some View
  {
    let control = accessibilityIdentifier(name)
    #if DEBUG
      return control.onGeometryChange(for: CGRect.self) {
        $0.frame(in: .named("clipboardOptions"))
      } action: {
        history.optionFrames[name] = $0
      }
    #else
      return control
    #endif
  }
}

private struct ClipboardOptions: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject var history: HistoryService
  @State private var selectionFailed = false

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(tr("剪贴板选项")).font(.headline)
      SettingsRow("doc.on.doc", tr("记录文件路径"), tr("只记录本机路径，不保存文件内容。移动或删除后可能无法复制。")) {
        settingSwitch(
          tr("记录文件路径"),
          Binding(get: { history.policy.files == true }, set: { history.policy.files = $0 })
        ).clipboardControl("files", in: history)
      }
      SettingsRow("bolt", tr("快速连续复制"), tr("更频繁地检查剪贴板，会增加耗电。")) {
        settingSwitch(
          tr("快速连续复制"),
          Binding(get: { history.policy.rapid == true }, set: { history.policy.rapid = $0 })
        ).clipboardControl("rapid", in: history)
      }
      HStack {
        Text(tr("排除应用")).fontWeight(.medium)
        Spacer()
        Button(tr("添加应用…"), action: chooseApplication)
      }
      let ids = history.policy.exclusions.sorted()
      if ids.isEmpty {
        Text(tr("尚未排除任何应用")).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 76)
          .background(
            Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
      } else {
        List(ids, id: \.self) { id in
          HStack {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
              Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(
                width: 20, height: 20)
              Text(FileManager.default.displayName(atPath: url.path)).lineLimit(1).help(id)
            } else {
              Text(id).lineLimit(1).truncationMode(.middle).help(id)
            }
            Spacer()
            Button {
              history.policy.excluded = ids.filter { $0 != id }.joined(separator: ", ")
            } label: {
              Image(systemName: "minus.circle")
            }.buttonStyle(.plain).accessibilityLabel(tr("移除排除项 %@", id)).clipboardControl(
              "remove-" + id, in: history)
          }.padding(.vertical, 3)
        }.frame(height: 128)
      }
      if selectionFailed { Text(tr("未能读取应用标识符。")).foregroundStyle(Color.issueText) }
      Text(tr("设置排除后会跳过未知来源。未标记的密码等敏感内容可能被记录。"))
        .font(.callout).foregroundStyle(Color.supportingText).fixedSize(
          horizontal: false, vertical: true)
      HStack {
        Spacer()
        Button(tr("完成")) { dismiss() }.keyboardShortcut(.defaultAction).primaryAction()
      }
    }.padding(20).frame(width: 410).coordinateSpace(name: "clipboardOptions")
  }

  private func chooseApplication() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.applicationBundle]
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = true
    guard panel.runModal() == .OK else { return }
    let identifiers = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }.filter {
      !$0.isEmpty
    }
    selectionFailed = identifiers.count != panel.urls.count
    var ids = history.policy.exclusions
    ids.formUnion(identifiers.map { $0.lowercased() })
    if ids != history.policy.exclusions {
      history.policy.excluded = ids.sorted().joined(separator: ", ")
    }
  }
}

private struct ClearHistorySheet: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject var history: HistoryService
  @State private var includeFavorites = false
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(tr("清理历史")).font(.headline)
      Text(tr("默认保留收藏。清理后无法撤销，不影响剪贴板、已保存文件和贴图。"))
        .foregroundStyle(Color.supportingText).fixedSize(horizontal: false, vertical: true)
      Toggle(tr("同时删除收藏"), isOn: $includeFavorites)
      HStack {
        Spacer()
        Button(tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
        Button(includeFavorites ? tr("清空全部历史") : tr("清除未收藏"), role: .destructive) {
          let keep = !includeFavorites
          dismiss()
          Task { await history.clear(keepingStars: keep) }
        }
      }
    }.padding(20).frame(width: 380)
  }
}

extension HistoryLimits {
  var label: String {
    let period = days == 0 ? tr("不限天数") : tr("%d 天", days)
    return tr("本机保存 · %d 条 · %d MiB · %@", count, mebibytes, period)
  }
}

private struct RetentionSheet: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject var history: HistoryService
  @State var limits: HistoryLimits
  @State private var applying = false
  @State private var confirm = false
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(tr("历史保留规则")).font(.headline)
      Form {
        Picker(tr("最多保留"), selection: $limits.count) {
          ForEach(HistoryLimits.counts, id: \.self) { Text(tr("%d 条", $0)).tag($0) }
        }
        Picker(tr("原始内容上限"), selection: $limits.mebibytes) {
          ForEach(HistoryLimits.sizes, id: \.self) { size in
            Text(verbatim: size >= 1024 ? "\(size/1024) GiB" : "\(size) MiB").tag(size)
          }
        }
        Picker(tr("保留时间"), selection: $limits.days) {
          ForEach(HistoryLimits.periods, id: \.self) { day in
            Text(day == 0 ? tr("不限天数") : tr("%d 天", day)).tag(day)
          }
        }
      }
      Text(tr("按最近复制时间清理。收藏计入上限并始终保留，索引和缩略图另占空间。"))
        .fixedSize(horizontal: false, vertical: true).foregroundStyle(Color.supportingText)
      if let error { Text(error).foregroundStyle(Color.issueText) }
      HStack {
        Spacer()
        Button(tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
        Button(tr("应用")) {
          let old = history.limits
          if limits.count < old.count || limits.bytes < old.bytes
            || (limits.days != 0 && (old.days == 0 || limits.days < old.days))
          {
            confirm = true
          } else {
            apply()
          }
        }.keyboardShortcut(.defaultAction).disabled(limits == history.limits)
      }
    }.disabled(applying).interactiveDismissDisabled(applying)
      .padding(20).frame(width: 400)
      .alert(tr("应用后将清理超出限制的未收藏记录，无法撤销。"), isPresented: $confirm) {
        Button(tr("取消"), role: .cancel) {}
        Button(tr("应用并清理"), role: .destructive) { apply() }
      }
  }
  private func apply() {
    applying = true
    Task {
      defer { applying = false }
      do {
        try await history.setLimits(limits)
        dismiss()
      } catch { self.error = error.localizedDescription }
    }
  }
}
