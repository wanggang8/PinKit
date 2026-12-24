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
