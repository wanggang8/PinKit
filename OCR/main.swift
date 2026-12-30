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
    let observations = request.results ?? []
    let output: Data
    if CommandLine.arguments.dropFirst().elementsEqual(["--regions"]) {
      struct Region: Encodable {
        let text: String
        let rect: CGRect
      }
      let regions = observations.compactMap { item -> Region? in
        guard let text = item.topCandidates(1).first?.string, !text.isEmpty else { return nil }
        let box = item.boundingBox
        return Region(
          text: text,
          rect: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height))
      }
      output = try JSONEncoder().encode(regions)
    } else {
      let lines = observations.compactMap { $0.topCandidates(1).first?.string }
      output = Data(lines.joined(separator: "\n").utf8)
    }
    try FileHandle.standardOutput.write(contentsOf: output)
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
