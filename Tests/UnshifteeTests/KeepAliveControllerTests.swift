import Foundation
import XCTest
@testable import Unshiftee

final class KeepAliveControllerTests: XCTestCase {
  private var directory: URL!
  private var controller: KeepAliveController!
  private var pause: URL { directory.appendingPathComponent("pause") }

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data().write(to: directory.appendingPathComponent("shiftee-keepalive.sh"))
    controller = KeepAliveController(directory: directory, authorize: runShell)
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: directory)
  }

  private func runShell(_ command: String) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    let output = Pipe()
    process.standardOutput = output
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw KeepAliveController.OperationError.unexpectedResult }
    return String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
  }

  func testPauseAndRestoreOnlyOurFile() throws {
    XCTAssertEqual(controller.state(), .active)
    XCTAssertEqual(try controller.pauseIfNeeded(), .pausedByUnshiftee)
    XCTAssertEqual(try String(contentsOf: pause, encoding: .utf8), KeepAliveController.marker)
    XCTAssertEqual(try controller.pauseIfNeeded(), .pausedByUnshiftee)
    try controller.restore()
    XCTAssertEqual(controller.state(), .active)
  }

  func testExistingPauseIsPreserved() throws {
    try Data().write(to: pause)
    XCTAssertEqual(try controller.pauseIfNeeded(), .pausedExternally)
    XCTAssertThrowsError(try controller.restore())
    XCTAssertTrue(FileManager.default.fileExists(atPath: pause.path))
  }

  func testChangedPauseIsNotRemoved() throws {
    _ = try controller.pauseIfNeeded()
    try Data("administrator".utf8).write(to: pause)
    XCTAssertThrowsError(try controller.restore())
    XCTAssertEqual(try String(contentsOf: pause, encoding: .utf8), "administrator")
  }

  func testPauseCreatedDuringAuthorizationIsPreserved() throws {
    let racingController = KeepAliveController(directory: directory) { [self] command in
      try Data("external".utf8).write(to: pause)
      return try runShell(command)
    }
    XCTAssertEqual(try racingController.pauseIfNeeded(), .pausedExternally)
    XCTAssertEqual(try String(contentsOf: pause, encoding: .utf8), "external")
  }

  func testChangedDuringRestoreIsNotRemoved() throws {
    _ = try controller.pauseIfNeeded()
    let racingController = KeepAliveController(directory: directory) { [self] command in
      try Data("external".utf8).write(to: pause)
      return try runShell(command)
    }
    XCTAssertThrowsError(try racingController.restore())
    XCTAssertEqual(try String(contentsOf: pause, encoding: .utf8), "external")
  }

  func testDanglingSymbolicLinkDoesNotCountAsPaused() throws {
    try FileManager.default.createSymbolicLink(atPath: pause.path, withDestinationPath: "missing")
    XCTAssertEqual(controller.state(), .invalidPause)
    XCTAssertThrowsError(try controller.pauseIfNeeded())
  }

  func testMissingScriptLeavesManagementUnavailable() throws {
    try FileManager.default.removeItem(at: directory.appendingPathComponent("shiftee-keepalive.sh"))
    XCTAssertEqual(try controller.pauseIfNeeded(), .unavailable)
    XCTAssertFalse(FileManager.default.fileExists(atPath: pause.path))
  }

  func testRestoreOwnedPauseAfterScriptIsRemoved() throws {
    _ = try controller.pauseIfNeeded()
    try FileManager.default.removeItem(at: directory.appendingPathComponent("shiftee-keepalive.sh"))
    XCTAssertEqual(controller.state(), .pausedByUnshiftee)
    try controller.restore()
    XCTAssertEqual(controller.state(), .unavailable)
  }

  func testAuthorizationFailureDoesNotCreatePause() throws {
    let failingController = KeepAliveController(directory: directory) { _ in
      throw KeepAliveController.OperationError.authorization("Cancelled")
    }
    XCTAssertThrowsError(try failingController.pauseIfNeeded())
    XCTAssertEqual(controller.state(), .active)
  }

  func testAuthorizationFailureDuringRestorePreservesPause() throws {
    _ = try controller.pauseIfNeeded()
    let failingController = KeepAliveController(directory: directory) { _ in
      throw KeepAliveController.OperationError.authorization("Unavailable")
    }
    XCTAssertThrowsError(try failingController.restore())
    XCTAssertEqual(controller.state(), .pausedByUnshiftee)
  }
}
