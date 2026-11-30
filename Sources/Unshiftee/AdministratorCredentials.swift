import Foundation
import LocalAuthentication
import Security
import Darwin

struct AdministratorCredentials {
  enum CredentialError: LocalizedError {
    case keychain(OSStatus)
    case unavailable
    case invalidPassword
    case sudoFailed

    var errorDescription: String? {
      switch self {
      case .keychain(let status): return "Keychain error: \(SecCopyErrorMessageString(status, nil) as String? ?? "\(status)")"
      case .unavailable: return "The saved administrator password is unavailable without a Keychain prompt. Save it again while the screen is accessible."
      case .invalidPassword: return "Enter a nonempty password of at most 1,024 bytes without line breaks."
      case .sudoFailed: return "Administrator authentication failed or the command could not be run."
      }
    }
  }

  private var query: [String: Any] {
    [kSecClass as String: kSecClassGenericPassword,
     kSecAttrService as String: "io.jakeho.unshiftee.administrator",
     kSecAttrAccount as String: NSUserName()]
  }

  func save(_ password: String) throws {
    guard !password.isEmpty, !password.contains("\n"), !password.contains("\r"), !password.contains("\0"), password.utf8.count <= 1024 else {
      throw CredentialError.invalidPassword
    }
    let data = Data(password.utf8)
    var item = query
    item[kSecValueData as String] = data
    let status = SecItemAdd(item as CFDictionary, nil)
    if status == errSecDuplicateItem {
      let update = [kSecValueData as String: data]
      let updateStatus = SecItemUpdate(query as CFDictionary, update as CFDictionary)
      guard updateStatus == errSecSuccess else { throw CredentialError.keychain(updateStatus) }
    } else if status != errSecSuccess {
      throw CredentialError.keychain(status)
    }
  }

  func load(allowInteraction: Bool) throws -> Data {
    var request = query
    request[kSecReturnData as String] = true
    request[kSecMatchLimit as String] = kSecMatchLimitOne
    if !allowInteraction {
      let context = LAContext()
      context.interactionNotAllowed = true
      request[kSecUseAuthenticationContext as String] = context
    }
    // The file-based macOS keychain can also show legacy access dialogs.
    // Disable those for the duration of the silent read and restore the prior setting.
    var previousInteraction = DarwinBoolean(true)
    if !allowInteraction {
      let getStatus = SecKeychainGetUserInteractionAllowed(&previousInteraction)
      guard getStatus == errSecSuccess else { throw CredentialError.keychain(getStatus) }
      let setStatus = SecKeychainSetUserInteractionAllowed(false)
      guard setStatus == errSecSuccess else { throw CredentialError.keychain(setStatus) }
    }
    defer {
      if !allowInteraction { _ = SecKeychainSetUserInteractionAllowed(previousInteraction.boolValue) }
    }
    var result: CFTypeRef?
    let status = SecItemCopyMatching(request as CFDictionary, &result)
    guard status == errSecSuccess, let data = result as? Data else {
      if status == errSecItemNotFound || status == errSecInteractionNotAllowed || status == errSecAuthFailed {
        throw CredentialError.unavailable
      }
      throw CredentialError.keychain(status)
    }
    return data
  }

  func remove() throws {
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw CredentialError.keychain(status)
    }
  }
}

struct SudoRunner {
  static func validate(_ password: Data) throws {
    _ = try run(arguments: ["-v"], password: password)
  }

  static func execute(_ command: String, password: Data) throws -> String {
    try run(arguments: ["/bin/sh", "-c", command], password: password)
  }

  static func run(
    arguments: [String],
    password: Data,
    executable: URL = URL(fileURLWithPath: "/usr/bin/sudo"),
    timeout: TimeInterval = 15
  ) throws -> String {
    // A socket with SO_NOSIGPIPE prevents an early sudo exit from killing the app.
    var sockets: [Int32] = [0, 0]
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else {
      throw AdministratorCredentials.CredentialError.sudoFailed
    }
    let writer = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: true)
    let reader = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
    var noSignal: Int32 = 1
    guard setsockopt(sockets[0], SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
      throw AdministratorCredentials.CredentialError.sudoFailed
    }
    let process = Process()
    process.executableURL = executable
    process.arguments = ["-k", "-S", "-p", ""] + arguments
    let output = Pipe()
    process.standardInput = reader
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    let completion = DispatchGroup()
    completion.enter()
    process.terminationHandler = { _ in completion.leave() }
    try process.run()
    try? reader.close()
    var inputData = password
    inputData.append(0x0a)
    do {
      try writer.write(contentsOf: inputData)
      try writer.close()
    } catch {
      try? writer.close()
      if completion.wait(timeout: .now() + timeout) == .timedOut {
        kill(process.processIdentifier, SIGKILL)
      }
      process.waitUntilExit()
      throw AdministratorCredentials.CredentialError.sudoFailed
    }
    if completion.wait(timeout: .now() + timeout) == .timedOut {
      kill(process.processIdentifier, SIGKILL)
      process.waitUntilExit()
      throw AdministratorCredentials.CredentialError.sudoFailed
    }
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { throw AdministratorCredentials.CredentialError.sudoFailed }
    return String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
  }
}
