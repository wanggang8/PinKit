import AppKit
import SwiftUI

enum InteractionStyle {
  static let primary = NSColor(srgbRed: 8 / 255, green: 82 / 255, blue: 184 / 255, alpha: 1)
  static let pressed = NSColor(srgbRed: 0.03, green: 0.21, blue: 0.54, alpha: 1)
  static let selection = NSColor.systemBlue.withAlphaComponent(0.16)
  static let toolbarHeight: CGFloat = 34
  static let panelInset: CGFloat = 16
}

extension NSAppearance {
  var darkControls: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}

extension Color {
  static let issueText = Color(
    nsColor: NSColor(name: nil) { appearance in
      appearance.darkControls
        ? NSColor(srgbRed: 1, green: 0.65, blue: 0.62, alpha: 1)
        : NSColor(srgbRed: 0.62, green: 0.10, blue: 0.08, alpha: 1)
    })

  static let supportingText = Color(
    nsColor: NSColor(name: nil) { appearance in
      let white: CGFloat = appearance.darkControls ? 0.84 : 0.24
      return NSColor(srgbRed: white, green: white, blue: white, alpha: 1)
    })
}

// 玻璃只负责背景，避免系统同时给工具图标和标注色样着色。
final class ToolbarSurface: NSView {
  let controls: NSView
  private let radius: CGFloat
  private var effect: NSView?

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    adjustTint()
  }

  private func adjustTint() {
    guard #available(macOS 26, *), let glass = effect as? NSGlassEffectView else { return }
    glass.tintColor =
      effectiveAppearance.darkControls
      ? NSColor.black.withAlphaComponent(0.65) : NSColor.white.withAlphaComponent(0.35)
  }

  init(controls: NSView, radius: CGFloat) {
    self.controls = controls
    self.radius = radius
    super.init(frame: controls.bounds)
    wantsLayer = true
    layer?.cornerRadius = radius
    layer?.cornerCurve = .continuous
    controls.autoresizingMask = []
    controls.wantsLayer = true
    addSubview(controls)
    NSWorkspace.shared.notificationCenter.addObserver(
      self, selector: #selector(updateAppearance),
      name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    updateAppearance()
  }

  required init?(coder: NSCoder) { nil }

  override func resizeSubviews(withOldSize oldSize: NSSize) {
    super.resizeSubviews(withOldSize: oldSize)
    controls.frame = bounds
  }

  @objc private func updateAppearance() {
    let workspace = NSWorkspace.shared
    apply(
      reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
      increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast,
      reduceMotion: workspace.accessibilityDisplayShouldReduceMotion)
  }

  func apply(reduceTransparency: Bool, increaseContrast: Bool, reduceMotion: Bool) {
    if #available(macOS 26, *), !reduceTransparency && !increaseContrast {
      if effect == nil {
        appearance = nil
        layer?.backgroundColor = nil
        layer?.borderWidth = 0
        let glass = NSGlassEffectView(frame: bounds)
        glass.style = .regular
        glass.cornerRadius = radius
        glass.autoresizingMask = [.width, .height]
        addSubview(glass, positioned: .below, relativeTo: controls)
        effect = glass
        adjustTint()
      }
      #if compiler(>=6.4)
        if #available(macOS 27, *) {
          (effect as? NSGlassEffectView)?.effectIsInteractive = !reduceMotion
        }
      #endif
    } else {
      effect?.removeFromSuperview()
      effect = nil
      appearance = NSAppearance(named: .darkAqua)
      layer?.backgroundColor = NSColor(srgbRed: 0.078, green: 0.114, blue: 0.169, alpha: 1).cgColor
      layer?.borderColor = NSColor.white.cgColor
      layer?.borderWidth = increaseContrast ? 1 : 0
    }
    controls.frame = bounds
  }
}

private struct FloatingControls: ViewModifier {
  @Environment(\.colorScheme) private var scheme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.colorSchemeContrast) private var contrast
  let radius: CGFloat

  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    let opaque = reduceTransparency || contrast == .increased
    if #available(macOS 26, *) {
      content
        .background(Color(nsColor: .controlBackgroundColor).opacity(opaque ? 1 : 0), in: shape)
        .glassEffect(
          opaque
            ? .identity
            : .regular.tint(
              scheme == .dark ? Color.black.opacity(0.55) : Color.white.opacity(0.6)), in: shape
        )
        .overlay(
          shape.stroke(.primary.opacity(contrast == .increased ? 0.65 : 0)).allowsHitTesting(false))
    } else {
      content.background {
        if opaque {
          shape.fill(Color(nsColor: .controlBackgroundColor)).overlay(
            shape.stroke(.secondary).allowsHitTesting(false))
        } else {
          shape.fill(.regularMaterial)
        }
      }
    }
  }
}

private struct PrimaryActionStyle: ButtonStyle {
  @Environment(\.isEnabled) private var enabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .fontWeight(.medium)
      .foregroundStyle(Color.white)
      .padding(.horizontal, 12)
      .frame(minHeight: 25)
      .background(
        Color(
          nsColor: configuration.isPressed ? InteractionStyle.pressed : InteractionStyle.primary),
        in: Capsule()
      )
      .opacity(enabled ? 1 : 0.5)
      .contentShape(Capsule())
  }
}

extension View {
  func floatingControls(radius: CGFloat = 18) -> some View {
    modifier(FloatingControls(radius: radius))
  }

  func primaryAction() -> some View { buttonStyle(PrimaryActionStyle()) }
}
