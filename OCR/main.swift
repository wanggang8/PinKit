import Foundation
import Vision

// One selection per process. Vision's model caches disappear when the request ends.
DispatchQueue.global(qos: .userInitiated).async {
  do {
    guard let png = try FileHandle.standardInput.readToEnd(), !png.isEmpty else { exit(1) }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    let supported = try request.supportedRecognitionLanguages()
    let languages = ["zh-Hans", "en-US"].filter { supported.contains($0) }
    if !languages.isEmpty { request.recognitionLanguages = languages }
    try VNImageRequestHandler(data: png, options: [:]).perform([request])
    let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    try FileHandle.standardOutput.write(contentsOf: Data(lines.joined(separator: "\n").utf8))
  } catch {
    FileHandle.standardError.write(
      Data(
        "Text recognition failed (\((error as NSError).domain), \( (error as NSError).code))\n".utf8
      ))
    exit(1)
  }
  exit(0)
}
dispatchMain()
