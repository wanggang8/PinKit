import AppKit

// Read-only diagnostics for a particular signed build. No permission requests or image capture.
if CommandLine.arguments.dropFirst().elementsEqual(["--check-permissions"]) {
  print("screen=\(CGPreflightScreenCaptureAccess()) appControl=\(AXIsProcessTrusted())")
  exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
