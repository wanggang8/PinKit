import AppKit

/// A session-only draft is cropped independently of the screen buffer.
struct CaptureDraft {
  let image: CGImage
  let editor: Editor
  let canRecord: Bool
  let scrollOffset: CGFloat

  init(frame: FrozenDisplay, editor: Editor, scrollOffset: CGFloat) throws {
    guard let rect = editor.selection?.rect,
      CGRect(x: 0, y: 0, width: frame.image.width, height: frame.image.height).contains(rect)
    else { throw CaptureError.render }
    if rect.size == CGSize(width: frame.image.width, height: frame.image.height) {
      image = frame.image
    } else {
      // CGImage.cropping alone can keep the whole original alive.
      guard let crop = frame.image.cropping(to: rect),
        let bitmap = Renderer.bitmap(width: crop.width, height: crop.height)
      else {
        throw CaptureError.render
      }
      bitmap.draw(crop, in: CGRect(origin: .zero, size: rect.size))
      guard let copy = bitmap.makeImage() else { throw CaptureError.render }
      image = copy
    }
    self.editor = editor.rebased(to: rect)
    canRecord = frame.canRecord
    self.scrollOffset = scrollOffset
  }
}

@MainActor
enum ReturnFocus {
  static var source: NSRunningApplication? {
    guard let app = NSWorkspace.shared.frontmostApplication, app != .current else { return nil }
    return app
  }

  static func restore(_ app: NSRunningApplication?) {
    guard let app, !app.isTerminated, app != .current, NSApp.isActive else { return }
    app.activate()
  }
}
