import AppKit

enum LaunchFailure: Error {
  case unexpectedApplication
  case exited(Int32)
  case timeout
}

func checkLaunch(_ bundle: URL) throws {
  let child = Process()
  child.executableURL = bundle.appending(path: "Contents/MacOS/PinKit")
  try child.run()
  defer {
    if child.isRunning { child.terminate() }
    child.waitUntilExit()
  }

  let deadline = ContinuousClock.now + .seconds(30)
  while ContinuousClock.now < deadline {
    guard child.isRunning else { throw LaunchFailure.exited(child.terminationStatus) }
    if let app = NSRunningApplication(processIdentifier: child.processIdentifier),
      app.isFinishedLaunching
    {
      guard app.bundleIdentifier == "io.github.wanggang8.PinKit",
        app.activationPolicy == .accessory
      else { throw LaunchFailure.unexpectedApplication }
      print("PinKit finished launching as a menu bar app")
      return
    }
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
  }
  throw LaunchFailure.timeout
}

try checkLaunch(URL(filePath: CommandLine.arguments[1]))
