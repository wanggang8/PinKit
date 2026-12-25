import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

actor TextRecognizer {
  func recognize(_ image: CGImage, rect: CGRect) async throws -> String {
    try Task.checkCancellation()
    guard let crop = image.cropping(to: rect) else { throw CaptureError.render }
    let png = try autoreleasepool { try Renderer.encodePNG(crop) }
    return try await recognize(png: png)
  }

  func recognize(_ clip: Clip) async throws -> String {
    try Task.checkCancellation()
    guard clip.kind != .text else { throw CaptureError.render }
    let source = try Clip.source(clip.data).image
    guard CGImageSourceGetType(source) == UTType.png.identifier as CFString,
      CGImageSourceGetCount(source) == 1
    else {
      let image = try clip.image()
      return try await recognize(
        image, rect: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
    return try await recognize(png: clip.data)
  }

  private func recognize(png: Data) async throws -> String {
    guard let tool = Bundle.main.url(forAuxiliaryExecutable: "PinKitOCR") else {
      throw UtilityError.recognitionFailed
    }
    try Task.checkCancellation()
    let process = Process()
    process.executableURL = tool
    let input = Pipe()
    let output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    let writer = input.fileHandleForWriting
    // Cancelling the child while a large selection is in transit must not signal the app.
    guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
      throw UtilityError.recognitionFailed
    }
    try process.run()
    return try await withTaskCancellationHandler(
      operation: {
        let bytes: Data?
        do {
          try writer.write(contentsOf: png)
          try writer.close()
          bytes = try output.fileHandleForReading.readToEnd()
        } catch {
          try? writer.close()
          if process.isRunning { process.terminate() }
          process.waitUntilExit()
          try Task.checkCancellation()
          throw error
        }
        process.waitUntilExit()
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else {
          NSLog("OCR process exited with status %d", process.terminationStatus)
          throw UtilityError.recognitionFailed
        }
        guard let bytes, let text = String(data: bytes, encoding: .utf8), !text.isEmpty else {
          throw UtilityError.noText
        }
        return text
      },
      onCancel: {
        if process.isRunning { process.terminate() }
      }, isolation: self)
  }
}
