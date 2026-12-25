import ServiceManagement
import XCTest

@testable import PinKit

@MainActor final class LoginItemTests: XCTestCase {
  func testLoginRequiresAnExplicitChoiceAndTracksSystemChanges() {
    var status = SMAppService.Status.notRegistered
    var writes: [Bool] = []
    var login = LoginItem()
    login.read = { status }
    login.change = { enabled in
      writes.append(enabled)
      status = enabled ? .enabled : .notRegistered
    }
    login.refresh()
    XCTAssertEqual(login.status, .notRegistered)
    XCTAssertTrue(writes.isEmpty)
    login.setEnabled(true)
    XCTAssertEqual(login.status, .enabled)
    login.setEnabled(true)
    status = .requiresApproval
    login.refresh()
    XCTAssertEqual(login.status, .requiresApproval)
    login.setEnabled(true)
    XCTAssertEqual(writes, [true])
    status = .enabled
    login.refresh()
    XCTAssertEqual(login.status, .enabled)
    login.setEnabled(false)
    XCTAssertEqual(writes, [true, false])
    XCTAssertEqual(login.status, .notRegistered)
  }

  func testFailureDoesNotReportSuccessfulRegistration() {
    var login = LoginItem()
    login.read = { .notRegistered }
    login.change = { _ in throw CocoaError(.fileWriteNoPermission) }
    login.setEnabled(true)
    XCTAssertEqual(login.status, .notRegistered)
    XCTAssertNotNil(login.failure)
    login.read = { .enabled }
    login.refresh()
    XCTAssertNil(login.failure)
    XCTAssertEqual(login.status, .enabled)
  }
}
