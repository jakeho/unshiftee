import AppKit

enum ShifteeController {
  static let bundleIdentifier = "io.shiftee.desktop"

  struct TerminationResult {
    let running: Int
    let requested: Int
  }

  static func forceTerminate() -> TerminationResult {
    let applications = NSRunningApplication.runningApplications(
      withBundleIdentifier: bundleIdentifier
    )

    let requested = applications.reduce(0) { count, application in
      count + (application.forceTerminate() ? 1 : 0)
    }
    return TerminationResult(running: applications.count, requested: requested)
  }
}
