import SwiftUI

struct ScrollJoin {
  let frame: CGImage
  let seam: CGImage
  let fixed: Int
  let canReverse: Bool
  var upward: Bool
  var overlap: Int

  init(frame: CGImage, seam: CGImage, fixed: Int, direction: Int) {
    self.frame = frame
    self.seam = seam
    self.fixed = fixed
    canReverse = direction == 0
    upward = direction < 0
    let step = canReverse ? frame.height / 3 : seam.height
    overlap = max(fixed, frame.height - max(1, step))
  }

  var range: ClosedRange<Int> { fixed...(frame.height - 1) }
  var delta: Int { (frame.height - overlap) * (upward ? -1 : 1) }
  var cut: Int { upward ? frame.height - overlap + fixed : overlap - fixed }
}

final class ScrollSeamView: NSView {
  override var isFlipped: Bool { true }
  var join: ScrollJoin? {
    didSet { needsDisplay = true }
  }
  override func draw(_ dirtyRect: NSRect) {
    guard let c = NSGraphicsContext.current?.cgContext else { return }
    c.clear(bounds)
    guard let join else { return }
    let scale = bounds.height / CGFloat(join.frame.height)
    let cut = CGFloat(join.cut) * scale
    let seamHeight = CGFloat(join.seam.height) * scale
    let seamY = join.upward ? cut : cut - seamHeight
    Renderer.drawImage(join.frame, in: bounds, on: c)
    let removed = CGRect(
      x: 0, y: join.upward ? cut : 0, width: bounds.width,
      height: join.upward ? bounds.height - cut : cut)
    c.setFillColor(NSColor.black.withAlphaComponent(0.58).cgColor)
    c.fill(removed)
    c.saveGState()
    c.clip(to: removed)
    Renderer.drawImage(
      join.seam,
      in: CGRect(x: 0, y: seamY, width: bounds.width, height: seamHeight), on: c)
    c.restoreGState()
    c.setStrokeColor(NSColor.controlAccentColor.cgColor)
    c.setLineWidth(2)
    c.setLineDash(phase: 0, lengths: [6, 4])
    c.move(to: CGPoint(x: 0, y: cut))
    c.addLine(to: CGPoint(x: bounds.width, y: cut))
    c.strokePath()
  }
}

struct ScrollJoinControls: View {
  @Binding var join: ScrollJoin
  let cancel: () -> Void
  let apply: (ScrollJoin) -> Void
  var body: some View {
    HStack(spacing: 8) {
      Button {
        join.upward.toggle()
      } label: {
        Image(systemName: join.upward ? "arrow.up" : "arrow.down")
      }
      .disabled(!join.canReverse)
      .accessibilityLabel(join.upward ? tr("向上补帧") : tr("向下补帧"))
      .help(tr("首次补帧可切换方向"))
      VStack(alignment: .leading, spacing: 1) {
        Text(tr("重叠 %d 像素", join.overlap)).font(.callout.monospacedDigit())
        Slider(
          value: Binding(
            get: { Double(join.overlap) },
            set: { join.overlap = Int($0.rounded()) }),
          in: Double(join.range.lowerBound)...Double(join.range.upperBound)
        )
        .accessibilityLabel(tr("调整重叠高度"))
      }
      Stepper("", value: $join.overlap, in: join.range).labelsHidden()
        .accessibilityLabel(tr("逐像素微调"))
      Button(tr("返回"), action: cancel)
      Button(tr("接上")) { apply(join) }.primaryAction()
    }
  }
}
