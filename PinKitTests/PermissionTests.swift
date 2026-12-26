import XCTest

@testable import PinKit

final class PermissionTests: XCTestCase {
  @MainActor func testGrantedDoesNotRequestAgain() throws {
    try ScreenCapture().authorize(
      preflight: { true },
      request: {
        XCTFail("unexpected permission prompt")
        return false
      })
  }

  @MainActor func testDeniedStopsAfterOneRequest() {
    var requests = 0
    XCTAssertThrowsError(
      try ScreenCapture().authorize(
        preflight: { false },
        request: {
          requests += 1
          return false
        })
    ) { XCTAssertEqual($0 as? CaptureError, .permission) }
    XCTAssertEqual(requests, 1)
  }
}

extension PermissionTests {
  @MainActor func testRepeatedRequestsOnlyPreflightUntilPermissionChanges() throws {
    let access = ScreenCapture()
    var requests = 0
    var checks = 0
    for authorized in [false, false, false, true, false, false] {
      do {
        try access.authorize(
          preflight: {
            checks += 1
            return authorized
          },
          request: {
            requests += 1
            return false
          })
        XCTAssertTrue(authorized)
      } catch {
        XCTAssertFalse(authorized)
        XCTAssertEqual(error as? CaptureError, .permission)
      }
    }
    XCTAssertEqual(checks, 6)
    XCTAssertEqual(requests, 2)
  }

  @MainActor func testImmediateGrantPermitsCapture() throws {
    let access = ScreenCapture()
    try access.authorize(preflight: { false }, request: { true })
    XCTAssertThrowsError(try access.authorize(preflight: { false }, request: { false }))
  }
}

extension PermissionTests {
  func testScreenAndAppControlHaveSeparateSettingsDestinations() {
    let security = "x-apple.systempreferences:com.apple.preference.security?"
    XCTAssertEqual(PrivacyPane.screen.url.absoluteString, security + "Privacy_ScreenCapture")
    XCTAssertEqual(PrivacyPane.appControl.url.absoluteString, security + "Privacy_Accessibility")
    if #available(macOS 27.3, *) {
      XCTAssertEqual(PrivacyPane.appControl.name, tr("系统与App保护覆盖"))
      XCTAssertEqual(PrivacyPane.screen.name, tr("录屏与系统录音"))
    } else {
      XCTAssertEqual(PrivacyPane.appControl.name, tr("辅助功能"))
    }
  }
}
