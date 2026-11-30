import Foundation
import XCTest
@testable import Unshiftee

final class SudoRunnerTests: XCTestCase {
  private func makeExecutable(_ script: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data(("#!/bin/sh\n" + script).utf8).write(to: url)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    return url
  }

  func testPasswordUsesStandardInputInsteadOfArguments() throws {
    let executable = try makeExecutable("""
      [ "$#" = 5 ] && [ "$1" = -k ] && [ "$2" = -S ] && [ "$3" = -p ] && [ -z "$4" ] && [ "$5" = -v ] || exit 1
      IFS= read -r input
      [ "$input" = 'test password' ] || exit 1
      printf ok
      """)
    let result = try SudoRunner.run(arguments: ["-v"], password: Data("test password".utf8), executable: executable)
    XCTAssertEqual(result, "ok")
  }

  func testFailureAndTimeoutReturnWithoutHanging() throws {
    let failing = try makeExecutable("exit 1")
    XCTAssertThrowsError(try SudoRunner.run(arguments: ["-v"], password: Data("wrong".utf8), executable: failing))
    let hanging = try makeExecutable("exec /bin/sleep 30")
    XCTAssertThrowsError(try SudoRunner.run(arguments: ["-v"], password: Data("wrong".utf8), executable: hanging, timeout: 0.2))
  }
}
