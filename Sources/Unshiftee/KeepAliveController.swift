import Foundation

/// Controls the pause file supported by the installed Musinsa management scripts.
struct KeepAliveController {
  enum State: Equatable {
    case unavailable
    case active
    case pausedByUnshiftee
    case pausedExternally
    case invalidPause
  }

  enum OperationError: LocalizedError {
    case authorization(String)
    case unexpectedResult
    case pauseChanged
    case invalidPause

    var errorDescription: String? {
      switch self {
      case .authorization(let message): return message
      case .unexpectedResult: return "The keep-alive pause could not be verified."
      case .pauseChanged: return "The pause file changed. Unshiftee left it untouched."
      case .invalidPause: return "The pause file is a dangling symbolic link, so the keep-alive script will not recognize it."
      }
    }
  }

  static let marker = "Created by Unshiftee. Remove this file to resume Shiftee management.\n"
  static let defaultDirectory = URL(fileURLWithPath: "/Library/Management/musinsa/shiftee-keepalive", isDirectory: true)

  let directory: URL
  let authorize: (String) throws -> String

  init(
    directory: URL = Self.defaultDirectory,
    authorize: @escaping (String) throws -> String = Self.runAsAdministrator
  ) {
    self.directory = directory
    self.authorize = authorize
  }

  private var pauseURL: URL { directory.appendingPathComponent("pause") }
  private var scriptURL: URL { directory.appendingPathComponent("shiftee-keepalive.sh") }

  func state() -> State {
    let manager = FileManager.default
    // Attributes see a symbolic link itself, including a dangling link.
    guard let attributes = try? manager.attributesOfItem(atPath: pauseURL.path) else {
      return manager.fileExists(atPath: scriptURL.path) ? .active : .unavailable
    }
    if attributes[.type] as? FileAttributeType == .typeSymbolicLink,
       !manager.fileExists(atPath: pauseURL.path) {
      return .invalidPause
    }
    guard attributes[.type] as? FileAttributeType == .typeRegular,
          (try? Data(contentsOf: pauseURL)) == Data(Self.marker.utf8) else {
      return .pausedExternally
    }
    return .pausedByUnshiftee
  }

  func pauseIfNeeded() throws -> State {
    let current = state()
    if current == .invalidPause { throw OperationError.invalidPause }
    guard current == .active else { return current }

    let path = shellQuote(pauseURL.path)
    let marker = shellQuote(Self.marker)
    let command = """
      pause=\(path)
      if (set -C; umask 022; printf %s \(marker) > "$pause") 2>/dev/null; then
        printf CREATED
      elif [ -e "$pause" ] || [ -L "$pause" ]; then
        printf EXISTS
      else
        exit 1
      fi
      """
    let result = try authorize(command)
    guard result == "CREATED" || result == "EXISTS" else { throw OperationError.unexpectedResult }
    let updated = state()
    guard updated == .pausedByUnshiftee || updated == .pausedExternally else {
      throw OperationError.unexpectedResult
    }
    return updated
  }

  func restore() throws {
    guard state() == .pausedByUnshiftee else { throw OperationError.pauseChanged }
    let path = shellQuote(pauseURL.path)
    let marker = shellQuote(Self.marker)
    let command = """
      pause=\(path)
      if [ -f "$pause" ] && [ ! -L "$pause" ] && printf %s \(marker) | /usr/bin/cmp -s - "$pause"; then
        /bin/rm -- "$pause" && printf REMOVED
      else
        printf CHANGED
      fi
      """
    let result = try authorize(command)
    guard result == "REMOVED" else {
      if result == "CHANGED" { throw OperationError.pauseChanged }
      throw OperationError.unexpectedResult
    }
    guard state() == .active || state() == .unavailable else { throw OperationError.unexpectedResult }
  }

  private func shellQuote(_ value: String) -> String {
    "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  private static func runAsAdministrator(_ command: String) throws -> String {
    let escaped = command.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
      .replacingOccurrences(of: "\n", with: "\\n")
    guard let script = NSAppleScript(source: "do shell script \"\(escaped)\" with administrator privileges") else {
      throw OperationError.unexpectedResult
    }
    var error: NSDictionary?
    let result = script.executeAndReturnError(&error)
    if let error {
      let message = error[NSAppleScript.errorMessage] as? String ?? "Administrator authorization failed."
      throw OperationError.authorization(message)
    }
    return result.stringValue ?? ""
  }
}
